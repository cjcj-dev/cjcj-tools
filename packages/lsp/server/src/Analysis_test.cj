package cangjie_lsp

import std.collection.*
import std.env.getVariable
import std.fs.*
import std.sync.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import cangjie_lsp_protocol.*
import cjcj::macro_pkg.{RuntimeHandle, SetOpenedLibHandles, ClearOpenedLibHandles}

private func testTempRoot(): Path {
    Path(getVariable("TMPDIR") ?? "/tmp")
}

private func triggerTestError(n: Int64): Int64 {
    if (n == -1) { return 0 }
    return 1 + triggerTestError(n + 1)
}

@Test
func workerRecoversFromErrorInProcessAndRespond(): Unit {
    let worker = AnalysisWorker()
    let repliesMtx = Mutex()
    let replies = ArrayList<(Int64, String)>()
    worker.replyError = { _, code, msg =>
        synchronized(repliesMtx) { replies.add((code, msg)) }
    }
    let injectOnce = AtomicBool(true)
    worker.testBeforeProcess = { =>
        if (injectOnce.swap(false)) {
            let _ = triggerTestError(0)
        }
    }
    worker.testQueryOverride = { _, _ =>
        let _ = triggerTestError(0)
        JsonNull()
    }
    let docs = DocumentStore()
    let emptySnap = SemanticSnapshot("", [], HashMap<String, String>(), HashSet<String>(),
        HashSet<String>(), "", false, None)
    // 1. Submit an edit + deferred rename while process() throws an Error.
    worker.submit(emptySnap, false, "")
    worker.request(JsonInt(1), "textDocument/rename", JsonObject(), docs)
    var waited: Int64 = 0
    while (synchronized(repliesMtx) { replies.size < 1 } && waited < 500) {
        sleep(Duration.millisecond * 10); waited++
    }
    let firstCount = synchronized(repliesMtx) { replies.size }
    @Assert(firstCount, 1)
    @Assert(synchronized(repliesMtx) { replies[0][0] }, -32603)

    // 2. Worker is still alive: submit again and send a deferred rename where respond() throws Error.
    worker.submit(emptySnap, false, "")
    worker.request(JsonInt(2), "textDocument/rename", JsonObject(), docs)
    waited = 0
    while (synchronized(repliesMtx) { replies.size < 2 } && waited < 500) {
        sleep(Duration.millisecond * 10); waited++
    }
    let secondCount = synchronized(repliesMtx) { replies.size }
    @Assert(secondCount, 2)
    @Assert(synchronized(repliesMtx) { replies[1][0] }, -32603)

    // 3. Wave-3 #1: after a failed generation, a subsequent deferred request must receive
    // -32603 "Analysis failed for current document generation" without invoking query().
    let queryCalled = AtomicBool(false)
    let failThird = AtomicBool(true)
    worker.testBeforeProcess = { =>
        if (failThird.swap(false)) {
            let _ = triggerTestError(0)
        }
    }
    worker.testQueryOverride = { _, _ =>
        queryCalled.store(true)
        JsonNull()
    }
    worker.submit(emptySnap, false, "")
    // Wait until the failed generation finishes processing (sleep past 8ms coalesce window).
    sleep(Duration.millisecond * 80)
    worker.request(JsonInt(3), "textDocument/rename", JsonObject(), docs)
    waited = 0
    while (synchronized(repliesMtx) { replies.size < 3 } && waited < 500) {
        sleep(Duration.millisecond * 10); waited++
    }
    @Assert(synchronized(repliesMtx) { replies.size }, 3)
    @Assert(synchronized(repliesMtx) { replies[2][0] }, -32603)
    @Assert(synchronized(repliesMtx) { replies[2][1].contains("Analysis failed") })
    @Assert(!queryCalled.load())
    worker.join()
}

@Test
func retainedMacroReloadWarnsInsteadOfWedgingAndMatchesCanonicalPath(): Unit {
    let root = Directory.createTemp(testTempRoot())
    try {
        let libDir = root.join("lib")
        let subDir = root.join("sub")
        Directory.create(libDir, recursive: true)
        Directory.create(subDir, recursive: true)
        let libFile = libDir.join("lib-macro_retained.so")
        File.writeTo(libFile, "v1".toArray())
        let canonical = canonicalArtifactPath(libFile.toString())
        let nonCanonical = subDir.toString() + "/../lib/lib-macro_retained.so"
        @Assert(canonicalArtifactPath(nonCanonical), canonical)

        let handle = RuntimeHandle(nonCanonical)
        handle.opened = true
        handle.retain = true
        ClearOpenedLibHandles()
        SetOpenedLibHandles(handle)
        try {
            let libs = AnalysisLibraries()
            // First observation records fingerprint without warning.
            @Assert(libs.refreshMacro(nonCanonical, canonical + ":fp1").isNone())
            // Macro rebuild on disk: retained handle cannot be dlclose'd, so warn
            // instead of throwing and update stored fingerprint so editing stays alive.
            let warn1 = libs.refreshMacro(canonical, canonical + ":fp2")
            @Assert(warn1.isSome())
            @Assert(warn1.getOrThrow().contains("restart"))
            // Subsequent edits with the same rebuilt macro keep warning cleanly and never throw.
            let warn2 = libs.refreshMacro(nonCanonical, canonical + ":fp2")
            @Assert(warn2.isSome())
            // Another rebuild still does not throw.
            let warn3 = libs.refreshMacro(canonical, canonical + ":fp3")
            @Assert(warn3.isSome())
            // Reverting to the loaded fingerprint clears the warning.
            @Assert(libs.refreshMacro(canonical, canonical + ":fp1").isNone())
        } finally {
            ClearOpenedLibHandles()
        }
    } finally {
        remove(root, recursive: true)
    }
}

@Test
func retargetedMacroSymlinkTriggersReloadWarningAndClearsOnRestore(): Unit {
    let root = Directory.createTemp(testTempRoot())
    try {
        let targetA = root.join("libA.so")
        let targetB = root.join("libB.so")
        File.writeTo(targetA, "impl-A".toArray())
        File.writeTo(targetB, "impl-B".toArray())
        let link = root.join("lib-macro_p.so")
        SymbolicLink.create(link, to: targetA)

        let handle = RuntimeHandle(link.toString())
        handle.opened = true
        handle.retain = true
        ClearOpenedLibHandles()
        SetOpenedLibHandles(handle)
        try {
            let libs = AnalysisLibraries()
            let src = DocumentSnapshot(root.join("main.cj").toString(), 1, "package p\n")
            let args = ["cjc", "--import-path=" + root.toString()]
            let (_, warns1) = AnalysisInputs("", "", libs).context([src], args, false)
            @Assert(warns1.isEmpty())

            // Retarget symlink from A -> B: canonical target changes, logical lookup stays identical.
            remove(link)
            SymbolicLink.create(link, to: targetB)
            let (_, warns2) = AnalysisInputs("", "", libs).context([src], args, false)
            @Assert(!warns2.isEmpty())
            @Assert(warns2[0].contains("restart"))

            // Subsequent edit keeps warning while symlink still points to B.
            let (_, warns3) = AnalysisInputs("", "", libs).context([src], args, false)
            @Assert(!warns3.isEmpty())

            // Restoring symlink back to A clears the warning.
            remove(link)
            SymbolicLink.create(link, to: targetA)
            let (_, warns4) = AnalysisInputs("", "", libs).context([src], args, false)
            @Assert(warns4.isEmpty())
        } finally {
            ClearOpenedLibHandles()
        }
    } finally {
        remove(root, recursive: true)
    }
}

@Test
func artifactFingerprintIncludesLogicalEntryAndModuleDirectoryNames(): Unit {
    let root = Directory.createTemp(testTempRoot())
    try {
        let physical = root.join("backing.cjo")
        File.writeTo(physical, "same-bytes".toArray())
        let importDir = root.join("imports")
        let modA = importDir.join("modA")
        Directory.create(modA, recursive: true)
        let linkP = importDir.join("p.cjo")
        SymbolicLink.create(linkP, to: physical)
        let src = DocumentSnapshot(root.join("main.cj").toString(), 1, "package app\n")
        let args = ["cjc", "--import-path=" + importDir.toString()]
        let libs = AnalysisLibraries()
        let (ctx1, _) = AnalysisInputs("", "", libs).context([src], args, false)

        // Rename symlink p.cjo -> q.cjo pointing to the exact same canonical target.
        remove(linkP)
        SymbolicLink.create(importDir.join("q.cjo"), to: physical)
        let (ctx2, _) = AnalysisInputs("", "", libs).context([src], args, false)
        @Assert(ctx1 != ctx2)

        // Also test nested module directory rename: modA/x.cjo -> modB/x.cjo.
        SymbolicLink.create(modA.join("x.cjo"), to: physical)
        let (ctx3, _) = AnalysisInputs("", "", libs).context([src], args, false)
        let modB = importDir.join("modB")
        Directory.create(modB, recursive: true)
        remove(modA, recursive: true)
        SymbolicLink.create(modB.join("x.cjo"), to: physical)
        let (ctx4, _) = AnalysisInputs("", "", libs).context([src], args, false)
        @Assert(ctx3 != ctx4)
    } finally {
        remove(root, recursive: true)
    }
}

@Test
func mixedTargetCompilationDatabaseSelectsConsistentTargetAndRejectsSameTargetAmbiguity(): Unit {
    let root = Directory.createTemp(testTempRoot())
    try {
        let appFile = root.join("app.cj")
        let sharedFile = root.join("shared.cj")
        let guestFile = root.join("guest.cj")
        File.writeTo(appFile, "package app\nmain() {}\n".toArray())
        File.writeTo(sharedFile, "package shared\npublic func v(): Int64 { 1 }\n".toArray())
        File.writeTo(guestFile, "package guest\nmain() {}\n".toArray())
        let db = root.join("compile_commands.json").toString()
        let dir = root.toString()
        let mixedJson = "[" +
            "{\"directory\":\"${dir}\",\"file\":\"${appFile}\",\"arguments\":[\"cjc\",\"--output-type=exe\",\"${appFile}\"]}," +
            "{\"directory\":\"${dir}\",\"file\":\"${sharedFile}\",\"arguments\":[\"cjc\",\"--output-type=staticlib\",\"${sharedFile}\"]}," +
            "{\"directory\":\"${dir}\",\"file\":\"${sharedFile}\",\"arguments\":[\"cjc\",\"--target=wasm32-unknown-wasi\",\"--output-type=staticlib\",\"${sharedFile}\"]}," +
            "{\"directory\":\"${dir}\",\"file\":\"${guestFile}\",\"arguments\":[\"cjc\",\"--target=wasm32-unknown-wasi\",\"--output-type=exe\",\"${guestFile}\"]}" +
            "]"
        let graph = ProjectGraph(db, mixedJson, HashSet<String>(), HashSet<String>())
        let sharedCanon = documentPath(sharedFile.toString())
        let guestCanon = documentPath(guestFile.toString())
        @Assert(graph.files.contains(sharedCanon))
        @Assert(graph.files[sharedCanon].target, "")
        @Assert(graph.files[guestCanon].target, "wasm32-unknown-wasi")

        // Same-target duplicate entries must still be rejected as ambiguous.
        let dupJson = "[" +
            "{\"directory\":\"${dir}\",\"file\":\"${sharedFile}\",\"arguments\":[\"cjc\",\"--output-type=staticlib\",\"${sharedFile}\"]}," +
            "{\"directory\":\"${dir}\",\"file\":\"${sharedFile}\",\"arguments\":[\"cjc\",\"-g\",\"--output-type=staticlib\",\"${sharedFile}\"]}" +
            "]"
        var threw = false
        try {
            let _ = ProjectGraph(db, dupJson, HashSet<String>(), HashSet<String>())
        } catch (e: IllegalArgumentException) {
            threw = e.message.contains("Ambiguous")
        }
        @Assert(threw)
    } finally {
        remove(root, recursive: true)
    }
}

@Test
func retargetedImportDirAndModuleDirSymlinksTriggerMacroReloadWarning(): Unit {
    let root = Directory.createTemp(testTempRoot())
    try {
        let dirA = root.join("dirA")
        let dirB = root.join("dirB")
        let modA = dirA.join("mod")
        let modB = dirB.join("mod")
        Directory.create(modA, recursive: true)
        Directory.create(modB, recursive: true)
        File.writeTo(modA.join("lib-macro_m.so"), "mod-impl-A".toArray())
        File.writeTo(modB.join("lib-macro_m.so"), "mod-impl-B".toArray())

        // 1. Symlinked --import-path directory retargeted from dirA -> dirB.
        let importLink = root.join("imports")
        SymbolicLink.create(importLink, to: dirA)
        let logicalMacro = importLink.join("mod").join("lib-macro_m.so").toString()
        let handle = RuntimeHandle(logicalMacro)
        handle.opened = true
        handle.retain = true
        ClearOpenedLibHandles()
        SetOpenedLibHandles(handle)
        try {
            let libs = AnalysisLibraries()
            let src = DocumentSnapshot(root.join("main.cj").toString(), 1, "package p\n")
            let args = ["cjc", "--import-path=" + importLink.toString()]
            let (_, w1) = AnalysisInputs("", "", libs).context([src], args, false)
            @Assert(w1.isEmpty())

            remove(importLink)
            SymbolicLink.create(importLink, to: dirB)
            let (_, w2) = AnalysisInputs("", "", libs).context([src], args, false)
            @Assert(!w2.isEmpty())
            @Assert(w2[0].contains("restart"))

            // Restore import dir symlink -> warning clears.
            remove(importLink)
            SymbolicLink.create(importLink, to: dirA)
            let (_, w3) = AnalysisInputs("", "", libs).context([src], args, false)
            @Assert(w3.isEmpty())
        } finally {
            ClearOpenedLibHandles()
        }

        // 2. Symlinked nested module directory inside a regular --import-path dir.
        let fixedImport = root.join("fixed_imports")
        Directory.create(fixedImport, recursive: true)
        let modLink = fixedImport.join("mod")
        SymbolicLink.create(modLink, to: modA)
        let nestedLogical = modLink.join("lib-macro_m.so").toString()
        let handle2 = RuntimeHandle(nestedLogical)
        handle2.opened = true
        handle2.retain = true
        ClearOpenedLibHandles()
        SetOpenedLibHandles(handle2)
        try {
            let libs = AnalysisLibraries()
            let src = DocumentSnapshot(root.join("main.cj").toString(), 1, "package p\n")
            let args = ["cjc", "--import-path=" + fixedImport.toString()]
            let (_, w1) = AnalysisInputs("", "", libs).context([src], args, false)
            @Assert(w1.isEmpty())

            remove(modLink)
            SymbolicLink.create(modLink, to: modB)
            let (_, w2) = AnalysisInputs("", "", libs).context([src], args, false)
            @Assert(!w2.isEmpty())
            @Assert(w2[0].contains("restart"))
        } finally {
            ClearOpenedLibHandles()
        }
    } finally {
        remove(root, recursive: true)
    }
}

@Test
func staleIdentifierQualificationDetectsTokenAndReceiverChanges(): Unit {
    @Assert(qualifiedTokenAt("func f() { foo() }", ProtocolPosition(0, 12)), "foo")
    @Assert(qualifiedTokenAt("func f() { bar() }", ProtocolPosition(0, 12)), "bar")
    @Assert(qualifiedTokenAt("func f() { a.item }", ProtocolPosition(0, 14)), "a.item")
    @Assert(qualifiedTokenAt("func f() { b.item }", ProtocolPosition(0, 14)), "b.item")
    @Assert(qualifiedTokenAt("func f() { foo().bar }", ProtocolPosition(0, 18)), "foo().bar")
    @Assert(qualifiedTokenAt("func f() { baz().bar }", ProtocolPosition(0, 18)), "baz().bar")
    @Assert(qualifiedTokenAt("func f() { a.foo(1).bar }", ProtocolPosition(0, 21)), "a.foo(1).bar")
    @Assert(qualifiedTokenAt("func f() { a.baz(1).bar }", ProtocolPosition(0, 21)), "a.baz(1).bar")
    @Assert(qualifiedTokenAt("public func use(): Int64 { answer() }", ProtocolPosition(0, 29)), "answer")
    @Assert(qualifiedTokenAt("public func use(): Bool { answer() }", ProtocolPosition(0, 29)), "answer")
}

@Test
func staleCallQualifiersIgnoreParenthesesInLiteralsAndComments(): Unit {
    for (call in ['f(")").bar', 'g(")").bar', 'f("(").bar']) {
        @Assert(qualifiedTokenAt(call, ProtocolPosition(0, 8)), call)
    }
    for (call in ['a.f(inner("\\")")).g("(")?.bar', "f(')').bar", "f(\n /* ) */ 1\n).bar"]) {
        @Assert(qualifiedTokenAt(call, ProtocolPositionAt(call, call.size - 1)), call)
    }
    @Assert(qualifiedTokenAt("f).bar", ProtocolPosition(0, 4)), "")
}

@Test
func uncommittedOpenCloseRecordsClosedPathAndJoinSynchronizesCurrent(): Unit {
    let worker = AnalysisWorker()
    let gate = AtomicBool(true)
    let entered = AtomicBool(false)
    let blockNext = AtomicBool(false)
    worker.testBeforeProcess = { =>
        if (blockNext.load()) {
            entered.store(true)
            while (gate.load()) { sleep(Duration.millisecond * 5) }
        }
    }
    let urisA = HashMap<String, String>()
    urisA["/pkg/a.cj"] = "file:///pkg/a.cj"
    let snapA = SemanticSnapshot("", [], urisA, HashSet<String>(), HashSet<String>(), "", false, None)
    worker.submit(snapA, false, "")
    sleep(Duration.millisecond * 40)

    // Block gen 2 (opening sibling /pkg/c.cj) before commit, then close /pkg/c.cj in gen 3.
    blockNext.store(true)
    let urisAC = HashMap<String, String>()
    urisAC["/pkg/a.cj"] = "file:///pkg/a.cj"
    urisAC["/pkg/c.cj"] = "file:///pkg/c.cj"
    let snapAC = SemanticSnapshot("", [], urisAC, HashSet<String>(), HashSet<String>(), "", false, None)
    worker.submit(snapAC, false, "")
    var waited: Int64 = 0
    while (!entered.load() && waited < 500) { sleep(Duration.millisecond * 5); waited++ }
    @Assert(entered.load())

    // /pkg/c.cj is NOT in committed current.openedUris yet, but closing it must still record closedPaths.
    worker.submit(snapA, true, "/pkg/c.cj")
    @Assert(worker.testPendingClosedPaths().contains("/pkg/c.cj"))

    // Unblock and exercise databaseChanged concurrently with worker.join() (current = empty under readers+mutex).
    blockNext.store(false)
    gate.store(false)
    let probe = spawn { =>
        for (_ in 0..50) {
            let _ = worker.databaseChanged("/nonexistent/compile_commands.json")
        }
    }
    worker.join()
    probe.get()
}

@Test
func deferredSuccessReplySerializesBeforeConcurrentDidClose(): Unit {
    let worker = AnalysisWorker()
    let logMtx = Mutex()
    let events = ArrayList<String>()
    let inReply = AtomicBool(false)
    let gotError = AtomicInt64(0)
    worker.replyResult = { id, _ =>
        inReply.store(true)
        // Hold reply emission briefly to widen the window for concurrent didClose.
        sleep(Duration.millisecond * 40)
        synchronized(logMtx) { events.add("reply:" + id.toString()) }
    }
    worker.replyError = { _, code, _ =>
        gotError.store(code)
        synchronized(logMtx) { events.add("error:" + code.toString()) }
    }
    worker.testQueryOverride = { _, _ => JsonString("ok") }

    let docs = DocumentStore()
    let snap1 = SemanticSnapshot("", [], HashMap<String, String>(), HashSet<String>(),
        HashSet<String>(), "", false, None)
    worker.submit(snap1, false, "")
    worker.request(JsonInt(10), "textDocument/rename", JsonObject(), docs)

    var waited: Int64 = 0
    while (!inReply.load() && waited < 500) { sleep(Duration.millisecond * 2); waited++ }
    @Assert(inReply.load())

    // Simulate reader-thread textDocument/didClose: submit invalidating gen, then emit diagnostic clear.
    worker.submit(snap1, true, "/pkg/a.cj")
    synchronized(logMtx) { events.add("didClose-diag") }

    worker.join()
    let snapshot = synchronized(logMtx) { events.toArray() }
    @Assert(snapshot.size >= 2)
    @Assert(snapshot[0], "reply:10")
    @Assert(snapshot[1], "didClose-diag")
    @Assert(gotError.load(), 0)
}

@Test
func cancelRequestCancelsQueuedAndActiveDeferredRequests(): Unit {
    let server = Server("")
    server.initialized = true
    let worker = server.worker

    let logMtx = Mutex()
    let errors = ArrayList<(String, Int64)>()
    let results = ArrayList<String>()
    worker.replyError = { id, code, _ =>
        synchronized(logMtx) { errors.add((id.toString(), code)) }
    }
    worker.replyResult = { id, _ =>
        synchronized(logMtx) { results.add(id.toString()) }
    }

    let procGate = AtomicBool(true)
    let procEntered = AtomicBool(false)
    let blockProc = AtomicBool(true)
    worker.testBeforeProcess = { =>
        if (blockProc.load()) {
            procEntered.store(true)
            while (procGate.load()) { sleep(Duration.millisecond * 5) }
        }
    }

    let queryGate = AtomicBool(true)
    let queryEntered = AtomicBool(false)
    worker.testQueryOverride = { method, _ =>
        if (method == "textDocument/prepareRename") {
            queryEntered.store(true)
            while (queryGate.load()) { sleep(Duration.millisecond * 5) }
        }
        JsonString("done")
    }

    let docs = DocumentStore()
    let emptySnap = SemanticSnapshot("", [], HashMap<String, String>(), HashSet<String>(),
        HashSet<String>(), "", false, None)
    worker.submit(emptySnap, false, "")
    var waited: Int64 = 0
    while (!procEntered.load() && waited < 500) { sleep(Duration.millisecond * 5); waited++ }
    @Assert(procEntered.load())

    // Queue three deferred requests while analysis is blocked.
    worker.request(JsonInt(101), "textDocument/rename", JsonObject(), docs)
    worker.request(JsonString("req-active"), "textDocument/prepareRename", JsonObject(), docs)
    worker.request(JsonInt(102), "textDocument/rename", JsonObject(), docs)

    // Mismatched type ("101" vs 101) and malformed $/cancelRequest must be ignored.
    server.receive(JsonValue.fromStr("{\"jsonrpc\":\"2.0\",\"method\":\"$/cancelRequest\",\"params\":{\"id\":\"101\"}}"))
    server.receive(JsonValue.fromStr("{\"jsonrpc\":\"2.0\",\"method\":\"$/cancelRequest\",\"params\":{}}"))
    @Assert(synchronized(logMtx) { errors.isEmpty() })

    // Cancel queued request 101 immediately via Server.receive("$/cancelRequest").
    server.receive(JsonValue.fromStr("{\"jsonrpc\":\"2.0\",\"method\":\"$/cancelRequest\",\"params\":{\"id\":101}}"))
    @Assert(synchronized(logMtx) { errors.size }, 1)
    @Assert(synchronized(logMtx) { errors[0][0] }, "101")
    @Assert(synchronized(logMtx) { errors[0][1] }, -32800)

    // Unblock analysis: "req-active" starts running in respond() and blocks on queryGate.
    blockProc.store(false)
    procGate.store(false)
    waited = 0
    while (!queryEntered.load() && waited < 500) { sleep(Duration.millisecond * 5); waited++ }
    @Assert(queryEntered.load())

    // Cancel the active in-flight deferred request "req-active".
    server.receive(JsonValue.fromStr("{\"jsonrpc\":\"2.0\",\"method\":\"$/cancelRequest\",\"params\":{\"id\":\"req-active\"}}"))
    @Assert(synchronized(logMtx) { errors.size }, 2)
    @Assert(synchronized(logMtx) { errors[1][0] }, "\"req-active\"")
    @Assert(synchronized(logMtx) { errors[1][1] }, -32800)

    // Release active query; it must NOT double-reply, and queued request 102 must still succeed.
    queryGate.store(false)
    waited = 0
    while (synchronized(logMtx) { results.size < 1 } && waited < 500) { sleep(Duration.millisecond * 5); waited++ }
    worker.join()

    @Assert(synchronized(logMtx) { results.size }, 1)
    @Assert(synchronized(logMtx) { results[0] }, "102")
    @Assert(synchronized(logMtx) { errors.size }, 2)
}

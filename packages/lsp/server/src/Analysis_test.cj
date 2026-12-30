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
func staleIdentifierQualificationDetectsTokenAndReceiverChanges(): Unit {
    @Assert(qualifiedTokenAt("func f() { foo() }", ProtocolPosition(0, 12)), "foo")
    @Assert(qualifiedTokenAt("func f() { bar() }", ProtocolPosition(0, 12)), "bar")
    @Assert(qualifiedTokenAt("func f() { a.item }", ProtocolPosition(0, 14)), "a.item")
    @Assert(qualifiedTokenAt("func f() { b.item }", ProtocolPosition(0, 14)), "b.item")
    @Assert(qualifiedTokenAt("public func use(): Int64 { answer() }", ProtocolPosition(0, 29)), "answer")
    @Assert(qualifiedTokenAt("public func use(): Bool { answer() }", ProtocolPosition(0, 29)), "answer")
}

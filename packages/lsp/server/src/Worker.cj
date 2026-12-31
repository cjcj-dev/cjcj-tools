package cangjie_lsp

import std.collection.*
import std.fs.File
import std.env.{getStdErr, getVariable}
import std.sync.*
import stdx.encoding.json.*
import cangjie_lsp_protocol.*
import cjcj::macro_pkg.{ClearMacroExpansionCache, MacroExpansionCacheStats}

// The reader owns DocumentStore. Only this worker invokes the compiler. The
// slot holds at most one unstarted generation, including during a long macro.
class AnalysisWorker {
    private let mutex = Mutex()
    private let readers = Mutex()
    private let libraries = AnalysisLibraries()
    private let ready: Condition
    private var generation: Int64 = 0
    private var completed: Int64 = 0
    private var pending: Option<SemanticSnapshot> = None
    private let empty = SemanticSnapshot("", [], HashMap<String, String>(), HashSet<String>(),
        HashSet<String>(), "", false, None)
    private var current: SemanticSnapshot
    private var invalidated = false
    // Paths closed since the last committed generation.
    private let closedPaths = HashSet<String>()
    private let traceCache = getVariable("CANGJIE_LSP_TRACE_CACHE") == Some("1")
    private var stopping = false
    private var selectedDatabase = ""
    private var selected: Array<String> = []
    private let deferred = ArrayList<(Int64, JsonValue, String, JsonValue)>()
    private var activeRequest: Option<JsonValue> = None
    private var task: Option<Future<Unit>> = None
    var replyResult: (JsonValue, JsonValue) -> Unit = { id, result => response(id, result) }
    var replyError: (JsonValue, Int64, String) -> Unit = { id, code, msg => error(id, code, msg) }
    var testBeforeProcess: Option<() -> Unit> = None
    var testQueryOverride: Option<(String, JsonValue) -> JsonValue> = None

    init() {
        synchronized(mutex) { ready = mutex.condition() }
        current = empty
    }

    func submit(next: SemanticSnapshot, invalidate: Bool, closed: String): Unit {
        synchronized(mutex) {
            generation++
            pending = Some(next)
            // An edit can replace the pending job, but cannot undo a close,
            // file event or configuration change that has not committed yet.
            invalidated = invalidated || invalidate
            if (!closed.isEmpty()) { closedPaths.add(closed) }
            if (next.compilationDatabase != selectedDatabase) { selected = [] }
            if (task.isNone()) { task = Some(spawn { run() }) }
            ready.notify()
        }
    }

    // Watcher events may follow an analysis that rejected a missing row.
    func selectedFiles(database: String): Array<String> {
        synchronized(mutex) {
            if (selectedDatabase == database) { return selected }
            return []
        }
    }

    func databaseChanged(database: String): Bool {
        if (database.isEmpty()) { return false }
        // Some clients rewrite the selected command without a watcher
        // notification. Successive writes can share both mtime and size.
        // Never read the database while a newer generation is pending.
        let previous = synchronized(mutex) {
            if (generation != completed || current.currentGraph.isNone()) { return false }
            current.analyzedDatabase
        }
        try { String.fromUtf8(File.readFrom(database)) != previous } catch (_: Exception) { true }
    }

    func request(id: JsonValue, method: String, params: JsonValue, documents: DocumentStore): Unit {
        // Pin the snapshot until the read finishes. The worker needs this
        // lock only to swap views, never for SEMA, macros, or AST teardown.
        let result = synchronized(readers) {
            let stale = synchronized(mutex) {
                let rename = method == "textDocument/rename" || method == "textDocument/prepareRename"
                // Disk events invalidate the old graph. Rename validation also
                // invokes the frontend and must run on the worker.
                if (generation > 0 && (invalidated || rename)) {
                    deferred.add((generation, id, method, params))
                    ready.notify()
                    return
                }
                completed != generation
            }
            if (method == "textDocument/codeAction" && stale) { response(id, JsonArray()); return }
            var live: Option<DocumentSnapshot> = None
            if (stale) {
                let path = filePath(string(field(params, "textDocument"), "uri"))
                live = documents.Find(path)
                if (live.isSome() && !current.semantics.contains(path)) {
                    if (method == "textDocument/completion") {
                        response(id, object([("isIncomplete", JsonBool(true)), ("items", JsonArray())]))
                    } else if (method == "textDocument/documentSymbol") { response(id, JsonArray()) }
                    else { response(id, JsonNull()) }
                    return
                }
            }
            current.query(method, params, live)
        }
        response(id, result)
    }

    private func cancelled(ticket: Int64): Bool {
        synchronized(mutex) { return stopping || ticket != generation }
    }

    private func requestCancelled(ticket: Int64): Bool {
        synchronized(mutex) { return stopping || ticket != generation || activeRequest.isNone() }
    }

    private static func sameRequestId(a: JsonValue, b: JsonValue): Bool {
        match ((a, b)) {
            case (x: JsonInt, y: JsonInt) => x.getValue() == y.getValue()
            case (x: JsonString, y: JsonString) => x.getValue() == y.getValue()
            case _ => false
        }
    }

    private func failStrandedDeferred(message: String): Unit {
        let (isStopping, stranded) = synchronized(mutex) {
            let ids = ArrayList<JsonValue>()
            if (let Some(active) <- activeRequest) {
                ids.add(active)
                activeRequest = None
            }
            if (stopping || pending.isNone()) {
                for ((_, id, _, _) in deferred) { ids.add(id) }
                deferred.clear()
            } else {
                var i: Int64 = 0
                while (i < deferred.size) {
                    let (version, id, _, _) = deferred[i]
                    if (version != generation) {
                        ids.add(id)
                        deferred.remove(at: i)
                    } else {
                        i++
                    }
                }
            }
            (stopping, ids)
        }
        let code: Int64 = if (isStopping) { -32800 } else { -32603 }
        let reason = if (isStopping) { "Request cancelled" } else { message }
        for (id in stranded) { replyError(id, code, reason) }
    }

    private func run(): Unit {
        try {
            while (true) {
                let coalesce = synchronized(mutex) {
                    while (!stopping && pending.isNone() && deferred.isEmpty()) { ready.wait() }
                    if (stopping) { return }
                    completed > 0 && pending.isSome()
                }
                // Give a batch of keystrokes one fixed window. New edits
                // replace the slot without restarting the timer.
                if (coalesce) { sleep(Duration.millisecond * 8) }
                try {
                    process()
                } catch (e: Exception) {
                    getStdErr().writeln("LSP_WORKER_ERROR " + e.message)
                    failStrandedDeferred(e.message)
                } catch (e: Error) {
                    getStdErr().writeln("LSP_WORKER_ERROR " + e.message)
                    failStrandedDeferred(e.message)
                }
            }
        } finally {
            let old = synchronized(readers) {
                synchronized(mutex) {
                    let previous = current
                    current = empty
                    previous
                }
            }
            old.retire(empty)
            let (isStopping, stranded) = synchronized(mutex) {
                task = None
                let ids = ArrayList<JsonValue>()
                if (let Some(active) <- activeRequest) {
                    ids.add(active)
                    activeRequest = None
                }
                for ((_, id, _, _) in deferred) { ids.add(id) }
                deferred.clear()
                (stopping, ids)
            }
            let code: Int64 = if (isStopping) { -32800 } else { -32603 }
            let reason = if (isStopping) { "Request cancelled" } else { "Analysis worker terminated unexpectedly" }
            for (id in stranded) { replyError(id, code, reason) }
        }
    }

    private func process(): Unit {
        let (ticket, job, invalidate, closed) = synchronized(mutex) {
            if (stopping) { return }
            let next = pending
            pending = None
            (generation, next, invalidated, closedPaths.clone())
        }
        if (let Some(next) <- job) {
            let old = current
            if (invalidate) { ClearMacroExpansionCache() }
            try {
                if (let Some(hook) <- testBeforeProcess) { hook() }
                next.analyze(old, closed, libraries, { => cancelled(ticket) })
            } catch (e: Exception) {
                next.retire(old)
                throw e
            } catch (e: Error) {
                next.retire(old)
                throw e
            }
            let committed = synchronized(readers) { commit(ticket, next) }
            if (!committed) { next.retire(old); return }
            if (next.opened.isEmpty()) { ClearMacroExpansionCache() }
            if (traceCache) {
                let (hits, misses, entries) = MacroExpansionCacheStats()
                let reused = next.currentGraph.map { graph =>
                    old.currentGraph.map { prior => refEq(graph, prior) } ?? false
                } ?? false
                getStdErr().writeln("LSP_CACHE opened=${next.opened.size} packages=${next.packages.size} good=${next.lastGood.size} " +
                    "views=${next.semantics.size} recovery=${next.recovery.size} hits=${hits} misses=${misses} " +
                    "entries=${entries} reusedGraph=${reused}")
            }
            for (message in next.notifications) {
                synchronized(mutex) {
                    if (stopping || ticket != generation) { break }
                    send(message)
                }
            }
            old.retire(next)
        }
        respond(ticket)
    }

    private func commit(ticket: Int64, next: SemanticSnapshot): Bool {
        synchronized(mutex) {
            if (stopping || ticket != generation) { return false }
            current = next
            completed = ticket
            invalidated = false
            closedPaths.clear()
            if (let Some(graph) <- next.currentGraph) {
                selected = graph.files.keys().toArray()
                selectedDatabase = next.compilationDatabase
            }
            return true
        }
    }

    private func respond(ticket: Int64): Unit {
        while (true) {
            let (version, id, method, params, failed) = synchronized(mutex) {
                if (stopping || pending.isSome() || deferred.isEmpty()) { return }
                let next = deferred.remove(at: 0)
                let analysisFailed = next[0] == ticket && (completed != ticket || invalidated)
                if (next[0] == ticket && !analysisFailed) { activeRequest = Some(next[1]) }
                (next[0], next[1], next[2], next[3], analysisFailed)
            }
            if (version != ticket) { replyError(id, -32801, "Document changed"); continue }
            if (failed) { replyError(id, -32603, "Analysis failed for current document generation"); continue }
            try {
                let result = if (let Some(hook) <- testQueryOverride) {
                    hook(method, params)
                } else {
                    current.query(method, params, None, cancelled: { => requestCancelled(ticket) })
                }
                var pendingError: Option<(JsonValue, Int64, String)> = None
                let shouldStop = synchronized(mutex) {
                    let pendingId = activeRequest
                    activeRequest = None
                    if (let Some(targetId) <- pendingId) {
                        if (stopping) {
                            pendingError = Some((targetId, -32800, "Request cancelled"))
                            true
                        } else if (ticket != generation) {
                            pendingError = Some((targetId, -32801, "Document changed"))
                            false
                        } else {
                            // Keep mutex held across reply emission so a concurrent didClose
                            // cannot submit a newer generation and clear diagnostics first.
                            replyResult(targetId, result)
                            false
                        }
                    } else {
                        stopping
                    }
                }
                if (let Some((targetId, code, msg)) <- pendingError) { replyError(targetId, code, msg) }
                if (shouldStop) { return }
            } catch (e: Exception) {
                let (replyId, isStopping, changed) = synchronized(mutex) {
                    let pendingId = activeRequest
                    activeRequest = None
                    (pendingId, stopping, ticket != generation)
                }
                if (let Some(targetId) <- replyId) {
                    if (isStopping) { replyError(targetId, -32800, "Request cancelled"); return }
                    if (changed) { replyError(targetId, -32801, "Document changed") }
                    else { replyError(targetId, -32602, e.message) }
                } else if (isStopping) {
                    return
                }
            } catch (e: Error) {
                let (replyId, isStopping) = synchronized(mutex) {
                    let pendingId = activeRequest
                    activeRequest = None
                    (pendingId, stopping)
                }
                if (let Some(targetId) <- replyId) {
                    if (isStopping) { replyError(targetId, -32800, "Request cancelled"); return }
                    replyError(targetId, -32603, e.message)
                } else if (isStopping) {
                    return
                }
            }
        }
    }

    func cancel(id: JsonValue): Unit {
        let cancelled = synchronized(mutex) {
            let ids = ArrayList<JsonValue>()
            if (let Some(active) <- activeRequest && sameRequestId(active, id)) {
                ids.add(active)
                activeRequest = None
            }
            var i: Int64 = 0
            while (i < deferred.size) {
                let (_, reqId, _, _) = deferred[i]
                if (sameRequestId(reqId, id)) {
                    ids.add(reqId)
                    deferred.remove(at: i)
                } else {
                    i++
                }
            }
            ids
        }
        for (reqId in cancelled) { replyError(reqId, -32800, "Request cancelled") }
    }

    func stop(): Unit {
        let cancelled = synchronized(mutex) {
            stopping = true
            pending = None
            let ids = ArrayList<JsonValue>()
            if (let Some(active) <- activeRequest) {
                ids.add(active)
                activeRequest = None
            }
            for ((_, id, _, _) in deferred) { ids.add(id) }
            deferred.clear()
            ready.notify()
            ids
        }
        for (id in cancelled) { replyError(id, -32800, "Request cancelled") }
    }

    func join(): Unit {
        stop()
        let worker = synchronized(mutex) { task }
        if (let Some(handle) <- worker) { handle.get() }
    }

    @When[test]
    func testPendingClosedPaths(): HashSet<String> {
        synchronized(mutex) { closedPaths.clone() }
    }
}

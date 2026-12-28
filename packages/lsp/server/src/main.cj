package cangjie_lsp

import std.collection.*
import std.env.{getStdOut, getStdErr, getVariable}
import std.convert.*
import std.fs.*
import stdx.encoding.json.*
import cangjie_lsp_core.*
import cangjie_lsp_protocol.*
import cjcj::basic.{DiagSeverity, applyLocaleOption, tr}
import cjcj::frontend.{PluginDiagnosticRecord, PluginQuickFix}
import cjcj::meta_transformation.PluginDiagSeverity

// JSON-RPC lengths count bytes. The Windows CRT defaults pipes to text mode.
@When[os == "Windows"]
foreign func _setmode(fd: Int32, mode: Int32): Int32
@When[os == "Windows"]
foreign func _read(fd: Int32, buffer: CPointer<UInt8>, count: UInt32): Int32
@When[os == "Windows"]
func prepareStdio(): Unit {
    let input = unsafe { _setmode(0, 0x8000) }
    let output = unsafe { _setmode(1, 0x8000) }
    if (input < 0 || output < 0) {
        throw IllegalStateException("Cannot select binary stdio")
    }
}
@When[os != "Windows"]
func prepareStdio(): Unit {}
@When[os != "Windows"]
foreign func read(fd: Int32, buffer: CPointer<UInt8>, count: UIntNative): IntNative

@When[os == "Windows"]
func readBytes(pointer: CPointer<UInt8>, size: Int64): Int64 { Int64(unsafe { _read(0, pointer, UInt32(size)) }) }
@When[os != "Windows"]
func readBytes(pointer: CPointer<UInt8>, size: Int64): Int64 { Int64(unsafe { read(0, pointer, UIntNative(size)) }) }

func readInput(buffer: Array<UInt8>): Int64 {
    let handle = unsafe { acquireArrayRawData(buffer) }
    try {
        let count = readBytes(handle.pointer, buffer.size)
        if (count < 0) { throw IllegalStateException("stdin read failed") }
        return Int64(count)
    } finally { unsafe { releaseArrayRawData(handle) } }
}


func object(fields: Array<(String, JsonValue)>): JsonObject {
    let result = JsonObject()
    for ((key, value) in fields) { result.put(key, value) }
    return result
}
func field(value: JsonValue, key: String): JsonValue { return value.asObject()[key] }
func string(value: JsonValue, key: String): String { return field(value, key).asString().getValue() }
func number(value: JsonValue, key: String): Int64 { return field(value, key).asInt().getValue() }
func position(value: JsonValue): ProtocolPosition { return ProtocolPosition(number(value, "line"), number(value, "character")) }
func positionJson(value: ProtocolPosition): JsonValue {
    return object([("line", JsonInt(value.line)), ("character", JsonInt(value.character))])
}
func rangeJson(start: ProtocolPosition, end: ProtocolPosition): JsonValue {
    return object([("start", positionJson(start)), ("end", positionJson(end))])
}
func hex(byte: UInt8): UInt8 {
    if (byte >= 48 && byte <= 57) { return byte - 48 }
    if (byte >= 65 && byte <= 70) { return byte - 55 }
    if (byte >= 97 && byte <= 102) { return byte - 87 }
    throw IllegalArgumentException("Invalid percent encoding")
}
func filePath(uri: String): String {
    if (!uri.startsWith("file:///")) { throw IllegalArgumentException("Only absolute local file URIs are supported") }
    let bytes = uri.toArray(); let decoded = ArrayList<UInt8>(); var idx: Int64 = 7
    while (idx < bytes.size) {
        if (bytes[idx] == 37) {
            if (idx + 2 >= bytes.size) { throw IllegalArgumentException("Truncated URI escape") }
            decoded.add(hex(bytes[idx + 1]) * 16 + hex(bytes[idx + 2])); idx += 3
        } else {
            if (bytes[idx] == 35 || bytes[idx] == 63) { throw IllegalArgumentException("Unexpected URI fragment/query") }
            decoded.add(bytes[idx]); idx++
        }
    }
    let result = String.fromUtf8(decoded.toArray())
    if (result.contains("\u{0}")) { throw IllegalArgumentException("NUL in file URI") }
    return documentPath(nativeFilePath(result))
}
@When[os == "Windows"]
func nativeFilePath(decoded: String): String {
    let bytes = decoded.toArray()
    if (bytes.size < 4 || bytes[0] != 47 || !driveLetter(bytes[1]) || bytes[2] != 58 || bytes[3] != 47) {
        throw IllegalArgumentException("Expected local drive in Windows file URI")
    }
    return decoded[1..].replace("/", "\\")
}
@When[os != "Windows"]
func nativeFilePath(decoded: String): String { decoded }
func driveLetter(byte: UInt8): Bool { (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) }
@When[os == "Windows"]
func uriPath(path: String): String { "/" + path.replace("\\", "/") }
@When[os != "Windows"]
func uriPath(path: String): String { path }
func fileUri(path: String): String {
    let out = StringBuilder(); out.append("file://")
    let digits = "0123456789ABCDEF".toArray()
    let encodedPath = uriPath(path)
    let localDrive = encodedPath != path
    let bytes = encodedPath.toArray()
    for (i in 0..bytes.size) {
        let byte = bytes[i]
        if ((byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) || (byte >= 48 && byte <= 57) ||
            (i == 2 && byte == 58 && driveLetter(bytes[1]) && bytes.size > 3 && bytes[3] == 47 && localDrive) ||
            byte == 47 || byte == 45 || byte == 46 || byte == 95 || byte == 126) { out.append(String.fromUtf8([byte])) }
        else { out.append("%" + String.fromUtf8([digits[Int64(byte / 16)], digits[Int64(byte % 16)]])) }
    }
    return out.toString()
}
// Prefer the filesystem spelling (including Windows case and symlink targets).
// New buffers need not exist: resolve the existing ancestor, then append the
// missing components with the host path rules.
func documentPath(raw: String): String {
    if (exists(raw)) { return canonicalize(raw).normalize().toString() }
    let path = Path(raw).normalize()
    let directory = path.parent.toString()
    if (directory.isEmpty() || directory == path.toString()) { return path.toString() }
    return Path(documentPath(directory)).join(path.fileName).toString()
}
func parent(path: String): String { return Path(path).parent.toString() }
func send(value: JsonValue): Unit { getStdOut().write(EncodeMessage(value.toString())); getStdOut().flush() }
func response(id: JsonValue, result: JsonValue): Unit {
    send(object([("jsonrpc", JsonString("2.0")), ("id", id), ("result", result)]))
}
func error(id: JsonValue, code: Int64, message: String): Unit {
    send(object([("jsonrpc", JsonString("2.0")), ("id", id), ("error", object([("code", JsonInt(code)), ("message", JsonString(message))]))]))
}

func isAutoLocale(raw: String): Bool { return raw.trimAscii().toAsciiLower() == "auto" }
func applyEnvironmentLocale(): Unit {
    for (name in ["CJCJ_LANG", "LC_ALL", "LC_MESSAGES", "LANG"]) {
        if (let Some(raw) <- getVariable(name)) {
            if (!raw.trimAscii().isEmpty()) {
                if (!applyRequestedLocale(raw)) { applyRequestedLocale("en") }
                return
            }
        }
    }
    applyRequestedLocale("en")
}
func applyRequestedLocale(raw: String): Bool {
    if (raw.trimAscii().isEmpty()) { return false }
    if (isAutoLocale(raw)) { applyEnvironmentLocale(); return true }
    return applyLocaleOption(raw)
}
func localeOption(value: JsonValue): Option<String> {
    let object = value.asObject()
    if (let Some(raw) <- object.get("lang")) {
        if (let Some(text) <- (raw as JsonString)) { return Some(text.getValue()) }
    }
    return None
}
func localeValue(value: JsonValue): Option<String> {
    if (let Some(raw) <- value.asObject().get("locale")) {
        if (let Some(text) <- (raw as JsonString)) { return Some(text.getValue()) }
    }
    return None
}
func usageText(): String {
    return tr("Usage: cangjie-lsp --sdk <target SDK> [--lang <auto|zh|en>]",
        "用法：cangjie-lsp --sdk <目标 SDK> [--lang <auto|zh|en>]")
}
func cliFailure(message: String): Int64 {
    getStdErr().writeln(message)
    getStdErr().writeln(usageText())
    return 2
}
func applyCliLocale(args: Array<String>): Option<String> {
    var found: Option<String> = None
    var index: Int64 = 0
    while (index < args.size) {
        let arg = args[index]
        if (arg == "--") { break }
        if (arg == "--lang") {
            if (index + 1 >= args.size) {
                throw IllegalArgumentException(tr("Option '--lang' requires a value.", "选项 '--lang' 需要一个值。"))
            }
            found = Some(args[index + 1]); index += 2; continue
        }
        if (arg.startsWith("--lang=")) { found = Some(arg[7..]); index++; continue }
        index++
    }
    if (let Some(raw) <- found) {
        if (!applyRequestedLocale(raw)) {
            throw IllegalArgumentException(tr("Invalid --lang value: '" + raw + "'.", "--lang 值无效：'" + raw + "'。"))
        }
    }
    return found
}

private func before(a: ProtocolPosition, b: ProtocolPosition): Bool {
    a.line < b.line || (a.line == b.line && a.character < b.character)
}

// Nonempty LSP ranges are half-open. A cursor or a point diagnostic can
// still select the other range at its start.
private func overlaps(start: ProtocolPosition, end: ProtocolPosition, span: SemanticLocation): Bool {
    if (start.line == span.start.line && start.character == span.start.character) { return true }
    before(start, span.end) && before(span.start, end)
}

class Server {
    let sdk: String
    let documents = DocumentStore()
    let semantics = HashMap<String, SemanticDocument>()
    let pluginActions = HashMap<String, ArrayList<(SemanticLocation, JsonValue)>>()
    let openedUris = HashMap<String, String>()
    let workspaceRoots = HashSet<String>()
    let removedSources = HashSet<String>()
    // Watcher events may arrive after analysis has already rejected a missing row.
    var lastSelectedFiles: Array<String> = []
    var currentGraph: Option<ProjectGraph> = None
    var analyzedDatabase = ""
    var compilationDatabase = ""
    let cliLocaleExplicit: Bool
    var versionedEdits = false
    var initialized = false
    var stopped = false
    var exiting = false
    var exitCode: Int64 = 1
    init(sdk: String, cliLocaleExplicit!: Bool = false) {
        this.sdk = sdk; this.cliLocaleExplicit = cliLocaleExplicit
    }

    func documentUri(path: String): String {
        return openedUris.get(path).getOrDefault({ => fileUri(path) })
    }
    func locationJson(location: SemanticLocation): JsonValue {
        return object([("uri", JsonString(documentUri(location.path))), ("range", rangeJson(location.start, location.end))])
    }
    func pluginDiagnostic(semantic: SemanticDocument, record: PluginDiagnosticRecord, span: SemanticLocation): JsonValue {
        let severity: Int64 = match (record.severity) {
            case PluginDiagSeverity.ERROR => 1
            case PluginDiagSeverity.WARNING => 2
            case PluginDiagSeverity.NOTE => 3
        }
        let source = if (record.pluginId.isEmpty()) { "cjcj-plugin" } else { record.pluginId }
        let result = object([("range", rangeJson(span.start, span.end)), ("severity", JsonInt(severity)),
            ("source", JsonString(source)), ("message", JsonString(record.message))])
        if (!record.code.isEmpty()) { result.put("code", JsonString(record.code)) }
        if (!record.related.isEmpty()) {
            let related = JsonArray()
            for (item in record.related) {
                related.add(object([("location", locationJson(semantic.PluginLocation(item.span))),
                    ("message", JsonString(item.message))]))
            }
            result.put("relatedInformation", related)
        }
        result
    }

    private func pluginEdit(semantic: SemanticDocument, fix: PluginQuickFix): JsonValue {
        // The plugin SDK encodes insertion as an empty span and deletion as
        // an empty replacement. Preserve edit order within each target URI.
        let changes = JsonObject()
        for (edit in fix.edits) {
            let span = semantic.PluginLocation(edit.span)
            let uri = documentUri(span.path)
            if (changes.get(uri).isNone()) { changes.put(uri, JsonArray()) }
            changes[uri].asArray().add(object([("range", rangeJson(span.start, span.end)),
                ("newText", JsonString(edit.replacement))]))
        }
        object([("changes", changes)])
    }

    func codeActions(params: JsonValue): JsonValue {
        let actions = JsonArray()
        let path = filePath(string(field(params, "textDocument"), "uri"))
        let cached = pluginActions.get(path) ?? return actions
        if (let Some(context) <- params.asObject().get("context")) {
            if (let Some(only) <- context.asObject().get("only")) {
                if (!only.asArray().getItems().any { kind => kind.asString().getValue() == "quickfix" }) { return actions }
            }
        }
        let range = field(params, "range")
        let start = position(field(range, "start"))
        let end = position(field(range, "end"))
        for ((span, action) in cached) {
            if (overlaps(start, end, span)) { actions.add(action) }
        }
        actions
    }
    func publish(path: String, version: Int64, items: Array<JsonValue>): Unit {
        send(object([("jsonrpc", JsonString("2.0")), ("method", JsonString("textDocument/publishDiagnostics")),
            ("params", object([("uri", JsonString(documentUri(path))), ("version", JsonInt(version)), ("diagnostics", JsonArray(items))]))]))
    }
    func addWorkspace(uri: String): Unit {
        let directory = filePath(uri)
        if (!FileInfo(directory).isDirectory()) { throw IllegalArgumentException("Workspace is not a directory") }
        workspaceRoots.add(directory)
    }
    func inWorkspace(path: String): Bool {
        var directory = parent(path)
        while (!directory.isEmpty()) {
            if (workspaceRoots.contains(directory)) { return true }
            let next = parent(directory)
            if (next == directory) { break }
            directory = next
        }
        return false
    }
    func projectDiagnostic(message: String): JsonValue {
        return object([("range", rangeJson(ProtocolPosition(0, 0), ProtocolPosition(0, 0))), ("severity", JsonInt(1)),
            ("source", JsonString("cangjie")), ("message", JsonString(message))])
    }
    func configure(value: JsonValue): Bool {
        var localeExplicit = false
        if (!cliLocaleExplicit) {
            if (let Some(raw) <- localeOption(value)) {
                if (applyRequestedLocale(raw)) { localeExplicit = !isAutoLocale(raw) }
            }
        }
        if (let Some(database) <- value.asObject().get("compilationDatabase")) {
            let next = database.asString().getValue()
            if (next != compilationDatabase) { removedSources.clear(); lastSelectedFiles = [] }
            compilationDatabase = next
        }
        return localeExplicit
    }
    func projectLocations(key: String, declarationsOnly!: Bool = false, includeDeclaration!: Bool = false): Array<SemanticLocation> {
        let result = ArrayList<SemanticLocation>(); let seen = HashSet<String>()
        for (semantic in semantics.values() where semantic.succeeded) {
            for (found in semantic.ExportedOccurrences(key, declarationsOnly: declarationsOnly, includeDeclaration: includeDeclaration)) {
                let identity = found.path + ":" + found.start.line.toString() + ":" + found.start.character.toString()
                if (seen.add(identity)) { result.add(found) }
            }
        }
        return result.toArray()
    }
    func workspaceHasChild(directory: String, opened: Array<DocumentSnapshot>): Bool {
        for (doc in opened where parent(parent(doc.uri)) == directory) { return true }
        if (!exists(directory)) { return false }
        for (child in Directory.readFrom(directory) where child.isDirectory()) {
            for (file in Directory.readFrom(Path(directory).join(child.name)) where
                file.isRegular() && file.name.endsWith(".cj") && !file.name.endsWith("_test.cj")) { return true }
        }
        return false
    }
    func analyze(): Unit {
        semantics.clear(); pluginActions.clear(); currentGraph = None; analyzedDatabase = ""
        let opened = documents.Snapshots()
        let sources = HashMap<String, DocumentSnapshot>()
        let openVersions = HashMap<String, Int64>()
        var project: Option<ProjectGraph> = None
        if (!compilationDatabase.isEmpty()) {
            try {
                let overlays = HashSet<String>()
                for (snapshot in opened) { overlays.add(snapshot.uri) }
                analyzedDatabase = String.fromUtf8(File.readFrom(compilationDatabase))
                let graph = ProjectGraph(compilationDatabase, analyzedDatabase, overlays, removedSources)
                lastSelectedFiles = graph.files.keys().toArray()
                project = Some(graph)
                currentGraph = project
            }
            catch (exception: Exception) {
                getStdErr().writeln("LSP_PROJECT_ERROR " + exception.message)
                for (snapshot in opened) { publish(snapshot.uri, snapshot.version, [projectDiagnostic(exception.message)]) }
                return
            }
        }
        // The compiler's source package consists of ordinary sibling .cj
        // files. Open buffers override disk, never the other way round.
        // Imported package/build configuration remains a separate project edge.
        if (let Some(graph) <- project) {
            for (snapshot in opened) {
                if (graph.files.contains(snapshot.uri)) { sources[snapshot.uri] = snapshot }
            }
            for (path in graph.files.keys() where !sources.contains(path)) {
                sources[path] = DocumentSnapshot(path, 0, String.fromUtf8(File.readFrom(path)))
            }
        }
        for (snapshot in opened) {
            if (project.isNone() && inWorkspace(snapshot.uri) && exists(parent(snapshot.uri))) {
                for (entry in Directory.readFrom(parent(snapshot.uri))) {
                    if (entry.isRegular() && entry.name.endsWith(".cj") && !entry.name.endsWith("_test.cj")) {
                        let path = documentPath(Path(parent(snapshot.uri)).join(entry.name).toString())
                        sources[path] = DocumentSnapshot(path, 0, String.fromUtf8(File.readFrom(path)))
                    }
                }
            }
        }
        for (snapshot in opened) {
            if (let Some(graph) <- project) {
                if (!graph.files.contains(snapshot.uri)) { publish(snapshot.uri, snapshot.version, [projectDiagnostic("Document is outside the selected compilation database")]); continue }
            }
            sources[snapshot.uri] = snapshot; openVersions[snapshot.uri] = snapshot.version
        }
        let snapshots = sources.values().toArray()
        for (snapshot in snapshots) {
            let peers = ArrayList<DocumentSnapshot>()
            var arguments: Array<String> = []
            if (let Some(graph) <- project) {
                let command = graph.files[snapshot.uri]
                arguments = command.semanticArguments()
                for (peer in snapshots) { if (command.files.contains(peer.uri)) { peers.add(peer) } }
            } else {
                for (peer in snapshots) { if (parent(peer.uri) == parent(snapshot.uri)) { peers.add(peer) } }
            }
            let semantic = try {
                let leaf = project.isNone() && inWorkspace(snapshot.uri) && !workspaceHasChild(parent(snapshot.uri), opened)
                SemanticDocument(snapshot, sdk, companions: peers.toArray(), compilerArguments: arguments, noSubpackages: leaf)
            }
                catch (exception: Exception) {
                    getStdErr().writeln("LSP_PROJECT_ANALYSIS_ERROR " + exception.message)
                    if (let Some(version) <- openVersions.get(snapshot.uri)) { publish(snapshot.uri, version, [projectDiagnostic(exception.message)]) }
                    continue
                }
            semantics[snapshot.uri] = semantic
            let items = ArrayList<JsonValue>()
            var hasError = false
            getStdErr().writeln("LSP_ANALYSIS sdk=" + sdk + " file=" + snapshot.uri +
                " succeeded=" + semantic.succeeded.toString() + " errors=" + semantic.diagnostics.GetErrorCount().toString())
            for (record in semantic.pluginDiagnostics) {
                let span = semantic.PluginLocation(record.span)
                if (span.path != snapshot.uri) { continue }
                let item = pluginDiagnostic(semantic, record, span)
                if (let PluginDiagSeverity.ERROR <- record.severity) { hasError = true }
                items.add(item)
                for (fix in record.fixes) {
                    let action = object([("title", JsonString(fix.title)), ("kind", JsonString("quickfix")),
                        ("diagnostics", JsonArray([item])), ("edit", pluginEdit(semantic, fix))])
                    if (!pluginActions.contains(span.path)) { pluginActions[span.path] = ArrayList<(SemanticLocation, JsonValue)>() }
                    pluginActions[span.path].add((span, action))
                }
            }
            for (diag in semantic.records where !semantic.IsPluginMirror(diag)) {
                let begin = if (diag.isRefactor) { diag.mainHint.range.begin } else { diag.start }
                let end = if (diag.isRefactor) { diag.mainHint.range.end } else { diag.end }
                // Configuration/import failures may have no source location.
                // Publish their real message on the document whose analysis
                // failed; never turn that failure into an empty diagnostic set.
                var first = ProtocolPosition(0, 0)
                var last = ProtocolPosition(0, 0)
                if (begin.fileID != 0) {
                    let source = semantic.compiler.GetSourceManager().GetSource(begin.fileID)
                    if (source.path != snapshot.uri) { continue }
                    let beginOffset = source.PosToOffset(begin)
                    let endOffset = if (end.fileID == begin.fileID) { source.PosToOffset(end) } else { beginOffset }
                    first = ProtocolPositionAt(source.buffer, beginOffset)
                    last = ProtocolPositionAt(source.buffer, max(beginOffset, endOffset))
                }
                let message = localizedDiagnosticMessage(diag)
                if (begin.fileID == 0) {
                    getStdErr().writeln("LSP_ANALYSIS_DIAGNOSTIC sdk=" + sdk + " file=" + snapshot.uri +
                        " succeeded=" + semantic.succeeded.toString() + " message=" + message)
                }
                let severity: Int64 = match (diag.diagSeverity) {
                    case DiagSeverity.DS_ERROR => 1
                    case DiagSeverity.DS_WARNING => 2
                    case DiagSeverity.DS_NOTE => 3
                    case _ => 4
                }
                if (severity == 1) { hasError = true }
                items.add(object([("range", rangeJson(first, last)),
                    ("severity", JsonInt(severity)), ("source", JsonString("cangjie")), ("message", JsonString(message))]))
            }
            if (!semantic.succeeded && !hasError) {
                // This reports the actual Compile result, not a guessed type
                // error. A failure located in another file still invalidates
                // this snapshot and must not look like successful analysis.
                items.add(object([("range", rangeJson(ProtocolPosition(0, 0), ProtocolPosition(0, 0))),
                    ("severity", JsonInt(1)), ("source", JsonString("cangjie")),
                    ("message", JsonString(tr("Frontend analysis failed; see compiler diagnostics for this snapshot",
                        "前端分析失败；请查看此快照的编译器诊断信息"))) ]))
            }
            if (let Some(version) <- openVersions.get(snapshot.uri)) { publish(snapshot.uri, version, items.toArray()) }
        }
    }
    func receive(value: JsonValue): Unit {
        let request = value.asObject()
        let id = request.get("id")
        if (string(value, "jsonrpc") != "2.0") { error(id.getOrDefault({ => JsonNull() }), -32600, "Invalid JSON-RPC version"); return }
        let method = string(value, "method")
        if (method == "exit") { exiting = true; exitCode = if (stopped) { 0 } else { 1 }; return }
        if (stopped) { if (let Some(key) <- id) { error(key, -32600, "Server has shut down") }; return }
        if (method == "initialize") {
            if (initialized) { if (let Some(key) <- id) { error(key, -32600, "Already initialized") }; return }
            let key = id.getOrThrow()
            if (let Some(params) <- request.get("params")) {
                if (let Some(folders) <- params.asObject().get("workspaceFolders")) {
                    if (let Some(list) <- (folders as JsonArray)) {
                        for (folder in list.getItems()) { addWorkspace(string(folder, "uri")) }
                    }
                }
                if (workspaceRoots.isEmpty()) {
                    if (let Some(root) <- params.asObject().get("rootUri")) {
                        if (let Some(uri) <- (root as JsonString)) { addWorkspace(uri.getValue()) }
                    }
                }
            }
            var initializationLocaleExplicit = false
            if (let Some(params) <- request.get("params")) {
                if (let Some(options) <- params.asObject().get("initializationOptions")) {
                    initializationLocaleExplicit = configure(options)
                }
                if (!cliLocaleExplicit && !initializationLocaleExplicit) {
                    if (let Some(raw) <- localeValue(params)) { applyRequestedLocale(raw) }
                }
            }
            if (let Some(params) <- request.get("params")) {
                if (let Some(capabilities) <- params.asObject().get("capabilities")) {
                    if (let Some(workspace) <- capabilities.asObject().get("workspace")) {
                        if (let Some(edit) <- workspace.asObject().get("workspaceEdit")) {
                            if (let Some(changes) <- edit.asObject().get("documentChanges")) { versionedEdits = changes.asBool().getValue() }
                        }
                    }
                }
            }
            initialized = true
            response(key, object([("capabilities", object([("positionEncoding", JsonString("utf-16")),
                ("textDocumentSync", object([("openClose", JsonBool(true)), ("change", JsonInt(2))])),
                ("definitionProvider", JsonBool(true)), ("referencesProvider", JsonBool(true)),
                ("documentHighlightProvider", JsonBool(true)), ("hoverProvider", JsonBool(true)),
                ("codeActionProvider", JsonBool(true)),
                ("renameProvider", object([("prepareProvider", JsonBool(true))])),
                ("completionProvider", object([("resolveProvider", JsonBool(false)), ("triggerCharacters", JsonArray([JsonString(".")]))]))])),
                ("serverInfo", object([("name", JsonString("cangjie-lsp")), ("version", JsonString("0.1.0"))]))]))
            return
        }
        if (!initialized) { if (let Some(key) <- id) { error(key, -32002, "Server not initialized") }; return }
        if (method == "shutdown") { response(id.getOrThrow(), JsonNull()); stopped = true; return }
        if (method == "initialized" || method == "$/cancelRequest") { return }
        let params = request.get("params").getOrDefault({ => JsonObject() })
        if (method == "workspace/didChangeConfiguration") { configure(field(params, "settings")); analyze(); return }
        if (method == "workspace/didChangeWatchedFiles") {
            for (change in field(params, "changes").asArray().getItems()) {
                let path = filePath(string(change, "uri"))
                if (number(change, "type") == 3) {
                    for (file in lastSelectedFiles) {
                        var ancestor = file
                        while (!ancestor.isEmpty()) {
                            if (ancestor == path) { removedSources.add(file); break }
                            let next = parent(ancestor)
                            if (next == ancestor) { break }
                            ancestor = next
                        }
                    }
                } else { removedSources.remove(path) }
            }
            // Re-read unopened siblings after the client's real file event;
            // the immutable open overlays still win during analysis.
            analyze(); return
        }
        if (method == "textDocument/didOpen") {
            let doc = field(params, "textDocument"); let path = filePath(string(doc, "uri"))
            documents.Open(path, number(doc, "version"), string(doc, "text")); openedUris[path] = string(doc, "uri"); analyze(); return
        }
        if (method == "textDocument/didChange") {
            let doc = field(params, "textDocument"); let changes = ArrayList<TextChange>()
            for (item in field(params, "contentChanges").asArray().getItems()) {
                var range: Option<(ProtocolPosition, ProtocolPosition)> = None
                if (let Some(r) <- item.asObject().get("range")) { range = Some((position(field(r, "start")), position(field(r, "end")))) }
                changes.add(TextChange(string(item, "text"), range: range))
            }
            documents.Change(filePath(string(doc, "uri")), number(doc, "version"), changes.toArray()); analyze(); return
        }
        if (method == "textDocument/didClose") {
            let path = filePath(string(field(params, "textDocument"), "uri")); let old = documents.Get(path)
            documents.Close(path); semantics.remove(path); publish(path, old.version, []); openedUris.remove(path); analyze(); return
        }
        if (method == "textDocument/codeAction") {
            response(id.getOrThrow(), codeActions(params)); return
        }
        if (method == "textDocument/completion") {
            // Refresh real disk/configuration inputs; open buffer overlays remain authoritative.
            analyze()
            let path = filePath(string(field(params, "textDocument"), "uri"))
            let completion = CompletionRequest(sdk, semantics, compilationDatabase, analyzedDatabase, currentGraph, path, position(field(params, "position")))
            let result = completion.result()
            completion.validateSnapshots(documents.Snapshots())
            response(id.getOrThrow(), result); return
        }
        if (method == "textDocument/prepareRename" || method == "textDocument/rename") {
            if (!versionedEdits) { throw IllegalArgumentException("Rename requires versioned documentChanges capability") }
            let path = filePath(string(field(params, "textDocument"), "uri"))
            let name = if (method == "textDocument/rename") { string(params, "newName") } else { "" }
            if (method == "textDocument/rename" && name.isEmpty()) { throw IllegalArgumentException("Empty rename identifier") }
            let transaction = RenameTransaction(sdk, semantics, compilationDatabase, analyzedDatabase, currentGraph, path, position(field(params, "position")), name)
            if (method == "textDocument/prepareRename") {
                response(id.getOrThrow(), object([("range", rangeJson(transaction.requestLocation.start, transaction.requestLocation.end)),
                    ("placeholder", JsonString(transaction.target.name))]))
            } else {
                transaction.validate()
                response(id.getOrThrow(), transaction.result(documents.Snapshots(), { p => documentUri(p) }))
            }
            return
        }
        if (method == "textDocument/definition" || method == "textDocument/references" ||
            method == "textDocument/documentHighlight" || method == "textDocument/hover") {
            let path = filePath(string(field(params, "textDocument"), "uri")); let semantic = match (semantics.get(path)) { case Some(value) => value; case None =>
                if (compilationDatabase.isEmpty()) { throw IllegalArgumentException("Document has no semantic snapshot") }
                response(id.getOrThrow(), JsonNull()); return }
            if (!semantic.succeeded) { response(id.getOrThrow(), JsonNull()); return }
            let pos = position(field(params, "position"))
            if (method == "textDocument/hover") {
                if (let Some(found) <- semantic.Hover(pos)) {
                    response(id.getOrThrow(), object([("contents", object([
                        ("kind", JsonString("plaintext")), ("value", JsonString(found.text))])),
                        ("range", rangeJson(found.location.start, found.location.end))]))
                } else { response(id.getOrThrow(), JsonNull()) }
            } else if (method == "textDocument/documentHighlight") {
                let highlights = ArrayList<JsonValue>()
                // References resolves declaration identity, including shadowing.
                // LSP highlights belong only to the requested document.
                for (found in semantic.References(pos, includeDeclaration: true)) {
                    if (found.path == path) {
                        highlights.add(object([("range", rangeJson(found.start, found.end)), ("kind", JsonInt(1))]))
                    }
                }
                response(id.getOrThrow(), JsonArray(highlights))
            } else if (method == "textDocument/definition") {
                let key = semantic.ExportedTarget(pos)
                if (!compilationDatabase.isEmpty() && !key.isEmpty()) {
                    let found = projectLocations(key, declarationsOnly: true)
                    response(id.getOrThrow(), if (found.size == 1) { locationJson(found[0]) } else { JsonNull() })
                } else if (let Some(found) <- semantic.Definition(pos)) { response(id.getOrThrow(), locationJson(found)) }
                else { response(id.getOrThrow(), JsonNull()) }
            } else {
                let include = field(field(params, "context"), "includeDeclaration").asBool().getValue()
                let results = ArrayList<JsonValue>()
                let key = semantic.ExportedTarget(pos)
                let found = if (!compilationDatabase.isEmpty() && !key.isEmpty()) { projectLocations(key, includeDeclaration: include) }
                    else { semantic.References(pos, includeDeclaration: include) }
                for (location in found) { results.add(locationJson(location)) }
                response(id.getOrThrow(), JsonArray(results))
            }
            return
        }
        if (let Some(key) <- id) { error(key, -32601, "Method not found: " + method) }
    }
}

main(args: Array<String>): Int64 {
    applyEnvironmentLocale()
    var cliLocale: Option<String> = None
    try { cliLocale = applyCliLocale(args) }
    catch (exception: Exception) { return cliFailure(exception.message) }

    var help = false
    var version = false
    var sdk = ""
    var index: Int64 = 0
    while (index < args.size) {
        let arg = args[index]
        if (arg == "--help" || arg == "-h") { help = true; index++; continue }
        if (arg == "--version" || arg == "-v") { version = true; index++; continue }
        if (arg == "--lang") { index += 2; continue }
        if (arg.startsWith("--lang=")) { index++; continue }
        if (arg == "--sdk") {
            if (index + 1 >= args.size) {
                return cliFailure(tr("Option '--sdk' requires a value.", "选项 '--sdk' 需要一个值。"))
            }
            sdk = args[index + 1]; index += 2; continue
        }
        if (arg.startsWith("--sdk=")) { sdk = arg[6..]; index++; continue }
        return cliFailure(tr("Unknown option: '" + arg + "'.", "未知选项：'" + arg + "'。"))
    }
    if (help) { getStdOut().writeln(usageText()); return 0 }
    if (version) { getStdOut().writeln(tr("cangjie-lsp 0.1.0", "仓颉语言服务器 0.1.0")); return 0 }
    if (sdk.isEmpty()) { return cliFailure(tr("Option '--sdk' is required.", "必须提供选项 '--sdk'。")) }
    prepareStdio()
    let explicit = cliLocale.map { raw => !isAutoLocale(raw) }.getOrDefault({ => false })
    let server = Server(sdk, cliLocaleExplicit: explicit); let framer = MessageFramer(); let buffer = Array<UInt8>(4096, repeat: 0)
    try {
        while (!server.exiting) {
            let count = readInput(buffer)
            if (count == 0) { framer.EndOfInput(); return if (server.stopped) { 0 } else { 1 } }
            for (text in framer.Feed(buffer[0..count])) {
                var parsed: Option<JsonValue> = None
                try { parsed = Some(JsonValue.fromStr(text)) }
                catch (exception: Exception) { error(JsonNull(), -32700, "Parse error"); continue }
                let value = parsed.getOrThrow()
                try { server.receive(value) }
                catch (exception: Exception) {
                    if (let Some(obj) <- (value as JsonObject)) {
                        if (let Some(id) <- obj.get("id")) { error(id, -32602, exception.message) }
                        else { getStdErr().writeln(exception.message) }
                    } else { error(JsonNull(), -32600, "Invalid request") }
                }
                if (server.exiting) { break }
            }
        }
    } catch (exception: Exception) { getStdErr().writeln(exception.message); return 2 }
    return server.exitCode
}

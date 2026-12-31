package cangjie_lsp

import std.collection.*
import std.sync.*
import std.env.{getStdOut, getStdErr, getVariable}
import std.convert.*
import std.fs.*
import std.sort.*
import stdx.encoding.json.*
import cangjie_lsp_core.*
import cangjie_lsp_protocol.*
import cjcj::basic.{DiagSeverity, applyLocaleOption, tr}
import cjcj::frontend.{PluginDiagnosticRecord, PluginQuickFix, PluginSpan}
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
private let output = Mutex()
func send(value: JsonValue): Unit {
    let frame = EncodeMessage(value.toString())
    synchronized(output) { getStdOut().write(frame); getStdOut().flush() }
}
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
    let worker = AnalysisWorker()
    var locale: Option<String> = None
    let openedUris = HashMap<String, String>()
    let workspaceRoots = HashSet<String>()
    let removedSources = HashSet<String>()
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

    func addWorkspace(uri: String): Unit {
        let directory = filePath(uri)
        if (!FileInfo(directory).isDirectory()) { throw IllegalArgumentException("Workspace is not a directory") }
        workspaceRoots.add(directory)
    }
    func configure(value: JsonValue): Bool {
        var localeExplicit = false
        if (!cliLocaleExplicit) {
            if (let Some(raw) <- localeOption(value)) {
                if (initialized) { locale = Some(raw) }
                else if (applyRequestedLocale(raw)) { localeExplicit = !isAutoLocale(raw) }
            }
        }
        if (let Some(database) <- value.asObject().get("compilationDatabase")) {
            let next = database.asString().getValue()
            if (next != compilationDatabase) { removedSources.clear() }
            compilationDatabase = next
        }
        return localeExplicit
    }

    private func schedule(invalidate!: Bool = false, closed!: String = ""): Unit {
        worker.submit(SemanticSnapshot(sdk, documents.Snapshots(), openedUris.clone(), workspaceRoots.clone(),
            removedSources.clone(), compilationDatabase, versionedEdits, locale), invalidate, closed)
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
                ("documentSymbolProvider", JsonBool(true)), ("definitionProvider", JsonBool(true)), ("referencesProvider", JsonBool(true)),
                ("documentHighlightProvider", JsonBool(true)), ("hoverProvider", JsonBool(true)),
                ("codeActionProvider", JsonBool(true)),
                ("renameProvider", object([("prepareProvider", JsonBool(true))])),
                ("completionProvider", object([("resolveProvider", JsonBool(false)), ("triggerCharacters", JsonArray([JsonString(".")]))]))])),
                ("serverInfo", object([("name", JsonString("cangjie-lsp")), ("version", JsonString("0.1.0"))]))]))
            return
        }
        if (!initialized) { if (let Some(key) <- id) { error(key, -32002, "Server not initialized") }; return }
        if (method == "shutdown") { worker.stop(); response(id.getOrThrow(), JsonNull()); stopped = true; return }
        if (method == "initialized") { return }
        let params = request.get("params").getOrDefault({ => JsonObject() })
        if (method == "$/cancelRequest") {
            if (let Some(obj) <- (params as JsonObject)) {
                if (let Some(cancelId) <- obj.get("id")) {
                    worker.cancel(cancelId)
                }
            }
            return
        }
        if (method == "workspace/didChangeConfiguration") { configure(field(params, "settings")); schedule(invalidate: true); return }
        if (method == "workspace/didChangeWatchedFiles") {
            for (change in field(params, "changes").asArray().getItems()) {
                let path = filePath(string(change, "uri"))
                if (number(change, "type") == 3) {
                    for (file in worker.selectedFiles(compilationDatabase)) {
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
            schedule(invalidate: true); return
        }
        if (method == "textDocument/didOpen") {
            let doc = field(params, "textDocument"); let path = filePath(string(doc, "uri"))
            documents.Open(path, number(doc, "version"), string(doc, "text"))
            openedUris[path] = string(doc, "uri")
            schedule()
            return
        }
        if (method == "textDocument/didChange") {
            let doc = field(params, "textDocument"); let changes = ArrayList<TextChange>()
            for (item in field(params, "contentChanges").asArray().getItems()) {
                var range: Option<(ProtocolPosition, ProtocolPosition)> = None
                if (let Some(r) <- item.asObject().get("range")) { range = Some((position(field(r, "start")), position(field(r, "end")))) }
                changes.add(TextChange(string(item, "text"), range: range))
            }
            documents.Change(filePath(string(doc, "uri")), number(doc, "version"), changes.toArray())
            schedule()
            return
        }
        if (method == "textDocument/didClose") {
            let path = filePath(string(field(params, "textDocument"), "uri")); let old = documents.Get(path)
            documents.Close(path)
            let uri = openedUris.remove(path).getOrThrow()
            schedule(invalidate: true, closed: path)
            send(diagnosticsMessage(uri, old.version, []))
            return
        }

        if (let Some(key) <- id) {
            if (!["textDocument/completion", "textDocument/definition", "textDocument/hover",
                "textDocument/documentSymbol", "textDocument/references", "textDocument/documentHighlight",
                "textDocument/codeAction", "textDocument/rename", "textDocument/prepareRename"].contains(method)) {
                error(key, -32601, "Method not found: " + method)
                return
            }
            if (method == "textDocument/completion" && worker.databaseChanged(compilationDatabase)) {
                schedule(invalidate: true)
            }
            worker.request(key, method, params, documents)
        }
    }
}

func diagnosticsMessage(uri: String, version: Int64, items: Array<JsonValue>): JsonValue {
    object([("jsonrpc", JsonString("2.0")), ("method", JsonString("textDocument/publishDiagnostics")),
        ("params", object([("uri", JsonString(uri)), ("version", JsonInt(version)), ("diagnostics", JsonArray(items))]))])
}

// Built privately on the worker from immutable document views. After commit
// no maps, actions or compiler resources in this generation may be modified.
class SemanticSnapshot {
    let sdk: String
    let opened: Array<DocumentSnapshot>
    let openedUris: HashMap<String, String>
    let workspaceRoots: HashSet<String>
    let removedSources: HashSet<String>
    let compilationDatabase: String
    let versionedEdits: Bool
    let locale: Option<String>
    let notifications = ArrayList<JsonValue>()
    let semantics = HashMap<String, SemanticDocument>()
    let packages = HashMap<String, PackageAnalysis>()
    let projectPackages = HashSet<String>()
    let failedPackages = HashSet<String>()
    let lastGood = HashMap<String, PackageAnalysis>()
    let recovery = HashMap<String, SemanticDocument>()
    let pluginActions = HashMap<String, ArrayList<(SemanticLocation, JsonValue)>>()
    var currentGraph: Option<ProjectGraph> = None
    var analyzedDatabase = ""

    init(sdk: String, opened: Array<DocumentSnapshot>, uris: HashMap<String, String>, roots: HashSet<String>,
        removed: HashSet<String>, database: String, versioned: Bool, locale: Option<String>) {
        this.sdk = sdk
        this.opened = opened
        openedUris = uris
        workspaceRoots = roots
        removedSources = removed
        compilationDatabase = database
        versionedEdits = versioned
        this.locale = locale
    }

    func documentUri(path: String): String {
        return openedUris.get(path).getOrDefault({ => fileUri(path) })
    }
    func locationJson(location: SemanticLocation): JsonValue {
        return object([("uri", JsonString(documentUri(location.path))), ("range", rangeJson(location.start, location.end))])
    }
    private func pluginDiagnostic(record: PluginDiagnosticRecord, span: SemanticLocation): JsonObject {
        let severity: Int64 = match (record.severity) {
            case PluginDiagSeverity.ERROR => 1
            case PluginDiagSeverity.WARNING => 2
            case PluginDiagSeverity.NOTE => 3
        }
        let source = if (record.pluginId.isEmpty()) { "cjcj-plugin" } else { record.pluginId }
        let result = object([("range", rangeJson(span.start, span.end)), ("severity", JsonInt(severity)),
            ("source", JsonString(source)), ("message", JsonString(record.message))])
        if (!record.code.isEmpty()) { result.put("code", JsonString(record.code)) }
        result
    }

    private func pluginEdit(resolve: (PluginSpan) -> SemanticLocation, fix: PluginQuickFix): JsonValue {
        // The plugin SDK encodes insertion as an empty span and deletion as
        // an empty replacement. Preserve edit order within each target URI.
        let changes = JsonObject()
        for (edit in fix.edits) {
            let span = resolve(edit.span)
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
        notifications.add(diagnosticsMessage(documentUri(path), version, items))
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
    func projectWarning(message: String): JsonValue {
        return object([("range", rangeJson(ProtocolPosition(0, 0), ProtocolPosition(0, 0))), ("severity", JsonInt(2)),
            ("source", JsonString("cangjie")), ("message", JsonString(message))])
    }
    func projectLocations(key: String, declarationsOnly!: Bool = false, includeDeclaration!: Bool = false): Array<SemanticLocation> {
        let result = ArrayList<SemanticLocation>(); let seen = HashSet<String>()
        for (unit in packages.values()) {
            let semantic = unit.document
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

    func analyze(previous: SemanticSnapshot, closed: HashSet<String>, libraries: AnalysisLibraries, cancelled: () -> Bool): Unit {
        // A closed overlay can still have the same path as its broken disk
        // replacement. Preserve recovery only for unaffected packages.
        for ((key, unit) in previous.lastGood) {
            if (closed.isEmpty() || !unit.sources.any { source => closed.contains(source.uri) }) {
                lastGood[key] = unit
            }
        }
        try {
            if (let Some(raw) <- locale) { applyRequestedLocale(raw) }
            refresh(previous, libraries, cancelled)
        } catch (exception: Exception) {
            getStdErr().writeln("LSP_PROJECT_ERROR " + exception.message)
            retire(previous)
            semantics.clear(); recovery.clear(); packages.clear(); pluginActions.clear(); currentGraph = None
            notifications.clear()
            for (snapshot in opened) { publish(snapshot.uri, snapshot.version, [projectDiagnostic(exception.message)]) }
        }
        for (key in lastGood.keys().toArray() where !packages.contains(key)) { lastGood.remove(key) }
    }

    // Both abort and commit can share cache hits with the retained generation.
    // Release only the units no longer reachable from either retained index.
    func retire(keep: SemanticSnapshot): Unit {
        for ((key, unit) in packages) {
            if (!unit.document.succeeded && !keep.owns(key, unit)) { unit.release() }
        }
        for ((key, unit) in lastGood) {
            if (!keep.owns(key, unit)) { unit.release() }
        }
    }

    private func owns(key: String, unit: PackageAnalysis): Bool {
        let cached = if (unit.document.succeeded) { lastGood.get(key) } else { packages.get(key) }
        cached.map { entry => refEq(entry, unit) } ?? false
    }

    private func refresh(previous: SemanticSnapshot, libraries: AnalysisLibraries, cancelled: () -> Bool): Unit {
        let sources = HashMap<String, DocumentSnapshot>()
        let groups = HashMap<String, HashSet<String>>()
        for (snapshot in opened) { sources[snapshot.uri] = snapshot }
        if (!compilationDatabase.isEmpty()) {
            let contents = String.fromUtf8(File.readFrom(compilationDatabase))
            let graph = previous.currentGraph.filter { old =>
                compilationDatabase == previous.compilationDatabase && contents == previous.analyzedDatabase &&
                    old.pathsCurrent()
            }.getOrDefault({ => ProjectGraph(compilationDatabase, contents, HashSet<String>(sources.keys()), removedSources) })
            analyzedDatabase = contents
            currentGraph = Some(graph)
            for ((key, command) in graph.commands) {
                groups[key] = command.files
                if (!command.moduleName.isEmpty()) { projectPackages.add(command.moduleName) }
            }
            for (snapshot in opened where !graph.files.contains(snapshot.uri)) {
                publish(snapshot.uri, snapshot.version, [projectDiagnostic("Document is outside the selected compilation database")])
            }
        } else {
            analyzedDatabase = ""
            for (snapshot in opened) {
                let directory = parent(snapshot.uri)
                if (!groups.contains(directory)) {
                    let paths = HashSet<String>()
                    groups[directory] = paths
                    if (inWorkspace(snapshot.uri) && exists(directory)) {
                        for (entry in Directory.readFrom(directory) where entry.isRegular() &&
                            entry.name.endsWith(".cj") && !entry.name.endsWith("_test.cj")) {
                            paths.add(documentPath(Path(directory).join(entry.name).toString()))
                        }
                    }
                }
                groups[directory].add(snapshot.uri)
            }
        }
        let inputs = AnalysisInputs(compilationDatabase, analyzedDatabase, libraries)
        for ((key, files) in groups) {
            if (cancelled()) { return }
            let paths = files.toArray()
            sort(paths)
            try {
                let peers = paths.map { path => sources.get(path).getOrDefault({ =>
                    DocumentSnapshot(path, 0, String.fromUtf8(File.readFrom(path)))
                }) }
                let arguments = currentGraph.map { graph => graph.commands[key].semanticArguments() } ?? Array<String>()
                let leaf = currentGraph.isNone() && inWorkspace(paths[0]) && !workspaceHasChild(key, opened)
                let (context, macroWarnings) = inputs.context(peers, arguments, leaf)
                for (warning in macroWarnings) { getStdErr().writeln("LSP_MACRO_RETAINED " + warning) }
                let hashes = peers.map { peer => peer.text.hashCode() }
                if (cancelled()) { return }
                let unit = analyzePackage(key, peers, arguments, leaf, context, hashes, previous.packages.get(key), cancelled)
                packages[key] = unit
                if (unit.document.succeeded) { lastGood[key] = unit }
                if (cancelled()) { return }
                if (let Some(graph) <- currentGraph) {
                    if (unit.document.succeeded) {
                        let moduleName = graph.commands[key].moduleName
                        let name = unit.document.SourcePackageName()
                        if (moduleName.isEmpty() || name == moduleName || name.startsWith(moduleName + ".")) {
                            projectPackages.add(name)
                        }
                    } else { failedPackages.add(paths[0]) }
                }
                let fallback = lastGood.get(key).filter { _ => unit.document.CanRecover() }
                for (i in 0..peers.size) {
                    if (cancelled()) { return }
                    let peer = peers[i]
                    let view = SemanticDocument(peer, unit.document)
                    semantics[peer.uri] = view
                    if (let Some(good) <- fallback) {
                        recovery[peer.uri] = SemanticDocument(good.sources[i], good.document)
                    }
                    if (sources.contains(peer.uri)) { publishAnalysis(view, extraWarnings: macroWarnings) }
                }
            } catch (exception: Exception) {
                if (currentGraph.isSome()) { failedPackages.add(paths[0]) }
                getStdErr().writeln("LSP_PROJECT_ANALYSIS_ERROR " + exception.message)
                for (path in paths) {
                    if (let Some(snapshot) <- sources.get(path)) {
                        publish(path, snapshot.version, [projectDiagnostic(exception.message)])
                    }
                }
            }
        }
    }

    private func analyzePackage(key: String, peers: Array<DocumentSnapshot>, arguments: Array<String>, leaf: Bool,
        context: String, hashes: Array<Int64>, previous: Option<PackageAnalysis>, cancelled: () -> Bool): PackageAnalysis {
        if (let Some(good) <- lastGood.get(key)) {
            if (good.context != context) { lastGood.remove(key) }
        }
        if (let Some(old) <- previous) {
            if (old.matches(peers, context, hashes)) { return old }
        }
        if (let Some(good) <- lastGood.get(key)) {
            if (good.matches(peers, context, hashes)) {
                return good
            }
        }
        let semantic = SemanticDocument(peers[0], sdk, companions: peers, compilerArguments: arguments, noSubpackages: leaf,
            cancelled: cancelled)
        let unit = PackageAnalysis(peers, context, hashes, semantic)
        getStdErr().writeln("LSP_ANALYSIS sdk=" + sdk + " file=" + peers[0].uri +
            " succeeded=" + semantic.succeeded.toString() + " errors=" + semantic.diagnostics.GetErrorCount().toString() +
            " files=" + peers.size.toString())
        unit
    }

    func addPluginDiagnostics(path: String, records: Array<PluginDiagnosticRecord>,
        resolve: (PluginSpan) -> SemanticLocation, items: ArrayList<JsonValue>): Bool {
        let published = HashMap<String, JsonObject>()
        let related = HashSet<String>()
        let fixes = HashSet<String>()
        var hasError = false
        for (record in records) {
            let span = resolve(record.span)
            if (span.path != path) { continue }
            // Key the local diagnostic before adding related information. The
            // raw ID distinguishes anonymous plugins from the fallback label.
            let candidate = pluginDiagnostic(record, span)
            let key = JsonArray([JsonString(record.pluginId), candidate]).toString()
            if (!published.contains(key)) {
                published[key] = candidate
                items.add(candidate)
                if (let PluginDiagSeverity.ERROR <- record.severity) { hasError = true }
            }
            let item = published[key]
            for (info in record.related) {
                let entry = object([("location", locationJson(resolve(info.span))), ("message", JsonString(info.message))])
                if (!related.add(JsonArray([JsonString(key), entry]).toString())) { continue }
                if (item.get("relatedInformation").isNone()) { item.put("relatedInformation", JsonArray()) }
                item["relatedInformation"].asArray().add(entry)
            }
            for (fix in record.fixes) {
                let edit = pluginEdit(resolve, fix)
                let title = JsonString(fix.title)
                if (!fixes.add(JsonArray([JsonString(key), title, edit]).toString())) { continue }
                let action = object([("title", title), ("kind", JsonString("quickfix")),
                    ("diagnostics", JsonArray([item])), ("edit", edit)])
                if (!pluginActions.contains(path)) { pluginActions[path] = ArrayList<(SemanticLocation, JsonValue)>() }
                pluginActions[path].add((span, action))
            }
        }
        hasError
    }

    private func publishAnalysis(semantic: SemanticDocument, extraWarnings!: Array<String> = []): Unit {
        let snapshot = semantic.snapshot
        let items = ArrayList<JsonValue>()
        var hasError = addPluginDiagnostics(snapshot.uri, semantic.pluginDiagnostics,
            { span => semantic.PluginLocation(span) }, items)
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
        if (!semantic.failure.isEmpty()) {
            items.add(projectDiagnostic(semantic.failure))
        } else if (!semantic.succeeded && !hasError) {
            // This reports the actual Compile result, not a guessed type
            // error. A failure located in another file still invalidates
            // this snapshot and must not look like successful analysis.
            items.add(object([("range", rangeJson(ProtocolPosition(0, 0), ProtocolPosition(0, 0))),
                ("severity", JsonInt(1)), ("source", JsonString("cangjie")),
                ("message", JsonString(tr("Frontend analysis failed; see compiler diagnostics for this snapshot",
                    "前端分析失败；请查看此快照的编译器诊断信息"))) ]))
        }
        for (warning in extraWarnings) {
            items.add(projectWarning(warning))
        }
        publish(snapshot.uri, snapshot.version, items.toArray())
    }
    // Never project an old token onto changed text. Only reuse a query
    // before the edit, with the same complete line and lexical prefix.
    private func unchanged(path: String, point: ProtocolPosition): Bool {
        let live = semantics.get(path) ?? return false
        let good = recovery.get(path) ?? return false
        !live.HasErrorAt(point) && samePrefix(live.snapshot.text, good.snapshot.text, point)
    }

    private func recoveryDocument(path: String, point: ProtocolPosition): Option<SemanticDocument> {
        if (!unchanged(path, point)) { return None }
        let old = recovery[path]
        if (let Some(target) <- old.Definition(point)) {
            if (!unchanged(target.path, target.start)) { return None }
        }
        Some(old)
    }

    private func hover(doc: SemanticDocument, point: ProtocolPosition): Option<SemanticHover> {
        if (let Some(found) <- doc.Hover(point)) { return Some(found) }
        let old = recoveryDocument(doc.snapshot.uri, point) ?? return None
        old.Hover(point)
    }

    func query(method: String, params: JsonValue, live: Option<DocumentSnapshot>,
        cancelled!: () -> Bool = { => false }): JsonValue {
        if (method == "textDocument/documentSymbol") {
            let path = filePath(string(field(params, "textDocument"), "uri"))
            let symbols = JsonArray()
            if (let Some(doc) <- semantics.get(path)) {
                for ((name, kind, span) in doc.Symbols()) {
                    let range = rangeJson(span.start, span.end)
                    symbols.add(object([("name", JsonString(name)), ("kind", JsonInt(kind)),
                        ("range", range), ("selectionRange", range)]))
                }
            }
            return symbols
        }
        if (method == "textDocument/codeAction") {
            return codeActions(params)
        }
        if (method == "textDocument/completion") {
            let path = filePath(string(field(params, "textDocument"), "uri"))
            let point = position(field(params, "position"))
            let prior = recoveryDocument(path, point)
            let doc = semantics.get(path).getOrThrow()
            let valid = currentGraph.map { graph =>
                failedPackages.all { file => graph.files[path].files.contains(file) }
            } ?? true
            let completion = CompletionRequest(doc, projectPackages, valid, point, prior, live)
            return completion.result()
        }
        if (method == "textDocument/prepareRename" || method == "textDocument/rename") {
            if (!compilationDatabase.isEmpty() && currentGraph.isNone()) { throw IllegalArgumentException("Invalid project graph") }
            if (!versionedEdits) { throw IllegalArgumentException("Rename requires versioned documentChanges capability") }
            let path = filePath(string(field(params, "textDocument"), "uri"))
            let name = if (method == "textDocument/rename") { string(params, "newName") } else { "" }
            if (method == "textDocument/rename" && name.isEmpty()) { throw IllegalArgumentException("Empty rename identifier") }
            let transaction = RenameTransaction(sdk, semantics, compilationDatabase, analyzedDatabase, currentGraph, path, position(field(params, "position")), name)
            if (method == "textDocument/prepareRename") {
                return object([("range", rangeJson(transaction.requestLocation.start, transaction.requestLocation.end)),
                    ("placeholder", JsonString(transaction.target.name))])
            } else {
                transaction.validate(cancelled: cancelled)
                return transaction.result(opened, { p => documentUri(p) })
            }
        }
        let path = filePath(string(field(params, "textDocument"), "uri"))
        let semantic = match (semantics.get(path)) {
            case Some(value) => value
            case None =>
                if (compilationDatabase.isEmpty()) { throw IllegalArgumentException("Document has no semantic snapshot") }
                return JsonNull()
        }
        let pos = position(field(params, "position"))
        if (let Some(liveDoc) <- live) {
            let liveToken = qualifiedTokenAt(liveDoc.text, pos)
            let oldToken = qualifiedTokenAt(semantic.snapshot.text, pos)
            if (liveToken.isEmpty() || liveToken != oldToken) {
                return if (method == "textDocument/hover" || method == "textDocument/definition") {
                    JsonNull()
                } else {
                    JsonArray()
                }
            }
        }
        if (method == "textDocument/hover") {
            if (let Some(found) <- hover(semantic, pos)) {
                return object([("contents", object([
                    ("kind", JsonString("plaintext")), ("value", JsonString(found.text))])),
                    ("range", rangeJson(found.location.start, found.location.end))])
            } else { return JsonNull() }
        } else if (!semantic.succeeded && semantic.Definition(pos).isNone() && semantic.ExportedTarget(pos).isEmpty()) {
            // Macro expansion can stop before references are bound. Require
            // both ends of a recovered link to be intact in this package.
            if (method == "textDocument/definition" && unchanged(path, pos) && !semantic.FailedBody(pos)) {
                if (let Some(target) <- recovery[path].Definition(pos)) {
                    if (unchanged(target.path, target.start)) { return locationJson(target) }
                }
            }
            return JsonNull()
        } else if (method == "textDocument/documentHighlight") {
            let highlights = ArrayList<JsonValue>()
            // References resolves declaration identity, including shadowing.
            // LSP highlights belong only to the requested document.
            for (found in semantic.References(pos, includeDeclaration: true)) {
                if (found.path == path) {
                    highlights.add(object([("range", rangeJson(found.start, found.end)), ("kind", JsonInt(1))]))
                }
            }
            return JsonArray(highlights)
        } else if (method == "textDocument/definition") {
            let key = semantic.ExportedTarget(pos)
            if (!compilationDatabase.isEmpty() && !key.isEmpty()) {
                let found = projectLocations(key, declarationsOnly: true)
                return if (found.size == 1) { locationJson(found[0]) } else { JsonNull() }
            } else if (let Some(found) <- semantic.Definition(pos)) { return locationJson(found) }
            else { return JsonNull() }
        } else {
            let include = field(field(params, "context"), "includeDeclaration").asBool().getValue()
            let results = ArrayList<JsonValue>()
            let key = semantic.ExportedTarget(pos)
            let found = if (!compilationDatabase.isEmpty() && !key.isEmpty()) { projectLocations(key, includeDeclaration: include) }
                else { semantic.References(pos, includeDeclaration: include) }
            for (location in found) { results.add(locationJson(location)) }
            return JsonArray(results)
        }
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
            framer.FeedChunk(buffer[0..count])
            while (true) {
                let nextText = try {
                    framer.TryReadMessage()
                } catch (exception: IllegalArgumentException) {
                    getStdErr().writeln(exception.message)
                    error(JsonNull(), -32700, exception.message)
                    continue
                }
                let text = match (nextText) {
                    case Some(value) => value
                    case None => break
                }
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
                catch (err: Error) {
                    if (let Some(obj) <- (value as JsonObject)) {
                        if (let Some(id) <- obj.get("id")) { error(id, -32603, err.message) }
                        else { getStdErr().writeln(err.message) }
                    } else { error(JsonNull(), -32603, err.message) }
                }
                if (server.exiting) { break }
            }
        }
    } catch (exception: Exception) { getStdErr().writeln(exception.message); return 2 }
    finally { server.worker.join() }
    return server.exitCode
}

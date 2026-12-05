package cangjie_lsp
import std.collection.*
import std.fs.*
import std.sort.*
import stdx.encoding.json.*
import cangjie_lsp_core.*
import cangjie_lsp_protocol.*
import cjcj::basic.DiagKindRefactor

class CompletionRequest {
    let sdk: String
    let noSubpackages: Bool
    let original: DocumentSnapshot
    let span: CompletionSpan
    let peers: Array<DocumentSnapshot>
    let arguments: Array<String>
    let marker: String
    let database: String
    let databaseBytes: String
    let projectPackages = HashSet<String>()
    var dependenciesValid = true
    init(sdk: String, semantics: HashMap<String, SemanticDocument>, database: String, analyzedDatabase: String, selectedGraph: Option<ProjectGraph>,
        path: String, point: ProtocolPosition) {
        this.sdk = sdk; this.database = database
        let document = semantics.get(path).getOrThrow()
        original = document.snapshot; noSubpackages = document.noSubpackages
        span = CompletionSpan(original.text, point)
        var name = "__CangjieCompletionHole"
        while (original.text.contains(name)) { name += "X" }
        marker = name
        databaseBytes = analyzedDatabase
        let selected = ArrayList<DocumentSnapshot>()
        if (database.isEmpty()) {
            arguments = []
            for (semantic in semantics.values()) { if (parent(semantic.snapshot.uri) == parent(path)) { selected.add(semantic.snapshot) } }
        } else {
            let graph = selectedGraph.getOrThrow()
            let command = graph.files.get(path).getOrThrow()
            arguments = command.semanticArguments()
            for (file in command.files) { selected.add(semantics.get(file).getOrThrow().snapshot) }
            for (entry in graph.commands.values()) {
                if (!entry.moduleName.isEmpty()) { projectPackages.add(entry.moduleName) }
            }
            for ((file, semantic) in semantics) {
                if (!semantic.succeeded) {
                    if (!command.files.contains(file)) { dependenciesValid = false }
                    continue
                }
                let moduleName = graph.files[file].moduleName
                let packageName = semantic.SourcePackageName()
                if (moduleName.isEmpty() || packageName == moduleName || packageName.startsWith(moduleName + ".")) {
                    projectPackages.add(packageName)
                }
            }
        }
        peers = selected.toArray()
    }
    func changed(name: String): DocumentSnapshot {
        return DocumentSnapshot(original.uri, original.version,
            original.text[0..span.first] + name + original.text[span.last..])
    }
    func compile(text: DocumentSnapshot): SemanticDocument {
        let sources = peers.map { peer => if (peer.uri == original.uri) { text } else { peer } }
        return SemanticDocument(text, sdk, companions: sources, compilerArguments: arguments, noSubpackages: noSubpackages)
    }
    func sameDeclaration(name: CompletionName, binding: SemanticBinding, probe: DocumentSnapshot,
        candidate: DocumentSnapshot): Bool {
        if (!name.exportKey.isEmpty() && name.exportKey == binding.exportKey) { return true }
        if (let Some(expected) <- name.declaration) {
            if (let Some(actual) <- binding.declaration) {
                if (expected.path != actual.path || name.kind != binding.kind) { return false }
                if (expected.path != original.uri) {
                    return expected.start.line == actual.start.line && expected.start.character == actual.start.character
                }
                var offset = ProtocolOffset(probe.text, expected.start)
                if (offset >= span.first + marker.size) { offset += name.name.size - marker.size }
                let target = ProtocolPositionAt(candidate.text, offset)
                return target.line == actual.start.line && target.character == actual.start.character
            }
        }
        return false
    }
    func validateSnapshots(opened: Array<DocumentSnapshot>): Unit {
        for (expected in peers) {
            var current: Option<DocumentSnapshot> = None
            for (snapshot in opened where snapshot.uri == expected.uri) { current = Some(snapshot) }
            let actual = current.getOrDefault({ => DocumentSnapshot(expected.uri, 0,
                String.fromUtf8(File.readFrom(expected.uri))) })
            if (actual.version != expected.version || actual.text != expected.text) {
                throw IllegalArgumentException("Completion snapshot changed")
            }
        }
    }
    func result(): JsonValue {
        let probeText = changed(marker)
        let probe = compile(probeText)
        let (outsideError, discovered) = try {
            if (let Some(items) <- projectImportItems(probe)) { return finish(items) }
            if (!dependenciesValid) { throw IllegalArgumentException("Completion requires valid project dependencies") }
            (probe.CompletionExternalError(marker, span.first), probe.CompletionNames(marker, span.first, ""))
        } finally { probe.compiler.DestroyASTResources() }
        // Try actual prefix candidates first. A successful normal SEMA repairs
        // propagated hole errors as well. Only seek a nonmatching empty-result
        // witness when the probe has no diagnostic outside the request token.
        let names = ArrayList<CompletionName>()
        for (name in discovered where name.name.startsWith(span.prefix)) { names.add(name) }
        for (name in discovered where !name.name.startsWith(span.prefix)) { names.add(name) }
        var witnessed = false
        let emitted = HashSet<String>(); let items = ArrayList<JsonValue>()
        for (name in names) {
            if (!witnessed && !name.name.startsWith(span.prefix) && !outsideError.isEmpty()) {
                throw IllegalArgumentException(outsideError)
            }
            if (emitted.contains(name.name) || (witnessed && !name.name.startsWith(span.prefix))) { continue }
            let text = changed(name.name)
            let semantic = compile(text)
            try {
                if (!semantic.succeeded) { continue }
                let point = ProtocolPositionAt(text.text, span.first)
                var matched = false
                for (binding in semantic.Bindings()) {
                    if (!binding.isDeclaration && binding.location.path == original.uri &&
                        binding.location.start.line == point.line && binding.location.start.character == point.character &&
                        sameDeclaration(name, binding, probeText, text)) { matched = true }
                }
                if (!matched) { continue }
                let hover = semantic.Hover(point)
                if (hover.isNone()) { continue }
                witnessed = true
                if (!name.name.startsWith(span.prefix)) { continue }
                emitted.add(name.name)
                items.add(item(name.name, hover.getOrThrow().text))
            } finally { semantic.compiler.DestroyASTResources() }
        }
        // No successful repair is distinguishable from a valid empty name set
        // only after a semantic witness. Never hide unrelated compilation errors.
        if (!witnessed) { throw IllegalArgumentException("No semantically validated completion for this snapshot") }
        return finish(items.toArray())
    }

    private func projectImportItems(probe: SemanticDocument): Option<Array<JsonValue>> {
        if (projectPackages.isEmpty()) { return None }
        if (let Some((prefix, organization)) <- probe.CompletionImportPath(marker, span.first)) {
            let parentName = if (prefix.isEmpty()) { "" } else { prefix + if (organization) { "::" } else { "." } }
            let candidates = HashSet<String>()
            for (packageName in projectPackages where packageName.startsWith(parentName)) {
                candidates.add(packageName[parentName.size..].split(".")[0])
            }
            if (!prefix.isEmpty() && candidates.isEmpty()) { return None }
            let names = candidates.toArray()
            sort(names)
            let items = ArrayList<JsonValue>()
            for (name in names where name.startsWith(span.prefix)) { items.add(item(name, "project package")) }
            if (!items.isEmpty()) { return Some(items.toArray()) }
            for (diag in probe.records where diag.rKind == DiagKindRefactor.package_multiple_package_declarations) {
                // A mismatched source declaration cannot override the selected module.
                return Some([])
            }
        }
        return None
    }

    private func item(name: String, detail: String): JsonValue {
        return object([("label", JsonString(name)), ("detail", JsonString(detail)),
            ("textEdit", object([("range", rangeJson(ProtocolPositionAt(original.text, span.first), ProtocolPositionAt(original.text, span.last))),
                ("newText", JsonString(name))]))])
    }

    private func finish(items: Array<JsonValue>): JsonValue {
        if (!database.isEmpty() && String.fromUtf8(File.readFrom(database)) != databaseBytes) {
            throw IllegalArgumentException("Project configuration changed during completion")
        }
        return object([("isIncomplete", JsonBool(false)), ("items", JsonArray(items))])
    }
}

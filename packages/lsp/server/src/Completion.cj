package cangjie_lsp
import std.collection.*
import std.fs.*
import std.sort.*
import stdx.encoding.json.*
import cangjie_lsp_core.*
import cangjie_lsp_protocol.*
import cjcj::basic.DiagKindRefactor
import cjcj::basic.tr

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
        path: String, point: ProtocolPosition, prior!: Option<SemanticDocument> = None) {
        this.sdk = sdk; this.database = database
        let document = semantics.get(path).getOrThrow()
        original = document.snapshot; noSubpackages = document.noSubpackages
        // A later unterminated token can make the whole file fail lexing.
        // The server checks the complete prefix through the request line.
        span = try { CompletionSpan(original.text, point) } catch (e: Exception) {
            let saved = prior ?? throw e
            CompletionSpan(saved.snapshot.text, point)
        }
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
            // Configured modules remain authoritative even when source declarations disagree.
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
        if (let Some(items) <- syntaxItems()) { return finish(items) }
        let probeText = changed(marker)
        let probe = compile(probeText)
        let (outsideError, discovered) = try {
            let importPath = probe.CompletionImportPath(marker, span.first)
            if (let Some(items) <- projectImportItems(probe, importPath)) { return finish(items) }
            if (!dependenciesValid) { throw IllegalArgumentException("Completion requires valid project dependencies") }
            (probe.CompletionExternalError(marker, span.first), discoverNames(probe, importPath))
        } finally { probe.compiler.DestroyASTResources(); probe.compiler.JoinDestroyASTResources() }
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
                let point = ProtocolPositionAt(text.text, span.first)
                // Only a matching, resolved binding outside a failed body can
                // survive unrelated errors. Empty lists still need full SEMA.
                if (!semantic.succeeded && (!name.name.startsWith(span.prefix) ||
                    semantic.FailedBody(point))) { continue }
                var matched = false
                for (binding in semantic.Bindings(partial: true)) {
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
            } finally { semantic.compiler.DestroyASTResources(); semantic.compiler.JoinDestroyASTResources() }
        }
        // No successful repair is distinguishable from a valid empty name set
        // only after a semantic witness. Never hide unrelated compilation errors.
        if (!witnessed) { throw IllegalArgumentException("No semantically validated completion for this snapshot") }
        return finish(items.toArray())
    }

    private func syntaxItems(): Option<Array<JsonValue>> {
        let before = original.text[0..span.first]
        let prefix = span.prefix
        let candidates = ArrayList<(String, String)>()
        let bytes = before.toArray()
        var at: Int64 = -1
        var i: Int64 = 0
        while (i < bytes.size) {
            if (bytes[i] == 64) { at = i }
            if (bytes[i] == 10) { at = -1 }
            i++
        }
        if (at >= 0) {
            for (entry in [
                ("RuntimeFn", tr("runtime function annotation", "运行时函数注解")),
                ("NoHeapAlloc", tr("no-heap-allocation annotation", "不在堆上分配内存的注解")),
                ("NoStackGrow", tr("no-stack-growth annotation", "不扩展栈的注解")),
                ("FastNative", tr("native fast-call annotation", "本地快速调用注解")),
                ("JS", tr("JavaScript import annotation", "JavaScript 导入注解")),
                ("JSExport", tr("JavaScript export annotation", "JavaScript 导出注解")),
                ("C", tr("C ABI annotation", "C ABI 注解")),
                ("When", tr("conditional compilation annotation", "条件编译注解")),
                ("local", tr("local-mode annotation", "本地模式注解")),
                ("local!", tr("local-mode force annotation", "强制本地模式注解")),
                ("local?", tr("local-mode optional annotation", "可选本地模式注解"))]) { candidates.add(entry) }
            if (before[at..].contains("@C[")) {
                candidates.add(("align", tr("C layout alignment option", "C 布局对齐选项")))
                candidates.add(("packed", tr("C packed layout option", "C 紧凑布局选项")))
            }
            if (before[at..].contains("@When[")) {
                candidates.add(("os == \"JS\"", tr("JavaScript conditional", "JavaScript 条件")))
                candidates.add(("wasm32_wasip2", tr("WASI 0.2 conditional", "WASI 0.2 条件")))
                candidates.add(("wasm32_wasip3", tr("WASI 0.3 conditional", "WASI 0.3 条件")))
                candidates.add(("wasm_stack_switching", tr("Wasm stack-switching conditional", "Wasm 栈切换条件")))
            }
        }
        let word = original.text[span.first..span.last]
        if (prefix.size >= 2 && "asm".startsWith(word)) {
            candidates.add(("asm", tr("inline assembly expression", "内联汇编表达式")))
        }
        if (prefix.startsWith("globalA") && "globalAsm".startsWith(word)) {
            candidates.add(("globalAsm", tr("global assembly declaration", "全局汇编声明")))
        }
        if (span.inAssembly) {
            for (entry in [
                ("in", tr("inline assembly input operand", "内联汇编输入操作数")),
                ("out", tr("inline assembly output operand", "内联汇编输出操作数")),
                ("lateout", tr("inline assembly late output operand", "内联汇编延迟输出操作数")),
                ("inout", tr("inline assembly input/output operand", "内联汇编输入输出操作数")),
                ("inlateout", tr("inline assembly late input/output operand", "内联汇编延迟输入输出操作数")),
                ("const", tr("inline assembly constant operand", "内联汇编常量操作数")),
                ("sym", tr("inline assembly symbol operand", "内联汇编符号操作数")),
                ("options", tr("inline assembly options clause", "内联汇编选项子句")),
                ("clobber_abi", tr("inline assembly ABI clobber clause", "内联汇编 ABI clobber 子句"))]) { candidates.add(entry) }
            if (span.inAssemblyOptions) {
                for (entry in [
                    ("pure", tr("assembly option", "汇编选项")), ("nomem", tr("assembly option", "汇编选项")),
                    ("readonly", tr("assembly option", "汇编选项")), ("preserves_flags", tr("assembly option", "汇编选项")),
                    ("nostack", tr("assembly option", "汇编选项")), ("noreturn", tr("assembly option", "汇编选项")),
                    ("att_syntax", tr("assembly option", "汇编选项"))]) { candidates.add(entry) }
            }
        }
        let items = ArrayList<JsonValue>()
        let seen = HashSet<String>()
        for ((name, detail) in candidates where name.startsWith(prefix) && seen.add(name)) {
            items.add(item(name, detail))
        }
        return if (items.isEmpty()) { None } else { Some(items.toArray()) }
    }

    private func discoverNames(probe: SemanticDocument, importPath: Option<(String, Bool)>): Array<CompletionName> {
        if (let Some((prefix, organization)) <- importPath) {
            if (!prefix.isEmpty() && !organization) {
                // A single-name import loads only that name from an indexed CJO.
                // Discover exports with a wildcard, then validate each edit against
                // the original snapshot and its exact declaration identity.
                let wildcard = compile(changed("*"))
                try {
                    return wildcard.CompletionNames("*", span.first, "")
                } finally { wildcard.compiler.DestroyASTResources(); wildcard.compiler.JoinDestroyASTResources() }
            }
        }
        return probe.CompletionNames(marker, span.first, "")
    }

    private func projectImportItems(probe: SemanticDocument, importPath: Option<(String, Bool)>): Option<Array<JsonValue>> {
        if (projectPackages.isEmpty()) { return None }
        if (let Some((prefix, organization)) <- importPath) {
            let parentName = if (prefix.isEmpty()) { "" } else { prefix + if (organization) { "::" } else { "." } }
            let candidates = HashSet<String>()
            for (packageName in projectPackages where packageName.startsWith(parentName)) {
                candidates.add(packageName[parentName.size..].split(".")[0])
            }
            if (!prefix.isEmpty() && candidates.isEmpty()) { return None }
            let names = candidates.toArray()
            sort(names)
            let items = ArrayList<JsonValue>()
            for (name in names where name.startsWith(span.prefix)) { items.add(item(name, tr("project package", "项目包"))) }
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

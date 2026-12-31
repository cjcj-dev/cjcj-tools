package cangjie_lsp_core

import std.collection.*
import std.fs.exists
import cangjie_lsp_protocol.*
import cjcj::ast.*
import cjcj::ast.AnnotationKind as AstAnnotationKind
import cjcj::ast.File as ASTFile
import cjcj::lex.{Lexer, TokenKind}
import cjcj::basic.{Position, Source, SourceManager, DiagKindRefactor}
import cjcj::basic.{applyLocaleOption, Diagnostic, isZh, tr}
import cjcj::mangle.BaseMangler
import cjcj::option.{CreateOptionTable, ArgList}
import cjcj::basic.DiagnosticEngine as BasicDiagnosticEngine
import cjcj::basic.{DiagnosticHandler, DiagHandlerKind, DiagSeverity, DiagCategory}
import cjcj::frontend.{CompilerInvocation, CompilerInstance, CompileStage, DiagnosticEngine, SrcCodeCacheInfo}
import cjcj::frontend.{PluginDiagnosticRecord, PluginSpan}

@When[os == "Windows"]
func sdkCompilerEntry(sdk: String): String { sdk + "/bin/cjc.exe" }
@When[os != "Windows"]
func sdkCompilerEntry(sdk: String): String { sdk + "/bin/cjc" }


public class SemanticLocation {
    public let path: String
    public let start: ProtocolPosition
    public let end: ProtocolPosition
    public init(path: String, start: ProtocolPosition, end: ProtocolPosition) {
        this.path = path; this.start = start; this.end = end
    }
}

private class ServerDiagnosticHandler <: DiagnosticHandler {
    public let records = ArrayList<Diagnostic>()
    public init(engine: BasicDiagnosticEngine) { super(engine, DiagHandlerKind.LSP_HANDLER) }
    public override func HandleDiagnose(item: Diagnostic): Unit {
        // DiagnosticHandler owns counting in the frontend contract. Retaining
        // wire diagnostics alone must not make a failed SEMA snapshot succeed.
        if (item.diagSeverity == DiagSeverity.DS_ERROR) {
            diag.IncreaseErrorCount(item.diagCategory)
        } else if (item.diagSeverity == DiagSeverity.DS_WARNING) {
            diag.IncreaseWarningCount(item.diagCategory)
        }
        synchronized(mtx) { records.add(item) }
    }
}

public func localizedDiagnosticMessage(diagnostic: Diagnostic): String {
    return diagnostic.errorMessage
}

public class SemanticHover {
    public let text: String
    public let location: SemanticLocation
    public init(text: String, location: SemanticLocation) { this.text = text; this.location = location }
}

private class BoundOccurrence {
    let declaration: Decl
    let location: SemanticLocation
    let isDeclaration: Bool
    let resolvedType: Option<Ty>
    init(declaration: Decl, location: SemanticLocation, isDeclaration: Bool, resolvedType: Option<Ty>) {
        this.declaration = declaration; this.location = location; this.isDeclaration = isDeclaration
        this.resolvedType = resolvedType
    }
}

// Immutable source coordinates cross compiler instances; AST pointers never do.
public class SemanticBinding {
    public let location: SemanticLocation
    public let declaration: Option<SemanticLocation>
    public let exportKey: String
    public let kind: String
    public let name: String
    public let isDeclaration: Bool
    public let canRename: Bool
    public init(location: SemanticLocation, declaration: Option<SemanticLocation>, exportKey: String,
        kind: String, name: String, isDeclaration: Bool, canRename: Bool) {
        this.location = location; this.declaration = declaration; this.exportKey = exportKey
        this.kind = kind; this.name = name; this.isDeclaration = isDeclaration; this.canRename = canRename
    }
}

private class PackageIndex {
    let completion = CompletionIndex()
    let occurrences = ArrayList<BoundOccurrence>()
    let byFile = HashMap<String, ArrayList<BoundOccurrence>>()
    let indexedLines = HashSet<UInt64>()
    let unsupportedImports = HashSet<Decl>()
    let sourceDeclarations = HashMap<Decl, Decl>()
    let macroHovers = HashMap<String, ArrayList<SemanticHover>>()
    let recovered = HashMap<String, (Int64, Int64, Array<(String, String)>)>()
    let annotationHovers = ArrayList<SemanticHover>()
    let errors = ArrayList<Position>()
    let invalidFunctions = ArrayList<FuncDecl>()
    let seen = HashSet<String>()
}

// One compiler and one index per immutable package. File views carry the
// current editor version, even on a content-identical cache hit.
public class SemanticDocument {
    public let snapshot: DocumentSnapshot
    public let diagnostics: DiagnosticEngine
    public let compiler: CompilerInstance
    public let noSubpackages: Bool
    public let succeeded: Bool
    public let records: ArrayList<Diagnostic>
    // Keep fixes with the exact snapshot that produced them, including failed SEMA.
    public let pluginDiagnostics: Array<PluginDiagnosticRecord>
    private let index: PackageIndex
    public let failure: String

    public init(snapshot: DocumentSnapshot, shared: SemanticDocument) {
        this.snapshot = snapshot
        compiler = shared.compiler
        diagnostics = shared.diagnostics
        noSubpackages = shared.noSubpackages
        succeeded = shared.succeeded
        records = shared.records
        pluginDiagnostics = shared.pluginDiagnostics
        index = shared.index
        failure = shared.failure
    }

    public init(snapshot: DocumentSnapshot, targetSdk: String, importPaths!: Array<String> = [], companions!: Array<DocumentSnapshot> = [], compilerArguments!: Array<String> = [], noSubpackages!: Bool = false,
        cancelled!: () -> Bool = { => false }, repairMembers!: Bool = true) {
        this.snapshot = snapshot
        diagnostics = DiagnosticEngine()
        index = PackageIndex()
        this.noSubpackages = noSubpackages
        let invocation = CompilerInvocation()
        let args = ArrayList<String>(compilerArguments)
        if (args.isEmpty()) {
            args.add(sdkCompilerEntry(targetSdk)); args.add("--output-type=staticlib")
            if (noSubpackages) { args.add("--no-sub-pkg") }
            for (directory in importPaths) { args.add("--import-path=" + directory) }
            if (exists(snapshot.uri)) { args.add(snapshot.uri) }
            for (peer in companions) { if (peer.uri != snapshot.uri && exists(peer.uri)) { args.add(peer.uri) } }
        }
        // The LSP process and the statically linked frontend can carry
        // separate basic-package locale state. Passing the selected locale
        // through the frontend option parser keeps diagnostic construction and
        // LSP presentation on the same catalog.
        args.add("--lang=" + if (isZh()) { "zh" } else { "en" })
        // The compilation database is a driver command. Parse it with the
        // driver table, then apply the same ordered options to FrontendOptions;
        // this keeps driver-group semantic settings such as --target-features,
        // --wasm-wit and --target while avoiding the frontend table's group
        // rejection.
        let parsedArgs = ArgList()
        if (!CreateOptionTable().ParseArgs(args.toArray(), parsedArgs)) { throw IllegalArgumentException("Invalid frontend arguments") }
        invocation.frontendOptions.SetFrontendMode()
        if (!invocation.frontendOptions.ParseFromArgs(parsedArgs)) { throw IllegalArgumentException("Invalid frontend arguments") }
        invocation.frontendOptions.SetCompilationCachedPath()
        invocation.globalOptions = invocation.frontendOptions
        // Option parsing validates physical source paths. Register any selected
        // editor-only source with the same URI used by the compiler buffer cache.
        let inputs = invocation.globalOptions.srcFiles
        let selected = HashSet<String>(inputs)
        if (selected.add(snapshot.uri)) { inputs.add(snapshot.uri) }
        for (peer in companions where selected.add(peer.uri)) { inputs.add(peer.uri) }
        invocation.globalOptions.executablePath = sdkCompilerEntry(targetSdk)
        // --sdk selects the analysis modules independently of the host process
        // and of a symlinked compiler entry. DetectCangjieHome realpaths argv0.
        invocation.globalOptions.cangjieHome = targetSdk
        invocation.globalOptions.environment.cangjieHome.hasValue = false
        compiler = CompilerInstance(invocation, diagnostics)
        let handler = ServerDiagnosticHandler(compiler.importManager.getOrThrow().GetDiagnosticEngine())
        compiler.importManager.getOrThrow().GetDiagnosticEngine().RegisterHandler(handler)
        records = handler.records
        compiler.loadSrcFilesFromCache = true
        compiler.bufferCache[snapshot.uri] = SrcCodeCacheInfo(snapshot.text)
        for (peer in companions where peer.uri != snapshot.uri) { compiler.bufferCache[peer.uri] = SrcCodeCacheInfo(peer.text) }
        // Compiler construction may initialize another frontend diagnostic
        // catalog after argument parsing. Re-apply the selected locale at the
        // last point before diagnostics can be emitted.
        applyLocaleOption(if (isZh()) { "zh" } else { "en" })
        // enableParallelMacro controls scheduling. The separate enableMacroInLSP
        // path skips parent runtime initialization, though binding still opens
        // the library here. Use the compiler's serial runtime and keep emitted
        // diagnostics if expansion throws before SEMA completes.
        var exception = ""
        let compiled = try { compiler.Compile(stage: CompileStage.SEMA) }
            catch (e: Exception) { exception = "Frontend analysis failed: " + e.message; false }
        failure = exception
        succeeded = compiled && diagnostics.GetErrorCount() == 0
        pluginDiagnostics = diagnostics.getPluginDiagnostics()
        for (record in records where record.diagSeverity == DiagSeverity.DS_ERROR) {
            index.errors.add(if (record.isRefactor) { record.mainHint.range.begin } else { record.start })
        }
        if (!failure.isEmpty() || cancelled()) { return }
        for (sourcePackage in compiler.GetSourcePackages()) {
            // Mangling assumes a checked package. Never synthesize export
            // identities for a partial tree.
            if (succeeded && !compilerArguments.isEmpty()) { BaseMangler().MangleExportIds(sourcePackage) }
            for (file in sourcePackage.files) {
                if (cancelled()) { return }
                try {
                    let manager = compiler.GetSourceManager()
                    if (let Some(id) <- manager.TryGetFileID(file.filePath)) {
                        // Frontend line offsets cover LF and CRLF. LSP also
                        // counts a bare CR, which requires the full conversion.
                        let buffer = manager.GetSource(id).buffer
                        if (!buffer.contains("\r") || !buffer.replace("\r\n", "").contains("\r")) {
                            index.indexedLines.add(id)
                        }
                    }
                    Walker(file, visitPre: Some({ node: Node =>
                        try { collect(node) } catch (e: Exception) {
                            if (succeeded) { throw e }
                            VisitAction.WALK_CHILDREN
                        }
                    }), walkExprDesugar: false).Walk()
                    try { index.completion.collectImports(this, file) } catch (_: Exception) {}
                    if (succeeded) { for (spec in file.imports) { collectImport(file, spec.content) } }
                } catch (e: Exception) {
                    // Recovery nodes can lack children required by the walker.
                    // Preserve the other files and the original diagnostics.
                    if (succeeded) { throw e }
                }
            }
        }
        index.seen.clear()
        if (repairMembers && !succeeded && !cancelled()) {
            let plugins = compilerArguments.any { arg => arg == "--plugin" || arg.startsWith("--plugin=") }
            try { recoverCompletion(targetSdk, companions, compilerArguments, importPaths, plugins) } catch (_: Exception) {}
        }
    }

    // A parse error can stop declaration generators before any receiver is
    // typed. Repair at most one incomplete expression on the worker, retaining only
    // names and types. Never replace live diagnostics, fixes or bindings.
    private func recoverCompletion(sdk: String, peers: Array<DocumentSnapshot>, args: Array<String>,
        imports: Array<String>, plugins: Bool): Unit {
        for (record in records) {
            let interpolation = record.rKind == DiagKindRefactor.lex_unterminated_interpolation ||
                record.rKind == DiagKindRefactor.lex_unterminated_single_line_string
            let macroFailure = record.rKind == DiagKindRefactor.macro_evaluate_failed
            if (!interpolation && !macroFailure && record.diagCategory != DiagCategory.PARSE) { continue }
            let begin = if (record.isRefactor) { record.mainHint.range.begin } else { record.start }
            if (begin.fileID == 0) { continue }
            let file = compiler.GetSourceManager().GetSource(begin.fileID)
            let text = file.buffer
            let error = file.PosToOffset(begin)
            var at = text[..error].trimAsciiEnd().size
            var last = at
            var suffix = ""
            if (interpolation || macroFailure) {
                let start = file.lineOffsets[begin.line - 1]
                let line = text[start..(text.indexOf(b'\n', start) ?? text.size)].trimAsciiEnd()
                if (interpolation) {
                    // Restore only missing delimiters. Keep the entire identifier,
                    // including the last byte of a prefix at end of input.
                    let open = line.lastIndexOf("\${") ?? continue
                    if (line[open..].contains("}")) { continue }
                    var escapes = open
                    while (escapes > 0 && line[escapes-1] == 92) { escapes-- }
                    if ((open-escapes) % 2 != 0) { continue }
                    last = start + line.size
                    if (line.endsWith("\"")) { last--; suffix = "}" }
                    else { suffix = "}\"" }
                    let expr = line[open+2..last-start]
                    at = if (let Some(dot) <- expr.lastIndexOf(b'.')) { start + open + 3 + dot }
                        else { last - expr.trimAsciiStart().size }
                } else {
                    let dot = line.lastIndexOf(b'.') ?? continue
                    if (!line[dot..].startsWith(".)") && dot + 1 != line.size) { continue }
                    at = start + dot + 1
                    last = at
                }
            }
            let member = at > 0 && text[at - 1] == 46
            if (!member && (!interpolation || at == last)) { continue }
            if (member && !index.completion.names(file.path, at, true).isEmpty()) { continue }
            if (!plugins && !macroFailure && !interpolation && !compiler.GetSourcePackages().any { pkg =>
                pkg.files.any { f => f.hasMacro && f.filePath == file.path }
            }) { continue }
            let insert = if (at == last) { "__completion" } else { "" }
            let repaired = text[..last] + insert + suffix + text[last..]
            if (last > at) {
                // Never replace an expression or literal suffix as a single identifier.
                let prefix = text[at..last]
                let lexer = Lexer(prefix, BasicDiagnosticEngine(), SourceManager())
                let token = lexer.Next()
                if (token.kind != TokenKind.IDENTIFIER || token.Length() != prefix.size) { continue }
            }
            let hole = DocumentSnapshot(file.path, 0, repaired)
            let probe = SemanticDocument(hole, sdk, companions: peers, compilerArguments: args,
                importPaths: imports, repairMembers: false)
            try {
                let names = probe.CompletionNames(at, member)
                if (!names.isEmpty()) {
                    index.recovered[file.path] = (at, last, names)
                }
            } finally {
                probe.compiler.DestroyASTResources()
                probe.compiler.JoinDestroyASTResources()
            }
            return
        }
    }

    public func RecoveredCompletionSpan(point: ProtocolPosition): Option<CompletionSpan> {
        let (first, last, _) = index.recovered.get(snapshot.uri) ?? return None
        let cursor = ProtocolOffset(snapshot.text, point)
        if (cursor < first || cursor > last) { return None }
        Some(CompletionSpan(snapshot.text, first, last, cursor))
    }

    private func damaged(decl: Decl): Bool {
        if (succeeded) { return false }
        if (decl.IsInvalid() || decl.identifier.Empty()) { return true }
        for (point in index.errors) {
            if (point.fileID == 0 || (point.fileID == decl.begin.fileID &&
                point.line >= decl.begin.line && point.line <= decl.end.line)) { return true }
        }
        false
    }

    private func frontendLineAtOffset(source: Source, offset: Int64): Int64 {
        if (source.lineOffsets.isEmpty()) { return 1 }
        var low: Int64 = 0
        var high: Int64 = source.lineOffsets.size - 1
        while (low < high) {
            let mid = low + (high - low + 1) / 2
            if (source.lineOffsets[mid] <= offset) { low = mid }
            else { high = mid - 1 }
        }
        return low + 1
    }

    private func frontendLine(id: UInt64, point: ProtocolPosition): Int64 {
        if (index.indexedLines.contains(id)) { return point.line + 1 }
        let source = compiler.GetSourceManager().GetSource(id)
        if (source.buffer.isEmpty() || source.lineOffsets.isEmpty()) { return point.line + 1 }
        let offset = ProtocolOffset(source.buffer, point)
        if (offset == source.buffer.size) {
            let endLine = ProtocolPositionAt(source.buffer, offset).line
            if (point.line > endLine) { return source.lineOffsets.size + (point.line - endLine) }
        }
        return frontendLineAtOffset(source, offset)
    }

    public func HasErrorAt(point: ProtocolPosition): Bool {
        if (succeeded) { return false }
        let id = compiler.GetSourceManager().TryGetFileID(snapshot.uri) ?? return true
        let line = frontendLine(id, point)
        for (error in index.errors) {
            if (error.fileID == 0 || (error.fileID == id && error.line == line)) { return true }
        }
        return index.errors.isEmpty()
    }

    // A resolved call inside a failed body may be an intermediate overload
    // choice. Do not expose it as a navigation or completion witness.
    public func FailedBody(point: ProtocolPosition): Bool {
        if (succeeded) { return false }
        if (HasErrorAt(point)) { return true }
        let id = compiler.GetSourceManager().TryGetFileID(snapshot.uri) ?? return true
        let line = frontendLine(id, point)
        for (decl in index.invalidFunctions where decl.begin.fileID == id &&
            decl.begin.line <= line && decl.end.line >= line) { return true }
        false
    }

    public func CanRecover(): Bool {
        if (succeeded || index.errors.isEmpty()) { return false }
        var recoverable = false
        for (record in records where record.diagSeverity == DiagSeverity.DS_ERROR) {
            let category = record.diagCategory
            if (category == DiagCategory.IMPORT_PACKAGE || category == DiagCategory.MODULE ||
                category == DiagCategory.CONDITIONAL_COMPILATION) { return false }
            if (category == DiagCategory.LEX || category == DiagCategory.PARSE ||
                category == DiagCategory.MACRO_EXPAND) { recoverable = true }
        }
        recoverable
    }

    public func PluginLocation(span: PluginSpan): SemanticLocation {
        let path = if (span.file.isEmpty()) { snapshot.uri } else { span.file }
        let sm = compiler.GetSourceManager()
        let point = { line: Int32, column: Int32 =>
            // Plugin positions are one-based UTF-8 byte coordinates. Imported
            // CJO declarations may carry a span without a source buffer.
            if (let Some(id) <- sm.TryGetFileID(path)) {
                let source = sm.GetSource(id)
                let pos = Position(id, max(Int64(line), 1), max(Int64(column), 1))
                if (!source.buffer.isEmpty() && pos.line <= source.lineOffsets.size) {
                    return ProtocolPositionAt(source.buffer, source.PosToOffset(pos))
                }
            }
            ProtocolPosition(max(Int64(line) - 1, 0), max(Int64(column) - 1, 0))
        }
        SemanticLocation(path, point(span.startLine, span.startCol), point(span.endLine, span.endCol))
    }

    // ReportPluginReply also emits a one-column diagnostic for CLI consumers.
    // Preserve the handler's counts and unrelated plugin loader/runtime errors.
    public func IsPluginMirror(diag: Diagnostic): Bool {
        if (!diag.isRefactor || pluginDiagnostics.isEmpty()) { return false }
        let begin = diag.mainHint.range.begin
        for (record in pluginDiagnostics) {
            let span = record.span
            if (begin.fileID != 0 && (begin.line != Int64(span.startLine) || begin.column != Int64(span.startCol) ||
                compiler.GetSourceManager().GetSource(begin.fileID).path != span.file)) { continue }
            let unlocated = if (begin.fileID == 0 && !span.file.isEmpty()) {
                "${span.file}:${span.startLine}:${span.startCol}: "
            } else { "" }
            let code = if (record.code.isEmpty()) { "" } else { "[${record.code}] " }
            if (diag.errorMessage == "[${record.pluginId}] " + unlocated + code + record.message) { return true }
        }
        false
    }

    // Reuse the frontend's byte offset for the line. Only the UTF-16
    // column within it needs decoding, even for identifiers near EOF.
    private func protocolPoint(source: Source, pos: Position, offset: Int64): ProtocolPosition {
        if (!index.indexedLines.contains(pos.fileID)) { return ProtocolPositionAt(source.buffer, offset) }
        let start = source.lineOffsets[pos.line - 1]
        let local = ProtocolPositionAt(source.buffer[start..offset], offset - start)
        ProtocolPosition(pos.line - 1 + local.line, local.character)
    }

    private func location(identifier: Identifier): Option<SemanticLocation> {
        let begin = identifier.Begin()
        let end = identifier.End()
        if (begin.fileID == 0 || begin.fileID != end.fileID || begin.line < 1 || end.line < 1) { return None }
        let source = compiler.GetSourceManager().GetSource(begin.fileID)
        if (source.buffer.isEmpty() || end.line > source.lineOffsets.size ||
            begin.line > end.line || begin.column < 1 || end.column < 1) { return None }
        let first = source.PosToOffset(begin)
        let last = source.PosToOffset(end)
        if (last <= first) { return None }
        return Some(SemanticLocation(source.path, protocolPoint(source, begin, first), protocolPoint(source, end, last)))
    }

    private func add(declaration: Decl, identifier: Identifier, isDeclaration: Bool, resolvedType: Option<Ty>): Unit {
        let source = index.sourceDeclarations.get(declaration).getOrDefault({ => declaration })
        if (damaged(source) || identifier.Empty()) { return }
        if (let Some(found) <- location(identifier)) {
            let begin = identifier.Begin()
            let key = "${source.objectId}:${isDeclaration}:${begin.fileID}:${begin.line}:${begin.column}"
            if (!index.seen.add(key)) { return }
            let item = BoundOccurrence(source, found, isDeclaration, resolvedType)
            index.occurrences.add(item)
            if (!index.byFile.contains(found.path)) { index.byFile[found.path] = ArrayList<BoundOccurrence>() }
            index.byFile[found.path].add(item)
        }
    }

    private func collectImport(file: ASTFile, content: ImportContent): Unit {
        if (content.kind == ImportKind.IMPORT_MULTI) {
            for (item in content.items) { collectImport(file, item) }; return
        }
        if (content.kind == ImportKind.IMPORT_ALL) { return }
        let lookup = if (content.kind == ImportKind.IMPORT_ALIAS) { content.aliasName.Val() } else { content.identifier.Val() }
        let targets = compiler.importManager.getOrThrow().GetImportedDeclsByName(file, lookup)
        // Ambiguous import groups cannot supply an exact single-token rename.
        if (targets.size != 1) { for (decl in targets) { index.unsupportedImports.add(decl) }; return }
        add(targets[0], content.identifier, false, targets[0].GetTy())
    }

    // Expanded nodes use generated columns. Only project exact source tokens
    // for hover, keeping generated occurrences out of editable rename ranges.
    private func macroHover(node: Expr, identifier: Identifier): Unit {
        let call = node.curMacroCall ?? return ()
        let invocation = call.GetConstInvocation() ?? return ()
        let pos = invocation.macroCallDiagInfo.new2originPosMap.get(identifier.Begin().Hash32()) ?? return ()
        let name = identifier.Val()
        if (pos.fileID == 0 || pos.fileID != call.begin.fileID || name.isEmpty() ||
            pos.line < 1 || pos.column < 1) { return }
        let file = compiler.GetSourceManager().GetSource(pos.fileID)
        if (pos.line > file.lineOffsets.size) { return }
        let first = file.PosToOffset(pos)
        let last = first + name.size
        if (first < 0 || last > file.buffer.size || (file.buffer[first] & 0xc0) == 0x80 ||
            (last < file.buffer.size && (file.buffer[last] & 0xc0) == 0x80) || file.buffer[first..last] != name) { return }
        let ty = node.GetTy() ?? return ()
        if (ty.IsInvalid() || ty.HasInvalidTy()) { return }
        let range = SemanticLocation(file.path, protocolPoint(file, pos, first), protocolPoint(file, pos, last))
        if (!index.macroHovers.contains(file.path)) { index.macroHovers[file.path] = ArrayList<SemanticHover>() }
        index.macroHovers[file.path].add(SemanticHover(name + ": " + ty.String(), range))
    }

    private func collect(node: Node): VisitAction {
        try { index.completion.collect(this, node) } catch (_: Exception) {}
        if (node.IsInvalid()) { return VisitAction.WALK_CHILDREN }
        if (!succeeded) {
            if (let Some(fn) <- (node as FuncDecl)) {
                if (damaged(fn)) { index.invalidFunctions.add(fn) }
            }
        }
        // Walker visits MainDecl and its actual desugarDecl at the same token.
        // Preserve the source declaration identity; the generated function is
        // not a second editable declaration (and main remains non-renamable).
        if (let Some(entry) <- (node as MainDecl)) {
            if (let Some(lowered) <- entry.desugarDecl) { index.sourceDeclarations[lowered] = entry }
        }
        if (let Some(declaration) <- (node as Decl)) { add(declaration, declaration.identifier, true, declaration.GetTy()) }
        if (let Some(annotation) <- (node as Annotation)) {
            if (let Some(found) <- location(annotation.identifier)) {
                let description = match (annotation.kind) {
                    case AstAnnotationKind.RUNTIME_FN => tr("@RuntimeFn: runtime function with a GC-leaf body", "@RuntimeFn：运行时函数，函数体不包含 GC 引用")
                    case AstAnnotationKind.NO_HEAP_ALLOC => tr("@NoHeapAlloc: function does not allocate on the heap", "@NoHeapAlloc：函数不会在堆上分配内存")
                    case AstAnnotationKind.NO_STACK_GROW => tr("@NoStackGrow: function does not grow the stack", "@NoStackGrow：函数不会扩展栈")
                    case AstAnnotationKind.FASTNATIVE => tr("@FastNative: native fast-call annotation", "@FastNative：本地快速调用注解")
                    case AstAnnotationKind.JS => tr("@JS: JavaScript import annotation", "@JS：JavaScript 导入注解")
                    case AstAnnotationKind.JS_EXPORT => tr("@JSExport: JavaScript export annotation", "@JSExport：JavaScript 导出注解")
                    case AstAnnotationKind.C => tr("@C: C ABI layout or calling convention annotation", "@C：C ABI 布局或调用约定注解")
                    case AstAnnotationKind.WHEN => tr("@When: conditional compilation annotation", "@When：条件编译注解")
                    case _ => tr("@" + annotation.identifier.Val() + ": Cangjie annotation", "@" + annotation.identifier.Val() + "：仓颉注解")
                }
                index.annotationHovers.add(SemanticHover(description, found))
            }
        }
        if (let Some(reference) <- (node as RefExpr)) {
            if (reference.curMacroCall.isSome()) { macroHover(reference, reference.ref.identifier) }
            if (let Some(target) <- reference.ref.target) {
                if (target.TestAttr(Attribute.CONSTRUCTOR) && target.outerDecl.isSome()) {
                    add(target.outerDecl.getOrThrow(), reference.ref.identifier, false, reference.GetTy())
                } else { add(target, reference.ref.identifier, false, reference.GetTy()) }
            }
        }
        if (let Some(member) <- (node as MemberAccess)) {
            if (member.curMacroCall.isSome()) { macroHover(member, member.field) }
            if (let Some(target) <- member.target) { add(target, member.field, false, member.GetTy()) }
        }
        if (let Some(reference) <- (node as RefType)) {
            if (let Some(target) <- reference.ref.target) { add(target, reference.ref.identifier, false, reference.GetTy()) }
        }
        if (let Some(reference) <- (node as QualifiedType)) {
            if (let Some(target) <- reference.target) { add(target, reference.field, false, reference.GetTy()) }
        }
        if (let Some(call) <- (node as CallExpr)) {
            if (let Some(function) <- call.resolvedFunction) {
                if (let Some(body) <- function.funcBody) {
                    for (argument in call.args where !argument.name.Empty()) {
                        for (list in body.paramLists) { for (param in list.params) {
                            if (param.isNamedParam && param.identifier.Val() == argument.name.Val()) {
                                add(param, argument.name, false, param.GetTy())
                            }
                        } }
                    }
                }
            }
        }
        return VisitAction.WALK_CHILDREN
    }

    private func target(position: ProtocolPosition): Option<Decl> {
        if (FailedBody(position)) { return None }
        let local = index.byFile.get(snapshot.uri) ?? return None
        for (occurrence in local) {
            let found = occurrence.location
            if (position.line == found.start.line &&
                position.line == found.end.line && position.character >= found.start.character &&
                position.character < found.end.character) { return Some(occurrence.declaration) }
        }
        return None
    }

    // The CJO writer and reader use this same frontend export identity. Local
    // declarations retain instance identity; they never match by spelling.
    private func exportedKey(declaration: Decl): String {
        if (!declaration.TestAttr(Attribute.GLOBAL) || declaration.exportId.isEmpty() || declaration.fullPackageName.isEmpty()) { return "" }
        return declaration.fullPackageName + "|" + declaration.exportId
    }
    public func ExportedTarget(position: ProtocolPosition): String {
        if (let Some(declaration) <- target(position)) { return exportedKey(declaration) }
        return ""
    }
    public func ExportedOccurrences(key: String, declarationsOnly!: Bool = false, includeDeclaration!: Bool = false): Array<SemanticLocation> {
        let result = ArrayList<SemanticLocation>()
        if (key.isEmpty()) { return result.toArray() }
        for (item in index.occurrences) {
            if (exportedKey(item.declaration) == key &&
                (if (declarationsOnly) { item.isDeclaration } else { includeDeclaration || !item.isDeclaration })) { result.add(item.location) }
        }
        return result.toArray()
    }


    public func SourcePackageName(): String {
        let packages = compiler.GetSourcePackages()
        if (!succeeded || packages.size != 1) { throw IllegalArgumentException("Rename requires one successful source package per command") }
        return packages[0].fullPackageName
    }
    public func ImportedPackages(): Array<String> {
        let names = HashSet<String>()
        for (pkg in compiler.importManager.getOrThrow().GetAllImportedPackages()) { names.add(pkg.fullPackageName) }
        return names.toArray()
    }
    public func ExportCandidate(): Array<UInt8> {
        let _ = SourcePackageName()
        let bytes = compiler.ExportAST(true, compiler.GetSourcePackages()[0])
        if (bytes.isEmpty() || diagnostics.GetErrorCount() != 0) { throw IllegalArgumentException("Candidate CJO export failed") }
        return bytes
    }
    public func ValidateRenameName(name: String): Unit {
        let diag = BasicDiagnosticEngine()
        let lexer = Lexer(name, diag, SourceManager())
        let token = lexer.Next()
        if (token.kind != TokenKind.IDENTIFIER || token.Length() != name.size || token.Begin().column != 1 ||
            lexer.Next().kind != TokenKind.END || diag.GetErrorCount() != 0) {
            throw IllegalArgumentException("Rename requires one complete legal identifier")
        }
    }
    private func renameAllowed(decl: Decl): Bool {
        if (decl.isInMacroCall || decl.curMacroCall.isSome() || index.unsupportedImports.contains(decl) ||
            decl.TestAnyAttr(Attribute.CONSTRUCTOR, Attribute.PRIMARY_CONSTRUCTOR, Attribute.ENUM_CONSTRUCTOR) ||
            decl.TestAnyAttr(Attribute.OVERRIDE, Attribute.OPEN, Attribute.ABSTRACT)) { return false }
        if (let Some(owner) <- decl.outerDecl) {
            if (let Some(inherited) <- (owner as InheritableDecl)) {
                if ((owner as InterfaceDecl).isSome()) { return false }
                if ((decl as FuncDecl).isSome()) {
                    // SEMA inserts Object even without an explicit base. Reject
                    // related inherited member sets, not every class method.
                    for (base in inherited.GetAllSuperDecls()) {
                        if (base.objectId == owner.objectId) { continue }
                        for (member in base.GetMemberDecls()) {
                            if (member.identifier == decl.identifier) { return false }
                        }
                    }
                }
            }
        }
        return (decl as VarDecl).isSome() || (decl as FuncDecl).isSome() || (decl as StructDecl).isSome() ||
            (decl as ClassDecl).isSome() || (decl as TypeAliasDecl).isSome() || (decl as GenericParamDecl).isSome()
    }
    public func Bindings(partial!: Bool = false): Array<SemanticBinding> {
        let result = ArrayList<SemanticBinding>()
        if (!succeeded && !partial) { return result.toArray() }
        for (item in index.occurrences) {
            let decl = item.declaration
            let key = if (decl.exportId.isEmpty() || decl.fullPackageName.isEmpty()) { "" }
                else { decl.fullPackageName + "|" + decl.exportId }
            result.add(SemanticBinding(item.location, location(decl.identifier), key,
                ASTKindName(decl.astKind), decl.identifier.Val(), item.isDeclaration, succeeded && renameAllowed(decl)))
        }
        return result.toArray()
    }

    // A missing dependency or another error in the enclosing function
    // invalidates the binding. Errors on the incomplete token itself are
    // expected, including the parser pointing just beyond a trailing dot.
    public func CheckCompletion(first: Int64, last: Int64): Unit {
        if (succeeded) { return }
        let source = compiler.GetSourceManager()
        let line = if (let Some(id) <- source.TryGetFileID(snapshot.uri)) {
            frontendLineAtOffset(source.GetSource(id), first)
        } else {
            ProtocolPositionAt(snapshot.text, first).line + 1
        }
        let recovered = if (let Some((start, end, _)) <- index.recovered.get(snapshot.uri)) {
            start == first && end == last
        } else { false }
        for (record in records where record.diagSeverity == DiagSeverity.DS_ERROR) {
            let begin = if (record.isRefactor) { record.mainHint.range.begin } else { record.start }
            if (begin.fileID == 0 || record.diagCategory == DiagCategory.IMPORT_PACKAGE ||
                record.diagCategory == DiagCategory.MODULE) {
                throw IllegalArgumentException(record.errorMessage)
            }
            if (recovered) { continue }
            let file = source.GetSource(begin.fileID)
            if (file.path != snapshot.uri) { continue }
            let at = file.PosToOffset(begin)
            if (at >= first && at <= last) { continue }
            if (first == last && at + 1 >= first && at <= last + 1) { continue }
            for (fn in index.invalidFunctions where fn.begin.fileID == begin.fileID &&
                fn.begin.line <= line && fn.end.line >= line &&
                fn.begin.line <= begin.line && fn.end.line >= begin.line) {
                throw IllegalArgumentException(record.errorMessage)
            }
        }
    }

    public func CompletionNames(at: Int64, member: Bool): Array<(String, String)> {
        if (let Some((first, _, names)) <- index.recovered.get(snapshot.uri) && first == at &&
            member == (at > 0 && snapshot.text[at - 1] == 46)) { return names }
        index.completion.names(snapshot.uri, at, member)
    }

    public func Symbols(): Array<(String, Int64, SemanticLocation)> {
        let result = ArrayList<(String, Int64, SemanticLocation)>()
        let local = index.byFile.get(snapshot.uri) ?? return []
        for (item in local where item.isDeclaration) {
            let decl = item.declaration
            let kind: Int64 = if ((decl as ClassDecl).isSome()) { 5 }
                else if ((decl as InterfaceDecl).isSome()) { 11 }
                else if ((decl as StructDecl).isSome()) { 23 }
                else if ((decl as EnumDecl).isSome()) { 10 }
                else if ((decl as FuncDecl).isSome()) { 12 }
                else { 13 }
            result.add((decl.identifier.Val(), kind, item.location))
        }
        result.toArray()
    }

    public func Hover(position: ProtocolPosition): Option<SemanticHover> {
        if (HasErrorAt(position)) { return None }
        if (let Some(hovers) <- index.macroHovers.get(snapshot.uri)) {
            for (hover in hovers) {
                let loc = hover.location
                if (position.line == loc.start.line && position.character >= loc.start.character &&
                    position.character < loc.end.character) { return Some(hover) }
            }
        }
        for (found in index.annotationHovers) {
            if (found.location.path == snapshot.uri && position.line == found.location.start.line &&
                position.line == found.location.end.line && position.character >= found.location.start.character &&
                position.character < found.location.end.character) { return Some(found) }
        }
        let local = index.byFile.get(snapshot.uri) ?? return None
        for (item in local) {
            let found = item.location
            if (position.line != found.start.line ||
                position.line != found.end.line || position.character < found.start.character ||
                position.character >= found.end.character) { continue }
            // A reference's type belongs to this resolved occurrence (including
            // instantiated generics and selected overloads), not its spelling or
            // the uninstantiated declaration in another compiler instance.
            if (let Some(ty) <- item.resolvedType) {
                try {
                    if (!ty.IsInvalid() && !ty.HasInvalidTy()) {
                        return Some(SemanticHover(item.declaration.identifier.Val() + ": " + ty.String(), found))
                    }
                } catch (e: Exception) { if (succeeded) { throw e } }
            }
            return None
        }
        return None
    }

    public func Definition(position: ProtocolPosition): Option<SemanticLocation> {
        if (let Some(declaration) <- target(position)) { return location(declaration.identifier) }
        return None
    }

    public func References(position: ProtocolPosition, includeDeclaration!: Bool = false): Array<SemanticLocation> {
        let results = ArrayList<SemanticLocation>()
        if (let Some(declaration) <- target(position)) {
            for (occurrence in index.occurrences) {
                if (occurrence.declaration == declaration && (includeDeclaration || !occurrence.isDeclaration)) {
                    results.add(occurrence.location)
                }
            }
        }
        return results.toArray()
    }
}

package cangjie_lsp_core

import std.collection.*
import std.fs.exists
import cangjie_lsp_protocol.*
import cjcj::ast.*
import cjcj::ast.AnnotationKind as AstAnnotationKind
import cjcj::ast.File as ASTFile
import cjcj::lex.{Lexer, TokenKind}
import cjcj::basic.SourceManager
import cjcj::basic.{applyLocaleOption, DiagKindRefactorIndex, Diagnostic, errorData, errorDataZh, isZh, tr}
import cjcj::mangle.BaseMangler
import cjcj::option.{CreateOptionTable, ArgList}
import cjcj::basic.DiagnosticEngine as BasicDiagnosticEngine
import cjcj::basic.{DiagnosticHandler, DiagHandlerKind, DiagSeverity}
import cjcj::frontend.{CompilerInvocation, CompilerInstance, CompileStage, DiagnosticEngine, SrcCodeCacheInfo}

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

private func diagnosticPlaceholderEnd(template: String, marker: Int64): Int64 {
    if (marker + 1 >= template.size) { return marker + 1 }
    if (template[marker + 1] == b'%') { return marker + 2 }
    var end = marker + 1
    while (end < template.size && template[end] >= b'0' && template[end] <= b'9') { end++ }
    if (end > marker + 1 && end + 1 < template.size && template[end] == b'$' && template[end + 1] == b's') {
        return end + 2
    }
    if (end == marker + 1 && template[end] == b's') { return end + 1 }
    return marker + 1
}

private func diagnosticPlaceholderIndex(template: String, marker: Int64, sequential: Int64): (Int64, Int64) {
    var cursor = marker + 1
    var value: Int64 = 0
    var explicit = false
    while (cursor < template.size && template[cursor] >= b'0' && template[cursor] <= b'9') {
        explicit = true
        value = value * 10 + Int64(template[cursor] - b'0')
        cursor++
    }
    if (explicit && cursor < template.size && template[cursor] == b'$') { return (value - 1, sequential) }
    return (sequential, sequential + 1)
}

private func extractDiagnosticArguments(template: String, message: String): Option<Array<String>> {
    let arguments = ArrayList<(Int64, String)>()
    var templateCursor: Int64 = 0
    var messageCursor: Int64 = 0
    var sequential: Int64 = 0
    var maxIndex: Int64 = -1
    while (templateCursor < template.size) {
        let markerOption = template.indexOf("%", templateCursor)
        let marker = markerOption.getOrDefault({ => template.size })
        let literal = template[templateCursor..marker]
        if (!message[messageCursor..].startsWith(literal)) { return None }
        messageCursor += literal.size
        if (marker >= template.size) { break }
        let end = diagnosticPlaceholderEnd(template, marker)
        if (end == marker + 2 && template[marker + 1] == b'%') {
            if (messageCursor >= message.size || message[messageCursor] != b'%') { return None }
            messageCursor++
            templateCursor = end
            continue
        }
        if (end == marker + 1) { return None }
        let nextMarker = template.indexOf("%", end).getOrDefault({ => template.size })
        let nextLiteral = template[end..nextMarker]
        var argumentEnd = message.size
        if (!nextLiteral.isEmpty()) {
            let argumentEndOption = message.indexOf(nextLiteral, messageCursor)
            if (let None <- argumentEndOption) { return None }
            argumentEnd = argumentEndOption.getOrThrow()
        }
        let slot = diagnosticPlaceholderIndex(template, marker, sequential)
        if (slot[0] < 0) { return None }
        arguments.add((slot[0], message[messageCursor..argumentEnd]))
        if (slot[0] > maxIndex) { maxIndex = slot[0] }
        sequential = slot[1]
        messageCursor = argumentEnd
        templateCursor = end
    }
    if (messageCursor != message.size) { return None }
    if (maxIndex < 0) { return Some([]) }
    let result = Array<String>(maxIndex + 1, repeat: "")
    for ((index, value) in arguments) { result[index] = value }
    return Some(result)
}

public func localizedDiagnosticMessage(diagnostic: Diagnostic): String {
    if (isZh()) { return diagnostic.errorMessage }
    let index = DiagKindRefactorIndex(diagnostic.rKind)
    let localized = errorDataZh.Get()[index].message
    let english = errorData.Get()[index].message
    if (localized.isEmpty() || english.isEmpty()) { return diagnostic.errorMessage }
    if (let Some(arguments) <- extractDiagnosticArguments(localized, diagnostic.errorMessage)) {
        return Diagnostic.InsertArguments(english, arguments)
    }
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

// The instance owns source storage, declarations and resolved references for
// this immutable snapshot. Queries never borrow an AST from another version.
public class SemanticDocument {
    public let snapshot: DocumentSnapshot
    public let diagnostics = DiagnosticEngine()
    public let compiler: CompilerInstance
    public let noSubpackages: Bool
    public let succeeded: Bool
    public let records: ArrayList<Diagnostic>
    private let occurrences = ArrayList<BoundOccurrence>()
    private let unsupportedImports = HashSet<Decl>()
    private let sourceDeclarations = HashMap<Decl, Decl>()
    private let annotationHovers = ArrayList<SemanticHover>()

    public init(snapshot: DocumentSnapshot, targetSdk: String, importPaths!: Array<String> = [], companions!: Array<DocumentSnapshot> = [], compilerArguments!: Array<String> = [], noSubpackages!: Bool = false) {
        this.snapshot = snapshot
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
        if (!inputs.contains(snapshot.uri)) { inputs.add(snapshot.uri) }
        for (peer in companions where !inputs.contains(peer.uri)) { inputs.add(peer.uri) }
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
        for (peer in companions) { compiler.bufferCache[peer.uri] = SrcCodeCacheInfo(peer.text) }
        // Compiler construction may initialize another frontend diagnostic
        // catalog after argument parsing. Re-apply the selected locale at the
        // last point before diagnostics can be emitted.
        applyLocaleOption(if (isZh()) { "zh" } else { "en" })
        succeeded = compiler.Compile(stage: CompileStage.SEMA) && diagnostics.GetErrorCount() == 0
        if (succeeded) {
            for (sourcePackage in compiler.GetSourcePackages()) {
                if (!compilerArguments.isEmpty()) { BaseMangler().MangleExportIds(sourcePackage) }
                for (file in sourcePackage.files) {
                    Walker(file, visitPre: Some({ node: Node => collect(node) }), walkExprDesugar: false).Walk()
                    for (spec in file.imports) { collectImport(file, spec.content) }
                }
            }
        }
    }

    private func location(identifier: Identifier): Option<SemanticLocation> {
        let begin = identifier.Begin()
        let end = identifier.End()
        if (begin.fileID == 0 || begin.fileID != end.fileID || begin.line < 1 || end.line < 1) { return None }
        let source = compiler.GetSourceManager().GetSource(begin.fileID)
        let first = source.PosToOffset(begin)
        let last = source.PosToOffset(end)
        if (last <= first) { return None }
        return Some(SemanticLocation(source.path, ProtocolPositionAt(source.buffer, first), ProtocolPositionAt(source.buffer, last)))
    }

    private func add(declaration: Decl, identifier: Identifier, isDeclaration: Bool, resolvedType: Option<Ty>): Unit {
        let source = sourceDeclarations.get(declaration).getOrDefault({ => declaration })
        if (let Some(found) <- location(identifier)) {
            for (old in occurrences) {
                if (old.declaration == source && old.isDeclaration == isDeclaration &&
                    old.location.path == found.path && old.location.start.line == found.start.line &&
                    old.location.start.character == found.start.character) { return }
            }
            occurrences.add(BoundOccurrence(source, found, isDeclaration, resolvedType))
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
        if (targets.size != 1) { for (decl in targets) { unsupportedImports.add(decl) }; return }
        add(targets[0], content.identifier, false, targets[0].GetTy())
    }

    private func collect(node: Node): VisitAction {
        // Walker visits MainDecl and its actual desugarDecl at the same token.
        // Preserve the source declaration identity; the generated function is
        // not a second editable declaration (and main remains non-renamable).
        if (let Some(entry) <- (node as MainDecl)) {
            if (let Some(lowered) <- entry.desugarDecl) { sourceDeclarations[lowered] = entry }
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
                annotationHovers.add(SemanticHover(description, found))
            }
        }
        if (let Some(reference) <- (node as RefExpr)) {
            if (let Some(target) <- reference.ref.target) {
                if (target.TestAttr(Attribute.CONSTRUCTOR) && target.outerDecl.isSome()) {
                    add(target.outerDecl.getOrThrow(), reference.ref.identifier, false, reference.GetTy())
                } else { add(target, reference.ref.identifier, false, reference.GetTy()) }
            }
        }
        if (let Some(member) <- (node as MemberAccess)) {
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
        for (occurrence in occurrences) {
            let found = occurrence.location
            if (found.path == snapshot.uri && position.line == found.start.line &&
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
        for (item in occurrences) {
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
        if (decl.isInMacroCall || decl.curMacroCall.isSome() || unsupportedImports.contains(decl) ||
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
    public func Bindings(): Array<SemanticBinding> {
        let result = ArrayList<SemanticBinding>()
        if (!succeeded) { return result.toArray() }
        for (item in occurrences) {
            let decl = item.declaration
            let key = if (decl.exportId.isEmpty() || decl.fullPackageName.isEmpty()) { "" }
                else { decl.fullPackageName + "|" + decl.exportId }
            result.add(SemanticBinding(item.location, location(decl.identifier), key,
                ASTKindName(decl.astKind), decl.identifier.Val(), item.isDeclaration, renameAllowed(decl)))
        }
        return result.toArray()
    }

    public func Hover(position: ProtocolPosition): Option<SemanticHover> {
        if (!succeeded) { return None }
        for (found in annotationHovers) {
            if (found.location.path == snapshot.uri && position.line == found.location.start.line &&
                position.line == found.location.end.line && position.character >= found.location.start.character &&
                position.character < found.location.end.character) { return Some(found) }
        }
        for (item in occurrences) {
            let found = item.location
            if (found.path != snapshot.uri || position.line != found.start.line ||
                position.line != found.end.line || position.character < found.start.character ||
                position.character >= found.end.character) { continue }
            // A reference's type belongs to this resolved occurrence (including
            // instantiated generics and selected overloads), not its spelling or
            // the uninstantiated declaration in another compiler instance.
            if (let Some(ty) <- item.resolvedType) {
                if (!ty.IsInvalid() && !ty.HasInvalidTy()) {
                    return Some(SemanticHover(item.declaration.identifier.Val() + ": " + ty.String(), found))
                }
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
            for (occurrence in occurrences) {
                if (occurrence.declaration == declaration && (includeDeclaration || !occurrence.isDeclaration)) {
                    results.add(occurrence.location)
                }
            }
        }
        return results.toArray()
    }
}

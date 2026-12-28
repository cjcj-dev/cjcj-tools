package cangjie_lsp_core
import std.collection.*
import cangjie_lsp_protocol.*
import cjcj::ast.*
import cjcj::lex.{Lexer, TokenKind, StringPartKind}
import cjcj::basic.{SourceManager, DiagnosticEngine, DiagSeverity}
import cjcj::frontend.ExtendMemberQueryType
import cjcj::sema.HasLocalSignature

public class CompletionSpan {
    public let first: Int64
    public let last: Int64
    public let prefix: String
    public let inAssembly: Bool
    public let inAssemblyOptions: Bool
    public init(text: String, position: ProtocolPosition) {
        let offset = ProtocolOffset(text, position)
        let (start, end, calls) = identifierBounds(text, offset)
        first = start; last = end
        prefix = text[first..offset]
        inAssemblyOptions = calls.size >= 2 && calls[calls.size - 1] == "options" &&
            isAssembly(calls[calls.size - 2])
        inAssembly = inAssemblyOptions || (!calls.isEmpty() && isAssembly(calls[calls.size - 1]))
    }
    private static func isAssembly(name: String): Bool { name == "asm" || name == "globalAsm" }
    private static func identifierBounds(text: String, offset: Int64): (Int64, Int64, ArrayList<String>) {
        let diagnostics = DiagnosticEngine()
        let lexer = Lexer(text, diagnostics, SourceManager())
        var calls = ArrayList<String>()
        var previous = ""
        var start = offset
        var end = offset
        var chosen = false
        while (true) {
            let token = lexer.Next()
            if (token.kind == TokenKind.END) { break }
            let begin = byteOffset(text, token.Begin().line, token.Begin().column)
            let finish = begin + token.Length()
            // Only open calls at the cursor count. A substring search also matches wasm() and literal text.
            if (finish <= offset && token.kind != TokenKind.NL) {
                if (token.kind == TokenKind.LPAREN) { calls.add(previous) }
                if (token.kind == TokenKind.RPAREN && !calls.isEmpty()) { calls.remove(at: calls.size - 1) }
                previous = if (token.kind == TokenKind.IDENTIFIER) { token.Value() } else { "" }
            }
            if (begin <= offset && offset <= finish) {
                if (token.kind == TokenKind.IDENTIFIER || (token.kind == TokenKind.AS && offset == finish)) {
                    start = begin; end = finish; chosen = true
                } else if ((token.kind == TokenKind.STRING_LITERAL || token.kind == TokenKind.MULTILINE_STRING) &&
                    offset < finish) {
                    var inside = false
                    for (part in lexer.GetStrParts(token) where part.strKind == StringPartKind.EXPR) {
                        // The frontend's part includes both interpolation delimiters.
                        let left = byteOffset(text, part.begin.line, part.begin.column) + 2
                        let right = left + part.value.size - 3
                        if (left <= offset && offset <= right) {
                            let (innerStart, innerEnd, innerCalls) = identifierBounds(text[left..right], offset - left)
                            start = left + innerStart; end = left + innerEnd; calls = innerCalls
                            chosen = true; inside = true; break
                        }
                    }
                    if (!inside) { throw IllegalArgumentException("Completion inside literal text is not a semantic reference") }
                } else if (!chosen && begin <= offset && offset < finish) {
                    throw IllegalArgumentException("Completion position is not an identifier boundary")
                }
            }
        }
        for (comment in lexer.GetComments()) {
            let begin = byteOffset(text, comment.Begin().line, comment.Begin().column)
            if (begin <= offset && offset < begin + comment.Length()) {
                throw IllegalArgumentException("Completion inside a comment is not a semantic reference")
            }
        }
        if (diagnostics.GetErrorCount() != 0) { throw IllegalArgumentException("Completion requires a lexically valid snapshot") }
        return (start, end, calls)
    }
    private static func byteOffset(text: String, line: Int64, column: Int64): Int64 {
        var row: Int64 = 1; var offset: Int64 = 0
        let bytes = text.toArray()
        while (row < line && offset < bytes.size) { if (bytes[offset] == 10) { row++ }; offset++ }
        if (row != line || column < 1 || offset + column - 1 > bytes.size) { throw IllegalArgumentException("Invalid frontend token position") }
        return offset + column - 1
    }
}

// Names are discovered only from the request's lexical ancestors or actual
// receiver. These records are NOT completion results: normal SEMA must resolve
// every proposed replacement before it can cross the protocol boundary.
public class CompletionName {
    public let name: String
    public let declaration: Option<SemanticLocation>
    public let exportKey: String
    public let kind: String
    public init(name: String, declaration: Option<SemanticLocation>, exportKey: String, kind: String) {
        this.name = name; this.declaration = declaration; this.exportKey = exportKey; this.kind = kind
    }
}

extend SemanticDocument {
    public func CompletionImportPath(marker: String, at: Int64): Option<(String, Bool)> {
        for (pkg in compiler.GetSourcePackages()) {
            for (file in pkg.files where file.filePath == snapshot.uri) {
                let paths = ArrayList<(String, Bool)>()
                Walker(file, visitPre: Some({ node: Node =>
                    if (let Some(content) <- (node as ImportContent)) {
                        let id = content.identifier
                        if (id.Val() == marker && id.Begin().fileID != 0 &&
                            compiler.GetSourceManager().GetSource(id.Begin().fileID).PosToOffset(id.Begin()) == at) {
                            paths.add((content.GetPrefixPath(), content.hasDoubleColon && content.prefixPaths.size == 1))
                        }
                    }
                    VisitAction.WALK_CHILDREN
                }), walkExprDesugar: false).Walk()
                if (paths.size == 1) { return Some(paths[0]) }
            }
        }
        return None
    }

    public func CompletionExternalError(marker: String, at: Int64): String {
        // Preserve diagnostics outside the hole. A matching candidate must
        // repair the entire normal SEMA input; these diagnostics forbid
        // unrelated fallback names from certifying an empty result.
        for (diagnostic in records) {
            if (diagnostic.diagSeverity != DiagSeverity.DS_ERROR) { continue }
            let begin = if (diagnostic.isRefactor) { diagnostic.mainHint.range.begin } else { diagnostic.start }
            let end = if (diagnostic.isRefactor) { diagnostic.mainHint.range.end } else { diagnostic.end }
            let message = diagnostic.errorMessage
            if (begin.fileID == 0 || end.fileID != begin.fileID) { return message }
            let source = compiler.GetSourceManager().GetSource(begin.fileID)
            let first = source.PosToOffset(begin); let last = max(first, source.PosToOffset(end))
            if (source.path != snapshot.uri || last < at || first > at + marker.size) {
                return message
            }
        }
        return ""
    }

    public func CompletionNames(marker: String, at: Int64, prefix: String): Array<CompletionName> {
        let holes = ArrayList<Node>()
        for (pkg in compiler.GetSourcePackages()) { for (file in pkg.files) {
            Walker(file, visitPre: Some({ node: Node =>
                var identifier: Option<Identifier> = None
                if (let Some(content) <- (node as ImportContent)) { identifier = Some(content.identifier) }
                if (let Some(ref) <- (node as RefExpr)) { identifier = Some(ref.ref.identifier) }
                if (let Some(member) <- (node as MemberAccess)) { identifier = Some(member.field) }
                if (let Some(ref) <- (node as RefType)) { identifier = Some(ref.ref.identifier) }
                if (let Some(member) <- (node as QualifiedType)) { identifier = Some(member.field) }
                if (let Some(id) <- identifier) {
                    if (id.Val() == marker && id.Begin().fileID != 0) {
                        let source = compiler.GetSourceManager().GetSource(id.Begin().fileID)
                        if (source.path == snapshot.uri && source.PosToOffset(id.Begin()) == at) { holes.add(node) }
                    }
                }
                VisitAction.WALK_CHILDREN
            }), walkExprDesugar: false).Walk()
        } }
        if (holes.size != 1 || ((holes[0] as ImportContent).isNone() &&
            (holes[0].curFile.isNone() || holes[0].scopeName.isEmpty()))) {
            throw IllegalArgumentException("Completion has no unambiguous current semantic hole")
        }
        let hole = holes[0]
        let candidates = ArrayList<CompletionName>()
        let seen = HashSet<String>()
        let localMode = compiler.invocation.globalOptions.enableLocalMode
        let add = { name: String, decl: Decl =>
            if (name != marker && name.startsWith(prefix) && !name.isEmpty()) {
                if (!localMode && (HasModalInputs(decl) || HasLocalModifier(decl, TokenKind.EXCLAVE) ||
                    (decl.GetTy().map(HasLocalSignature) ?? false))) { return }
                let id = decl.identifier; var location: Option<SemanticLocation> = None
                if (id.Begin().fileID != 0 && id.End().fileID == id.Begin().fileID) {
                    let source = compiler.GetSourceManager().GetSource(id.Begin().fileID)
                    location = Some(SemanticLocation(source.path,
                        ProtocolPositionAt(source.buffer, source.PosToOffset(id.Begin())),
                        ProtocolPositionAt(source.buffer, source.PosToOffset(id.End()))))
                }
                let key = if (!decl.fullPackageName.isEmpty() && !decl.exportId.isEmpty()) { decl.fullPackageName + "|" + decl.exportId } else { "" }
                let identity = name + ":" + decl.objectId.toString()
                if (seen.add(identity) && (location.isSome() || !key.isEmpty())) {
                    candidates.add(CompletionName(name, location, key, ASTKindName(decl.astKind)))
                }
            }
        }
        if (let Some(content) <- (hole as ImportContent)) {
            let packageName = content.GetPrefixPath()
            if (packageName.isEmpty()) { throw IllegalArgumentException("Import completion requires a selected package") }
            for ((name, declarations) in compiler.importManager.getOrThrow().GetPackageMembers(packageName)) {
                for (decl in declarations) { add(name, decl) }
            }
            return candidates.toArray()
        }
        var receiver: Option<Node> = None
        if (let Some(member) <- (hole as MemberAccess)) { receiver = Some(member.baseExpr.getOrThrow()) }
        if (let Some(member) <- (hole as QualifiedType)) { receiver = Some(member.baseType.getOrThrow()) }
        if (let Some(base) <- receiver) {
            var packageReceiver = false
            if (let Some(target) <- base.GetTarget()) {
                if (let Some(pkg) <- (target as PackageDecl)) {
                    packageReceiver = true
                    for ((name, declarations) in compiler.importManager.getOrThrow().GetPackageMembers(pkg.fullPackageName)) {
                        for (decl in declarations) { add(name, decl) }
                    }
                }
            }
            if (!packageReceiver) {
                let ty = base.GetTy().getOrThrow()
                if (ty.IsInvalid() || ty.HasInvalidTy()) { throw IllegalArgumentException("Completion receiver type is invalid") }
                if (let Some(decl) <- Ty.GetDeclPtrOfTy(ty)) {
                    for (item in decl.GetMemberDecls()) { add(item.identifier.Val(), item) }
                    if (let Some(inherited) <- (decl as InheritableDecl)) {
                        for (parent in inherited.GetAllSuperDecls()) { for (item in parent.GetMemberDecls()) { add(item.identifier.Val(), item) } }
                    }
                }
                for (item in compiler.GetAllVisibleExtendMembers(ExtendMemberQueryType.ByTy(ty), hole.curFile.getOrThrow())) { add(item.identifier.Val(), item) }
            }
        } else {
            let scopes = HashSet<String>(); var scope = hole.scopeName
            while (!scope.isEmpty()) { scopes.add(scope); scope = GetParentScopeName(scope) }
            for (pkg in compiler.GetSourcePackages()) { for (file in pkg.files) {
                Walker(file, visitPre: Some({ node: Node =>
                    if (let Some(decl) <- (node as Decl)) {
                        if (scopes.contains(GetScopeNameWithoutTail(decl.scopeName))) { add(decl.identifier.Val(), decl) }
                    }
                    VisitAction.WALK_CHILDREN
                }), walkExprDesugar: false).Walk()
            } }
            for (group in compiler.importManager.getOrThrow().GetImportedDecls(hole.curFile.getOrThrow())) {
                for (decl in group.decls) { add(group.name, decl) }
            }
        }
        return candidates.toArray()
    }
}

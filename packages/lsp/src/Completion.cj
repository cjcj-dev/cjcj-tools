package cangjie_lsp_core
import std.collection.*
import cangjie_lsp_protocol.*
import cjcj::ast.*
import cjcj::lex.{Lexer, TokenKind, StringPartKind}
import cjcj::basic.{SourceManager, DiagnosticEngine}
import cjcj::frontend.ExtendMemberQueryType
import cjcj::sema.{HasLocalSignature, GetAccessibleDecls}

public class CompletionSpan {
    public let first: Int64
    public let last: Int64
    public let prefix: String
    public let inAssembly: Bool
    public let inAssemblyOptions: Bool
    public init(text: String, position: ProtocolPosition, checked!: Bool = false) {
        let offset = ProtocolOffset(text, position)
        let (start, end, calls) = identifierBounds(text, offset, checked)
        first = start; last = end
        prefix = text[first..offset]
        inAssemblyOptions = calls.size >= 2 && calls[calls.size - 1] == "options" &&
            isAssembly(calls[calls.size - 2])
        inAssembly = inAssemblyOptions || (!calls.isEmpty() && isAssembly(calls[calls.size - 1]))
    }
    init(text: String, start: Int64, end: Int64, cursor: Int64) {
        first = start; last = end; prefix = text[start..cursor]
        inAssemblyOptions = false; inAssembly = false
    }
    private static func isAssembly(name: String): Bool { name == "asm" || name == "globalAsm" }
    private static func identifierBounds(text: String, offset: Int64, checked: Bool): (Int64, Int64, ArrayList<String>) {
        let diagnostics = DiagnosticEngine()
        let lexer = Lexer(text, diagnostics, SourceManager())
        let lines = ArrayList<Int64>([0])
        let bytes = text.toArray()
        for (i in 0..bytes.size where bytes[i] == 10) { lines.add(i + 1) }
        var calls = ArrayList<String>()
        var previous = ""
        var start = offset
        var end = offset
        var chosen = false
        while (true) {
            let token = lexer.Next()
            if (token.kind == TokenKind.END) { break }
            let begin = byteOffset(lines, token.Begin().line, token.Begin().column)
            // A successfully compiled snapshot already passed the lexer.
            // The suffix cannot affect the token or call stack at the cursor.
            if (checked && begin > offset) { break }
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
                        let left = byteOffset(lines, part.begin.line, part.begin.column) + 2
                        if (part.value.size < 2 || !part.value.startsWith("\${")) { continue }
                        let right = left + part.value.size - (if (part.value.endsWith("}")) { 3 } else { 2 })
                        if (right > text.size || right < left) { continue }
                        if (left <= offset && offset <= right) {
                            let (innerStart, innerEnd, innerCalls) = identifierBounds(text[left..right], offset - left, checked)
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
            let begin = byteOffset(lines, comment.Begin().line, comment.Begin().column)
            if (begin <= offset && offset < begin + comment.Length()) {
                throw IllegalArgumentException("Completion inside a comment is not a semantic reference")
            }
        }
        if (diagnostics.GetErrorCount() != 0) { throw IllegalArgumentException("Completion requires a lexically valid snapshot") }
        return (start, end, calls)
    }
    private static func byteOffset(lines: ArrayList<Int64>, line: Int64, column: Int64): Int64 {
        if (line < 1 || line > lines.size || column < 1) { throw IllegalArgumentException("Invalid frontend token position") }
        return lines[line - 1] + column - 1
    }
}

// Project compiler-owned declarations into plain values on the analysis
// worker. No walker, candidate compilation or type substitution on a request.
class CompletionIndex {
    private let members = HashMap<String, HashMap<Int64, Array<(String, String)>>>()
    private let imports = HashMap<String, Array<(String, String)>>()
    private let scopes = HashMap<String, ArrayList<(Int64, Int64, String)>>()
    private let declarations = HashMap<String, ArrayList<(String, Int64, String, String)>>()

    private func visible(doc: SemanticDocument, decl: Decl): Bool {
        doc.compiler.invocation.globalOptions.enableLocalMode ||
            !(HasModalInputs(decl) || HasLocalModifier(decl, TokenKind.EXCLAVE) ||
                (decl.GetTy().map(HasLocalSignature) ?? false))
    }

    func collect(doc: SemanticDocument, node: Node): Unit {
        if (node.begin.fileID == 0 || node.scopeName.isEmpty()) { return }
        let source = doc.compiler.GetSourceManager().GetSource(node.begin.fileID)
        let path = source.path
        let start = source.PosToOffset(node.begin)
        if (!scopes.contains(path)) { scopes[path] = ArrayList<(Int64, Int64, String)>() }
        if (node.end.fileID == node.begin.fileID) {
            let end = source.PosToOffset(node.end)
            scopes[path].add((start, end, node.scopeName))
            // A trailing dot can survive parsing as just its base expression.
            if (end < source.buffer.size && source.buffer[end] == 46) {
                if (let Some(expr) <- (node as Expr)) { receiver(doc, path, end + 1, expr, expr) }
            }
        }
        if (let Some(member) <- (node as MemberAccess)) {
            if (let Some(base) <- member.baseExpr) {
                if (member.dotPos.fileID == node.begin.fileID) {
                    let dot = if (let Some(call) <- member.curMacroCall && let Some(inv) <- call.GetConstInvocation()) {
                        inv.macroCallDiagInfo.new2originPosMap.get(member.dotPos.Hash32()) ?? member.dotPos
                    } else { member.dotPos }
                    if (dot.fileID == node.begin.fileID) {
                        receiver(doc, path, source.PosToOffset(dot) + 1, base, member)
                    }
                }
            }
        }
        if (let Some(decl) <- (node as Decl)) {
            if (decl.identifier.Empty() || !visible(doc, decl)) { return }
            let ty = decl.GetTy() ?? return ()
            let scope = GetScopeNameWithoutTail(decl.scopeName)
            if (!declarations.contains(scope)) { declarations[scope] = ArrayList<(String, Int64, String, String)>() }
            let first = if (decl.TestAttr(Attribute.GLOBAL) || (decl as FuncDecl).isSome()) { -1 } else { start }
            declarations[scope].add((path, first, decl.identifier.Val(), ty.String()))
        }
    }

    func collectImports(doc: SemanticDocument, file: File): Unit {
        let names = ArrayList<(String, String)>()
        for (group in doc.compiler.importManager.getOrThrow().GetImportedDecls(file)) {
            for (decl in group.decls where visible(doc, decl)) {
                if (let Some(ty) <- decl.GetTy()) { names.add((group.name, ty.String())) }
            }
        }
        imports[file.filePath] = names.toArray()
    }

    private func receiver(doc: SemanticDocument, path: String, at: Int64, base: Expr, site: Expr): Unit {
        let file = site.curFile ?? return ()
        let compiler = doc.compiler
        let names = ArrayList<(String, String)>()
        let ty = base.GetTy() ?? return ()
        if (ty.IsInvalid() || ty.HasInvalidTy()) { return }
        let tm = compiler.typeManager.getOrThrow().AsFaithfulSemaTypeManager()
        let ctx = compiler.GetASTContextByPackage(file.curPackage.getOrThrow()) ?? return ()
        let candidates = ArrayList<Decl>()
        let target = base.GetTarget()
        let instance = (base as RefExpr).map { ref => ref.isThis || ref.isSuper } ?? false
        let staticAccess = !instance && (target.map { d => (d as InheritableDecl).isSome() } ?? false)
        if (let Some(decl) <- Ty.GetDeclPtrOfTy(ty)) {
            candidates.add(all: decl.GetMemberDecls())
            if (let Some(inherited) <- (decl as InheritableDecl)) {
                for (parent in inherited.GetAllSuperDecls()) { candidates.add(all: parent.GetMemberDecls()) }
            }
        }
        candidates.add(all: compiler.GetAllVisibleExtendMembers(ExtendMemberQueryType.ByTy(ty), file))
        let mapping = tm.GetSubstituteMapping(ty, TypeSubst())
        for (decl in GetAccessibleDecls(tm, ctx, site, candidates)) {
            if (decl.TestAttr(Attribute.STATIC) != staticAccess || !visible(doc, decl) ||
                decl.TestAttr(Attribute.CONSTRUCTOR)) { continue }
            if (let Some(memberTy) <- decl.GetTy()) {
                names.add((decl.identifier.Val(), tm.GetInstantiatedTy(memberTy, mapping).String()))
            }
        }
        remember(path, at, names.toArray())
    }

    func remember(path: String, at: Int64, names: Array<(String, String)>): Unit {
        if (!members.contains(path)) { members[path] = HashMap<Int64, Array<(String, String)>>() }
        members[path][at] = names
    }

    func names(path: String, at: Int64, member: Bool): Array<(String, String)> {
        if (member) {
            let entries = members.get(path) ?? return []
            return entries.get(at) ?? []
        }
        var scope = ""
        var length = Int64.Max
        if (let Some(ranges) <- scopes.get(path)) {
            for ((first, last, name) in ranges where first <= at && at <= last && last - first <= length) {
                scope = name
                length = last - first
            }
        }
        let result = ArrayList<(String, String)>()
        while (!scope.isEmpty()) {
            if (let Some(entries) <- declarations.get(scope)) {
                for ((file, first, name, detail) in entries where first < 0 || (path == file && first < at)) {
                    result.add((name, detail))
                }
            }
            scope = GetParentScopeName(scope)
        }
        if (let Some(entries) <- imports.get(path)) { result.add(all: entries) }
        result.toArray()
    }
}

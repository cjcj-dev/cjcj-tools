package cangjie_lsp
import std.collection.*
import std.sort.*
import stdx.encoding.json.*
import cangjie_lsp_core.*
import cangjie_lsp_protocol.*
import cjcj::basic.{DiagKindRefactor, DiagnosticEngine, Position, Source, tr}
import cjcj::lex.{Lexer, TokenKind}

// Equal offsets alone do not establish the same token or lexical context.
func samePrefix(text: String, saved: String, point: ProtocolPosition): Bool {
    if (point.line > text.size) { return false }
    let next = ProtocolPosition(point.line + 1, 0)
    let end = ProtocolOffset(text, next)
    return end == ProtocolOffset(saved, next) && text[0..end] == saved[0..end]
}

private func isIdentByte(b: UInt8): Bool {
    (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || (b >= 48 && b <= 57) || b == 95 || b >= 128
}

// Match only delimiter tokens. Parentheses in literals and comments are
// part of the call text, but must not change which callee qualifies a member.
private func callOpenings(prefix: String): HashMap<Int64, Int64> {
    let source = Source(0, "", prefix)
    let lexer = Lexer(prefix, DiagnosticEngine(), source, Position(1, 1))
    let stack = ArrayList<Int64>()
    let openings = HashMap<Int64, Int64>()
    while (true) {
        let token = lexer.NextView()
        if (token.kind == TokenKind.END) { break }
        if (token.kind != TokenKind.LPAREN && token.kind != TokenKind.RPAREN) { continue }
        let pos = token.Begin()
        let offset = source.lineOffsets[pos.line - 1] + pos.column - 1
        if (token.kind == TokenKind.LPAREN) {
            stack.add(offset)
        } else if (!stack.isEmpty()) {
            openings[offset] = stack.remove(at: stack.size - 1)
        }
    }
    return openings
}

// Extract the identifier and any immediately preceding member/module qualifier
// chain at a cursor position so stale-snapshot queries reject changed symbols.
func qualifiedTokenAt(text: String, point: ProtocolPosition): String {
    let bytes = text.toArray()
    let offset = ProtocolOffset(text, point)
    if (bytes.isEmpty()) { return "" }
    var probe = offset
    if (probe >= bytes.size || !isIdentByte(bytes[probe])) {
        if (probe > 0 && isIdentByte(bytes[probe - 1])) { probe-- }
        else { return "" }
    }
    var start = probe
    while (start > 0 && isIdentByte(bytes[start - 1])) { start-- }
    var end = probe + 1
    while (end < bytes.size && isIdentByte(bytes[end])) { end++ }
    let parts = ArrayList<String>([text[start..end]])
    var openings: Option<HashMap<Int64, Int64>> = None
    var cursor = start
    while (cursor > 0) {
        var ws = cursor
        while (ws > 0 && (bytes[ws - 1] == 32 || bytes[ws - 1] == 9)) { ws-- }
        if (ws == 0) { break }
        var sep = ""
        if (bytes[ws - 1] == 46) {
            if (ws >= 2 && bytes[ws - 2] == 63) { sep = "?."; ws -= 2 }
            else { sep = "."; ws -= 1 }
        } else if (ws >= 2 && bytes[ws - 1] == 58 && bytes[ws - 2] == 58) {
            sep = "::"; ws -= 2
        } else { break }
        while (ws > 0 && (bytes[ws - 1] == 32 || bytes[ws - 1] == 9)) { ws-- }
        var callSuffix = ""
        if (ws > 0 && bytes[ws - 1] == b')') {
            let closeEnd = ws
            let pairs = openings ?? callOpenings(text[..closeEnd])
            openings = pairs
            // An unmatched close cannot establish the receiver's identity.
            ws = pairs.get(closeEnd - 1) ?? return ""
            callSuffix = text[ws..closeEnd]
            while (ws > 0 && (bytes[ws - 1] == 32 || bytes[ws - 1] == 9)) { ws-- }
        }
        if (ws == 0 || !isIdentByte(bytes[ws - 1])) {
            if (!callSuffix.isEmpty()) { parts.add(callSuffix, at: 0) }
            parts.add(sep, at: 0)
            break
        }
        let qEnd = ws
        var qStart = ws
        while (qStart > 0 && isIdentByte(bytes[qStart - 1])) { qStart-- }
        parts.add(sep, at: 0)
        parts.add(text[qStart..qEnd] + callSuffix, at: 0)
        cursor = qStart
    }
    let out = StringBuilder()
    for (part in parts) { out.append(part) }
    return out.toString()
}

private func dotReceiverExpression(prefix: String): String {
    let bytes = prefix.toArray()
    var i = bytes.size
    while (i > 0) {
        let b = bytes[i - 1]
        if (b == 10 || b == 13 || b == 59 || b == 123 || b == 125 || b == 44 || b == 61) { break }
        i--
    }
    return prefix[i..].trimAscii()
}

private func braceDepthBefore(text: String, endOffset: Int64): Int64 {
    let bytes = text.toArray()
    let limit = if (endOffset < bytes.size) { endOffset } else { bytes.size }
    var depth: Int64 = 0
    for (i in 0..limit) {
        if (bytes[i] == 123) { depth++ }
        else if (bytes[i] == 125) { depth-- }
    }
    return depth
}

class CompletionRequest {
    let original: DocumentSnapshot
    let span: CompletionSpan
    let document: SemanticDocument
    let prior: Option<SemanticDocument>
    let projectPackages: HashSet<String>
    let dependenciesValid: Bool
    let editRange: JsonValue
    let stale: Bool

    init(document: SemanticDocument, projectPackages: HashSet<String>, valid: Bool,
        point: ProtocolPosition, prior: Option<SemanticDocument>, live: Option<DocumentSnapshot>) {
        this.document = document
        this.projectPackages = projectPackages
        dependenciesValid = valid
        this.prior = prior
        original = live ?? document.snapshot
        stale = live.isSome()
        // A pending edit may have introduced a lexical error after the
        // cursor. Reuse checked text only through an identical request line.
        let saved = prior ?? document
        let checked = saved.succeeded && (!stale || samePrefix(original.text, saved.snapshot.text, point))
        let repair: Option<CompletionSpan> = if (!checked && !stale) { document.RecoveredCompletionSpan(point) } else { None }
        span = repair ?? CompletionSpan(if (checked) { saved.snapshot.text } else { original.text }, point, checked: checked)
        editRange = rangeJson(ProtocolPositionAt(original.text, span.first), ProtocolPositionAt(original.text, span.last))
    }

    func result(): JsonValue {
        if (let Some(items) <- syntaxItems()) { return finish(items) }
        let before = original.text[0..span.first]
        let lines = before.split("\n")
        let line = if (lines.isEmpty()) { "" } else { lines[lines.size - 1].trimAsciiStart() }
        if (line.startsWith("import ")) {
            let path = line[7..]
            let organization = path.endsWith("::")
            let prefix = if (organization) { path[..path.size - 2] }
                else if (path.endsWith(".")) { path[..path.size - 1] } else { "" }
            if (let Some(items) <- projectImportItems(prefix, organization)) { return finish(items) }
        }
        if (!dependenciesValid) { throw IllegalArgumentException("Completion requires valid project dependencies") }
        let point = ProtocolPositionAt(original.text, span.first)
        let doc = prior ?? document
        if (!stale) { doc.CheckCompletion(span.first, span.last) }
        let at = ProtocolOffset(doc.snapshot.text, point)
        if (stale) {
            if (before.endsWith(".")) {
                if (at > doc.snapshot.text.size || !doc.snapshot.text[0..at].endsWith(".") ||
                    dotReceiverExpression(before) != dotReceiverExpression(doc.snapshot.text[0..at])) {
                    return finish([])
                }
            } else if (braceDepthBefore(original.text, span.first) != braceDepthBefore(doc.snapshot.text, at)) {
                return finish([])
            }
        }
        let seen = HashSet<String>()
        let items = ArrayList<JsonValue>()
        let add = { name: String, detail: String =>
            if (!name.isEmpty() && name.startsWith(span.prefix) && seen.add(name)) {
                items.add(item(name, detail))
            }
        }
        // Prefer the instantiated type of the actual overload at this token.
        let allowHover = !stale || { =>
            let liveTok = qualifiedTokenAt(original.text, point)
            !liveTok.isEmpty() && liveTok == qualifiedTokenAt(doc.snapshot.text, point)
        }()
        if (allowHover) {
            if (let Some(found) <- doc.Hover(point)) {
                let start = ProtocolOffset(doc.snapshot.text, found.location.start)
                let end = ProtocolOffset(doc.snapshot.text, found.location.end)
                add(doc.snapshot.text[start..end], found.text)
            }
        }
        for ((name, ty) in doc.CompletionNames(at, before.endsWith("."))) {
            add(name, name + ": " + ty)
        }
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
        if (at >= 0 && !before.endsWith(".")) {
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

    private func projectImportItems(prefix: String, organization: Bool): Option<Array<JsonValue>> {
        if (projectPackages.isEmpty()) { return None }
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
        for (diag in document.records where diag.rKind == DiagKindRefactor.package_multiple_package_declarations) {
            // A mismatched source declaration cannot override the selected module.
            return Some([])
        }
        return None
    }

    private func item(name: String, detail: String): JsonValue {
        return object([("label", JsonString(name)), ("detail", JsonString(detail)),
            ("textEdit", object([("range", editRange),
                ("newText", JsonString(name))]))])
    }

    private func finish(items: Array<JsonValue>): JsonValue {
        return object([("isIncomplete", JsonBool(stale)), ("items", JsonArray(items))])
    }
}

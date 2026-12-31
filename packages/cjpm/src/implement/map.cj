// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.fs.*
import std.sort.*
import cjpm.config.*

public class MapConfig {
    public var isJson: Bool = false
    public var showCycles: Bool = false
    public var showHotspots: Bool = false
    public var noTests: Bool = false
    public var filterPkg: String = ""
    public var limit: Int64 = 10
    public var rootDir: String = DIR_CURRENT
}

public class MapSymbol {
    public let file: String
    public let pkg: String
    public let kind: String
    public let name: String
    public let visibility: String
    public let line: Int64
    public let endLine: Int64
    public let lines: Int64
    public let cc: Int64

    public init(file: String, pkg: String, kind: String, name: String, visibility: String,
        line: Int64, endLine: Int64, cc: Int64) {
        this.file = file
        this.pkg = pkg
        this.kind = kind
        this.name = name
        this.visibility = visibility
        this.line = line
        this.endLine = endLine
        this.lines = if (endLine >= line) { endLine - line + 1 } else { 1 }
        this.cc = cc
    }
}

public class MapEdge {
    public let fromPkg: String
    public let toPkg: String
    public let count: Int64

    public init(fromPkg: String, toPkg: String, count: Int64) {
        this.fromPkg = fromPkg
        this.toPkg = toPkg
        this.count = count
    }
}

public class MapPackageSummary {
    public let name: String
    public var files: Int64 = 0
    public var lines: Int64 = 0
    public var symbols: Int64 = 0
    public var publicSymbols: Int64 = 0
    public var fanIn: Int64 = 0
    public var fanOut: Int64 = 0
    public var maxCc: Int64 = 0
    public var maxCcSymbol: String = ""

    public init(name: String) {
        this.name = name
    }
}

public class MapReport {
    public let workspace: String
    public let files = ArrayList<ScannedFile>()
    public let packages: ArrayList<MapPackageSummary> = ArrayList<MapPackageSummary>()
    public let edges: ArrayList<MapEdge> = ArrayList<MapEdge>()
    public let cycles: ArrayList<ArrayList<String>> = ArrayList<ArrayList<String>>()
    public let symbols: ArrayList<MapSymbol> = ArrayList<MapSymbol>()
    public let largestSymbols: ArrayList<MapSymbol> = ArrayList<MapSymbol>()
    public let complexSymbols: ArrayList<MapSymbol> = ArrayList<MapSymbol>()
    public let coupledPackages: ArrayList<MapPackageSummary> = ArrayList<MapPackageSummary>()
    public var totalFiles: Int64 = 0
    public var totalLines: Int64 = 0

    public init(workspace: String) {
        this.workspace = workspace
    }
}

public class ScannedFile {
    public let file: String
    public let pkg: String
    public let lines: Int64
    public let imports: ArrayList<String>
    public let symbols: ArrayList<MapSymbol>

    public init(file: String, pkg: String, lines: Int64, imports: ArrayList<String>, symbols: ArrayList<MapSymbol>) {
        this.file = file
        this.pkg = pkg
        this.lines = lines
        this.imports = imports
        this.symbols = symbols
    }
}

enum ScanTokKind {
    | Ident
    | Symbol
    | Newline
}

struct ScanToken {
    let kind: ScanTokKind
    let text: String
    let line: Int64
    let offset: Int64
    init(kind: ScanTokKind, text: String, line: Int64, offset: Int64) {
        this.offset = offset
        this.kind = kind
        this.text = text
        this.line = line
    }
}

private func isIdentStart(b: UInt8): Bool {
    return (b >= b'a' && b <= b'z') || (b >= b'A' && b <= b'Z') || b == b'_' || b >= 128
}

private func isIdentContinue(b: UInt8): Bool {
    return isIdentStart(b) || (b >= b'0' && b <= b'9')
}

private func countLines(content: String): Int64 {
    if (content.isEmpty()) { return 0 }
    let bytes = content.toArray()
    var lines: Int64 = 1
    for (b in bytes) {
        if (b == b'\n') { lines++ }
    }
    if (bytes[bytes.size - 1] == b'\n') { lines-- }
    return if (lines < 1) { 1 } else { lines }
}

// Fast single-pass Cangjie source tokenizer that skips comments (including nested
// block comments) and all string literal forms (normal, triple-quoted, raw #"..."#).
private func tokenizeCangjieSource(content: String): ArrayList<ScanToken> {
    let tokens = ArrayList<ScanToken>()
    let bytes = content.toArray()
    let n = bytes.size
    var i: Int64 = 0
    var line: Int64 = 1
    while (i < n) {
        let c = bytes[i]
        if (c == b' ' || c == b'\t' || c == b'\r') {
            i++
            continue
        }
        if (c == b'\n') {
            tokens.add(ScanToken(Newline, "\n", line, i))
            line++
            i++
            continue
        }
        // Line comment //
        if (c == b'/' && i + 1 < n && bytes[i + 1] == b'/') {
            i += 2
            while (i < n && bytes[i] != b'\n') { i++ }
            continue
        }
        // Nested block comment /* ... */
        if (c == b'/' && i + 1 < n && bytes[i + 1] == b'*') {
            var depth: Int64 = 1
            i += 2
            while (i < n && depth > 0) {
                if (bytes[i] == b'\n') {
                    line++
                    i++
                } else if (bytes[i] == b'/' && i + 1 < n && bytes[i + 1] == b'*') {
                    depth++
                    i += 2
                } else if (bytes[i] == b'*' && i + 1 < n && bytes[i + 1] == b'/') {
                    depth--
                    i += 2
                } else {
                    i++
                }
            }
            continue
        }
        // Raw string literal #"..."# or #'...'#
        if (c == b'#') {
            var hashes: Int64 = 0
            var j = i
            while (j < n && bytes[j] == b'#') { hashes++; j++ }
            if (j < n && (bytes[j] == b'"' || bytes[j] == b'\'')) {
                let quoteChar = bytes[j]
                i = j + 1
                while (i < n) {
                    if (bytes[i] == b'\n') {
                        line++
                        i++
                    } else if (bytes[i] == quoteChar) {
                        var close = 0
                        var k = i + 1
                        while (k < n && close < hashes && bytes[k] == b'#') { close++; k++ }
                        if (close == hashes) {
                            i = k
                            break
                        }
                        i++
                    } else {
                        i++
                    }
                }
                continue
            }
            i++
            continue
        }
        // Multiline or single-line string/char literal
        if (c == b'"' || c == b'\'') {
            let quoteChar = c
            if (i + 2 < n && bytes[i + 1] == quoteChar && bytes[i + 2] == quoteChar) {
                i += 3
                while (i < n) {
                    if (bytes[i] == b'\n') {
                        line++
                        i++
                    } else if (bytes[i] == b'\\' && i + 1 < n) {
                        if (bytes[i + 1] == b'\n') { line++ }
                        i += 2
                    } else if (bytes[i] == quoteChar && i + 2 < n && bytes[i + 1] == quoteChar && bytes[i + 2] == quoteChar) {
                        i += 3
                        break
                    } else {
                        i++
                    }
                }
            } else {
                i++
                while (i < n) {
                    if (bytes[i] == b'\n') {
                        line++
                        i++
                        break
                    }
                    if (bytes[i] == b'\\' && i + 1 < n) {
                        if (bytes[i + 1] == b'\n') { line++ }
                        i += 2
                        continue
                    }
                    if (bytes[i] == quoteChar) {
                        i++
                        break
                    }
                    i++
                }
            }
            continue
        }
        // Raw identifier `ident`
        if (c == b'`') {
            let start = i + 1
            i++
            while (i < n && bytes[i] != b'`' && bytes[i] != b'\n') { i++ }
            let text = String.fromUtf8(bytes[start..i])
            if (i < n && bytes[i] == b'`') { i++ }
            tokens.add(ScanToken(Ident, text, line, start - 1))
            continue
        }
        // Identifier or keyword
        if (isIdentStart(c)) {
            let start = i
            i++
            while (i < n && isIdentContinue(bytes[i])) { i++ }
            let text = String.fromUtf8(bytes[start..i])
            tokens.add(ScanToken(Ident, text, line, start))
            continue
        }
        // Two-character operators relevant to imports / CC / declarations
        if (i + 1 < n) {
            let d = bytes[i + 1]
            if (c == b'&' && d == b'&') {
                tokens.add(ScanToken(Symbol, "&&", line, i))
                i += 2
                continue
            }
            if (c == b'|' && d == b'|') {
                tokens.add(ScanToken(Symbol, "||", line, i))
                i += 2
                continue
            }
            if (c == b':' && d == b':') {
                tokens.add(ScanToken(Symbol, "::", line, i))
                i += 2
                continue
            }
            if (c == b'<' && d == b':') {
                tokens.add(ScanToken(Symbol, "<:", line, i))
                i += 2
                continue
            }
        }
        // Single-character punctuation
        match (c) {
            case b'{' | b'}' | b'(' | b')' | b'[' | b']' | b'.' | b',' | b';' | b':' | b'*' | b'=' | b'@' | b'<' | b'>' =>
                tokens.add(ScanToken(Symbol, String.fromUtf8([c]), line, i))
            case _ => ()
        }
        i++
    }
    return tokens
}

private func tokIs(tok: ScanToken, text: String): Bool {
    return tok.text == text
}

private func tokIsIdent(tok: ScanToken): Bool {
    return match (tok.kind) {
        case Ident => true
        case _ => false
    }
}

private func tokIsNewline(tok: ScanToken): Bool {
    return match (tok.kind) {
        case Newline => true
        case _ => false
    }
}

private func isVisibilityKeyword(text: String): Bool {
    return text == "public" || text == "protected" || text == "internal" || text == "private"
}

private func isDeclModifier(text: String): Bool {
    return isVisibilityKeyword(text) || text == "open" || text == "abstract" || text == "sealed" ||
        text == "static" || text == "const" || text == "foreign" || text == "unsafe" ||
        text == "mut" || text == "override" || text == "redef" || text == "operator" ||
        text == "macro" || text == "exclave"
}

private func isDeclKeyword(text: String): Bool {
    return text == "func" || text == "class" || text == "struct" || text == "interface" ||
        text == "enum" || text == "extend" || text == "type" || text == "let" ||
        text == "var" || text == "const" || text == "main" || text == "macro"
}

private func isCcDecisionToken(tok: ScanToken): Bool {
    let t = tok.text
    return t == "if" || t == "while" || t == "for" || t == "case" || t == "catch" || t == "&&" || t == "||"
}

func skipBalanced(tokens: ArrayList<ScanToken>, start: Int64, openSym: String, closeSym: String): Int64 {
    let n = tokens.size
    if (start >= n || !tokIs(tokens[start], openSym)) { return start }
    var depth: Int64 = 1
    var i = start + 1
    while (i < n && depth > 0) {
        if (tokIs(tokens[i], openSym)) { depth++ }
        else if (tokIs(tokens[i], closeSym)) { depth-- }
        i++
    }
    return i
}

private func parsePackagePath(tokens: ArrayList<ScanToken>, start: Int64): (String, Int64) {
    let n = tokens.size
    var i = start
    var path = ""
    while (i < n) {
        if (tokIsNewline(tokens[i]) || tokIs(tokens[i], ";")) { break }
        if (tokIsIdent(tokens[i]) || tokIs(tokens[i], ".") || tokIs(tokens[i], "::")) {
            path += tokens[i].text
            i++
        } else {
            break
        }
    }
    return (path, i)
}

private func parseImportStatement(tokens: ArrayList<ScanToken>, start: Int64, imports: ArrayList<String>): Int64 {
    let n = tokens.size
    var i = start
    var prefix = ""
    while (i < n) {
        if (tokIsNewline(tokens[i]) || tokIs(tokens[i], ";")) {
            if (!prefix.isEmpty()) { imports.add(prefix) }
            return i + 1
        }
        if (tokIs(tokens[i], "as")) {
            if (!prefix.isEmpty()) { imports.add(prefix) }
            while (i < n && !tokIsNewline(tokens[i]) && !tokIs(tokens[i], ";")) { i++ }
            return i
        }
        if (tokIs(tokens[i], "{")) {
            // Grouped import: import a.b.{X, Y as Z, sub.W}
            i++
            var item = ""
            while (i < n && !tokIs(tokens[i], "}")) {
                if (tokIs(tokens[i], ",")) {
                    if (!item.isEmpty()) {
                        let full = if (prefix.endsWith(".") || prefix.isEmpty()) { prefix + item } else { prefix + "." + item }
                        imports.add(full)
                        item = ""
                    }
                    i++
                } else if (tokIs(tokens[i], "as")) {
                    if (!item.isEmpty()) {
                        let full = if (prefix.endsWith(".") || prefix.isEmpty()) { prefix + item } else { prefix + "." + item }
                        imports.add(full)
                        item = ""
                    }
                    while (i < n && !tokIs(tokens[i], ",") && !tokIs(tokens[i], "}")) { i++ }
                } else if (tokIsIdent(tokens[i]) || tokIs(tokens[i], ".") || tokIs(tokens[i], "*") || tokIs(tokens[i], "::")) {
                    item += tokens[i].text
                    i++
                } else {
                    i++
                }
            }
            if (!item.isEmpty()) {
                let full = if (prefix.endsWith(".") || prefix.isEmpty()) { prefix + item } else { prefix + "." + item }
                imports.add(full)
            }
            if (i < n && tokIs(tokens[i], "}")) { i++ }
            return i
        }
        if (tokIsIdent(tokens[i]) || tokIs(tokens[i], ".") || tokIs(tokens[i], "*") || tokIs(tokens[i], "::")) {
            prefix += tokens[i].text
            i++
        } else {
            break
        }
    }
    if (!prefix.isEmpty()) { imports.add(prefix) }
    return i
}

public func scanCangjieSource(relFile: String, defaultPkg: String, content: String): ScannedFile {
    return scanFile(relFile, defaultPkg, content, None)
}

func scanFile(relFile: String, defaultPkg: String, content: String, query: ?SymbolQuery): ScannedFile {
    let tokens = tokenizeCangjieSource(content)
    return scanDeclarations(relFile, defaultPkg, content, tokens, 0, tokens.size, "", query)
}

private func scanDeclarations(relFile: String, defaultPkg: String, content: String, tokens: ArrayList<ScanToken>,
    start: Int64, n: Int64, owner: String, query: ?SymbolQuery): ScannedFile {
    let totalLines = if (owner.isEmpty()) { countLines(content) } else { 0 }
    var pkg = defaultPkg
    let imports = ArrayList<String>()
    let symbols = ArrayList<MapSymbol>()

    var i = start
    var declStart = start
    var visibility = "internal"
    var hasConst = false
    var declStartLine: Int64 = 0

    while (i < n) {
        let tok = tokens[i]
        if (tokIsNewline(tok) || tokIs(tok, ";")) {
            i++
            continue
        }
        // Skip leading annotations / macros like @Test, @Derive[Eq], @When[os == "Linux"]
        if (tokIs(tok, "@")) {
            i++
            if (i < n && tokIsIdent(tokens[i])) { i++ }
            while (i + 1 < n && tokIs(tokens[i], ".") && tokIsIdent(tokens[i + 1])) { i += 2 }
            if (i < n && tokIs(tokens[i], "[")) { i = skipBalanced(tokens, i, "[", "]") }
            if (i < n && tokIs(tokens[i], "(")) { i = skipBalanced(tokens, i, "(", ")") }
            continue
        }
        // Handle package declaration
        if (tokIs(tok, "package")) {
            let (pkgPath, nextIdx) = parsePackagePath(tokens, i + 1)
            if (!pkgPath.isEmpty()) { pkg = pkgPath }
            visibility = "internal"
            hasConst = false
            declStartLine = 0
            i = nextIdx
            continue
        }
        // Handle import declaration
        if (tokIs(tok, "import")) {
            i = parseImportStatement(tokens, i + 1, imports)
            visibility = "internal"
            hasConst = false
            declStartLine = 0
            continue
        }
        // Handle `foreign { ... }` blocks by stepping into their declarations
        if (tokIs(tok, "foreign")) {
            var next = i + 1
            while (next < n && tokIsNewline(tokens[next])) { next++ }
            if (next < n && tokIs(tokens[next], "{")) {
                i = skipBalanced(tokens, next, "{", "}")
                visibility = "internal"
                hasConst = false
                declStartLine = 0
                continue
            }
        }
        // Collect modifiers preceding a top-level declaration
        if (isDeclModifier(tok.text) && !(tok.text == "const" && i + 1 < n && tokIsIdent(tokens[i + 1]) && !isDeclKeyword(tokens[i + 1].text) && !isDeclModifier(tokens[i + 1].text)) &&
            !(tok.text == "macro" && i + 1 < n && !tokIs(tokens[i + 1], "package") && tokIsIdent(tokens[i + 1]) && !isDeclKeyword(tokens[i + 1].text))) {
            if (declStartLine == 0) { declStartLine = tok.line; declStart = i }
            if (isVisibilityKeyword(tok.text)) { visibility = tok.text }
            if (tok.text == "const") { hasConst = true }
            i++
            continue
        }
        if (isDeclKeyword(tok.text)) {
            if (declStartLine == 0) { declStart = i }
            var headerEnd = n
            var bodyStart = n
            let startLine = if (declStartLine > 0) { declStartLine } else { tok.line }
            let kind = if (tok.text == "const" || (hasConst && (tok.text == "let" || tok.text == "var"))) {
                "const"
            } else {
                tok.text
            }
            var name = ""
            var cursor = i + 1
            if (kind == "main") {
                name = "main"
            } else if (kind == "extend") {
                // Skip optional generic parameters: extend<T> TypeName
                if (cursor < n && tokIs(tokens[cursor], "<")) {
                    cursor = skipBalanced(tokens, cursor, "<", ">")
                }
                while (cursor < n && tokIsNewline(tokens[cursor])) { cursor++ }
                if (cursor < n && tokIsIdent(tokens[cursor])) {
                    name = tokens[cursor].text
                    cursor++
                }
            } else if (kind == "let" || kind == "var" || kind == "const") {
                while (cursor < n && tokIsNewline(tokens[cursor])) { cursor++ }
                if (cursor < n && tokIsIdent(tokens[cursor])) {
                    name = tokens[cursor].text
                    cursor++
                } else if (cursor < n && tokIs(tokens[cursor], "(")) {
                    // Destructuring let (a, b) = ...
                    name = "(pattern)"
                    cursor = skipBalanced(tokens, cursor, "(", ")")
                }
            } else {
                while (cursor < n && tokIsNewline(tokens[cursor])) { cursor++ }
                if (cursor < n && tokIsIdent(tokens[cursor])) {
                    name = tokens[cursor].text
                    cursor++
                }
            }

            // Scan to the end of the declaration body and count CC decision points.
            var endLine = startLine
            var cc: Int64 = 1
            if (kind == "func" || kind == "main" || kind == "macro" || kind == "class" ||
                kind == "struct" || kind == "interface" || kind == "enum" || kind == "extend") {
                var parenDepth: Int64 = 0
                var bracketDepth: Int64 = 0
                var foundBody = false
                while (cursor < n) {
                    let cur = tokens[cursor]
                    if (tokIs(cur, "(")) { parenDepth++; cursor++; continue }
                    if (tokIs(cur, ")")) { if (parenDepth > 0) { parenDepth-- }; cursor++; continue }
                    if (tokIs(cur, "[")) { bracketDepth++; cursor++; continue }
                    if (tokIs(cur, "]")) { if (bracketDepth > 0) { bracketDepth-- }; cursor++; continue }
                    if (parenDepth == 0 && bracketDepth == 0 && tokIs(cur, "{")) {
                        foundBody = true
                        headerEnd = cursor
                        bodyStart = cursor + 1
                        var braceDepth: Int64 = 1
                        endLine = cur.line
                        cursor++
                        while (cursor < n && braceDepth > 0) {
                            let bt = tokens[cursor]
                            if (tokIs(bt, "{")) { braceDepth++ }
                            else if (tokIs(bt, "}")) { braceDepth--; endLine = bt.line }
                            else if (isCcDecisionToken(bt)) { cc++ }
                            cursor++
                        }
                        break
                    }
                    // Foreign or abstract declarations without a body terminate on newline or ';'
                    if (parenDepth == 0 && bracketDepth == 0 && (tokIsNewline(cur) || tokIs(cur, ";"))) {
                        // Look ahead across newlines to see if '{' opens on the next line
                        var look = cursor
                        while (look < n && tokIsNewline(tokens[look])) { look++ }
                        if (look < n && tokIs(tokens[look], "{")) {
                            cursor = look
                            continue
                        }
                        headerEnd = cursor
                        endLine = cur.line
                        cursor++
                        break
                    }
                    if (!tokIsNewline(cur)) { endLine = cur.line }
                    cursor++
                }
                if (!foundBody && endLine < startLine) { endLine = startLine }
            } else {
                // type / let / var / const: consume until statement terminator at depth 0
                var braceDepth: Int64 = 0
                var parenDepth: Int64 = 0
                var bracketDepth: Int64 = 0
                while (cursor < n) {
                    let cur = tokens[cursor]
                    if (tokIs(cur, "=") && bodyStart == n && kind != "type") {
                        headerEnd = cursor
                        bodyStart = cursor + 1
                    }
                    if (tokIs(cur, "{")) { braceDepth++ }
                    else if (tokIs(cur, "}")) { if (braceDepth > 0) { braceDepth-- } }
                    else if (tokIs(cur, "(")) { parenDepth++ }
                    else if (tokIs(cur, ")")) { if (parenDepth > 0) { parenDepth-- } }
                    else if (tokIs(cur, "[")) { bracketDepth++ }
                    else if (tokIs(cur, "]")) { if (bracketDepth > 0) { bracketDepth-- } }
                    else if (isCcDecisionToken(cur)) { cc++ }
                    if (braceDepth == 0 && parenDepth == 0 && bracketDepth == 0 &&
                        (tokIsNewline(cur) || tokIs(cur, ";"))) {
                        if (headerEnd == n) { headerEnd = cursor }
                        cursor++
                        break
                    }
                    if (!tokIsNewline(cur)) { endLine = cur.line }
                    cursor++
                }
            }

            if (!name.isEmpty()) {
                let symbol = MapSymbol(relFile, pkg, kind, name, visibility, startLine, endLine, cc)
                symbols.add(symbol)
                if (let Some(search) <- query) {
                    let endOffset = if (headerEnd < tokens.size) { tokens[headerEnd].offset } else { content.size }
                    search.definition(symbol, owner, content, tokens[declStart].offset, endOffset)
                    if (bodyStart < cursor) {
                        if (kind == "class" || kind == "struct" || kind == "interface" ||
                            kind == "enum" || kind == "extend") {
                            // Keep map's top-level symbol counts stable. Show also indexes members.
                            scanDeclarations(relFile, pkg, content, tokens, bodyStart, cursor - 1, memberName(owner, name), query)
                        } else {
                            search.calls(symbol, owner, tokens, bodyStart, cursor)
                        }
                    }
                }
            }
            visibility = "internal"
            hasConst = false
            declStartLine = 0
            i = cursor
            continue
        }

        // Skip any unexpected top-level block cleanly
        if (tokIs(tok, "{")) {
            i = skipBalanced(tokens, i, "{", "}")
        } else {
            i++
        }
        visibility = "internal"
        hasConst = false
        declStartLine = 0
    }

    return ScannedFile(relFile, pkg, totalLines, imports, symbols)
}

// Iterative Tarjan strongly connected components algorithm.
// Returns every cycle (SCC with size >= 2, or self-loop u -> u) with
// deterministically sorted member names and cycle ordering.
public func findTarjanCycles(nodes: Array<String>, adj: HashMap<String, ArrayList<String>>): ArrayList<ArrayList<String>> {
    let sortedNodes = ArrayList<String>(nodes)
    sort(sortedNodes, by: cmpStr, stable: true)
    let n = sortedNodes.size
    let nodeId = HashMap<String, Int64>()
    for (idx in 0..n) { nodeId[sortedNodes[idx]] = idx }

    let neighbors = Array<Array<Int64>>(n, { u =>
        let list = ArrayList<Int64>()
        let seen = HashSet<Int64>()
        if (let Some(raw) <- adj.get(sortedNodes[u])) {
            let sortedDst = ArrayList<String>(raw)
            sort(sortedDst, by: cmpStr, stable: true)
            for (dst in sortedDst) {
                if (let Some(v) <- nodeId.get(dst)) {
                    if (!seen.contains(v)) {
                        seen.add(v)
                        list.add(v)
                    }
                }
            }
        }
        list.toArray()
    })

    let index = Array<Int64>(n, repeat: -1)
    let low = Array<Int64>(n, repeat: 0)
    let onStack = Array<Bool>(n, repeat: false)
    let tarjanStack = ArrayList<Int64>()
    let cycles = ArrayList<ArrayList<String>>()
    var nextIndex: Int64 = 0

    // Call stack frames: (node, nextNeighborIndex)
    let dfsNode = ArrayList<Int64>()
    let dfsEdge = ArrayList<Int64>()

    for (start in 0..n) {
        if (index[start] != -1) { continue }
        index[start] = nextIndex
        low[start] = nextIndex
        nextIndex++
        tarjanStack.add(start)
        onStack[start] = true
        dfsNode.add(start)
        dfsEdge.add(0)

        while (!dfsNode.isEmpty()) {
            let top = dfsNode.size - 1
            let u = dfsNode[top]
            let ei = dfsEdge[top]
            if (ei < neighbors[u].size) {
                let w = neighbors[u][ei]
                dfsEdge[top] = ei + 1
                if (index[w] == -1) {
                    index[w] = nextIndex
                    low[w] = nextIndex
                    nextIndex++
                    tarjanStack.add(w)
                    onStack[w] = true
                    dfsNode.add(w)
                    dfsEdge.add(0)
                } else if (onStack[w]) {
                    if (index[w] < low[u]) { low[u] = index[w] }
                }
            } else {
                dfsNode.remove(at: top)
                dfsEdge.remove(at: top)
                if (!dfsNode.isEmpty()) {
                    let parent = dfsNode[dfsNode.size - 1]
                    if (low[u] < low[parent]) { low[parent] = low[u] }
                }
                if (low[u] == index[u]) {
                    let members = ArrayList<String>()
                    var selfLoop = false
                    while (true) {
                        let w = tarjanStack.remove(at: tarjanStack.size - 1)
                        onStack[w] = false
                        members.add(sortedNodes[w])
                        if (w == u) { break }
                    }
                    if (members.size == 1) {
                        for (w in neighbors[u]) {
                            if (w == u) { selfLoop = true; break }
                        }
                    }
                    if (members.size >= 2 || selfLoop) {
                        sort(members, by: cmpStr, stable: true)
                        cycles.add(members)
                    }
                }
            }
        }
    }

    sort(cycles, by: { a: ArrayList<String>, b: ArrayList<String> =>
        String.join(a.toArray(), delimiter: "\t").compare(String.join(b.toArray(), delimiter: "\t"))
    }, stable: true)
    return cycles
}

private func normalizeUnixPath(path: String): String {
    var clean = path.replace("\\", "/")
    while (clean.contains("//")) { clean = clean.replace("//", "/") }
    while (clean.endsWith("/") && clean.size > 1) { clean = clean[..clean.size - 1] }
    return clean
}

private func relativeToRoot(rootCanon: String, fullPath: String): String {
    let root = normalizeUnixPath(rootCanon)
    let full = normalizeUnixPath(fullPath)
    let prefix = if (root.endsWith("/")) { root } else { root + "/" }
    if (full.startsWith(prefix)) { return full[prefix.size..] }
    return full
}

private func collectCjFilesUnder(dir: String, moduleName: String, srcRoot: String, noTests: Bool,
    out: ArrayList<(String, String)>): Unit {
    if (!directoryExists(dir)) { return }
    let entries = ArrayList<FileInfo>()
    try {
        for (entry in Directory.readFrom(dir)) { entries.add(entry) }
    } catch (_: Exception) {
        return
    }
    sort(entries, by: { a: FileInfo, b: FileInfo => a.name.compare(b.name) }, stable: true)
    for (entry in entries) {
        if (entry.isSymbolicLink()) { continue }
        let name = entry.name
        if (name == "target" || name == ".git" || name == "build-script-cache" || name == "node_modules") {
            continue
        }
        let child = Path(dir).join(name).toString()
        if (entry.isDirectory()) {
            collectCjFilesUnder(child, moduleName, srcRoot, noTests, out)
        } else if (entry.isRegular() && name.endsWith(".cj")) {
            if (noTests && name.endsWith("_test.cj")) { continue }
            let relFromSrc = relativeToRoot(srcRoot, child)
            let dirPart = if (let Some(slash) <- relFromSrc.lastIndexOf("/")) {
                relFromSrc[..slash]
            } else {
                ""
            }
            let inferredPkg = if (dirPart.isEmpty()) {
                moduleName
            } else {
                moduleName + "." + dirPart.replace("/", ".")
            }
            out.add((child, inferredPkg))
        }
    }
}

private func discoverModuleRoots(rootPath: String, tomlInfo: TomlInfo): (String, ArrayList<(String, String, String)>) {
    // Returns (workspaceName, list of (moduleName, organization, srcDir))
    let roots = ArrayList<(String, String, String)>()
    let visited = HashSet<String>()
    let queue = ArrayList<String>()

    let workspaceName = if (tomlInfo.isWorkSpaceConfig) {
        let base = Path(getCanonicalPath(rootPath)).fileName
        if (base.isEmpty()) { WORKSPACE_NAME } else { base }
    } else {
        tomlInfo.pkg.name
    }

    let addModuleDir = { modDir: String =>
        if (!directoryExists(modDir)) { return }
        let canon = getCanonicalPath(modDir)
        if (visited.contains(canon)) { return }
        visited.add(canon)
        queue.add(canon)
    }

    if (tomlInfo.isWorkSpaceConfig) {
        for (member in tomlInfo.workspace.members) {
            let memberPath = getPath(rootPath, member)
            if (directoryExists(memberPath)) {
                addModuleDir(memberPath)
            }
        }
    } else {
        addModuleDir(rootPath)
    }

    var qi: Int64 = 0
    while (qi < queue.size) {
        let modDir = queue[qi]
        qi++
        let modToml = loadModuleFile(modDir) ?? continue
        if (!modToml.isPkgConfig) { continue }
        let modName = modToml.pkg.name
        let srcRel = if (modToml.pkg.srcDir.value.isEmpty()) { DIR_SRC } else { modToml.pkg.srcDir.value }
        let srcAbs = getCanonicalPath(getPath(modDir, srcRel))
        roots.add((modName, modToml.pkg.organization, srcAbs))
        // Follow local path dependencies so multi-module local graphs are complete.
        for ((_, depInfo) in modToml.dependencies) {
            if (let Some(depRelPath) <- depInfo.path) {
                let depAbs = getPath(modDir, depRelPath)
                if (directoryExists(depAbs) && fileExists(Path(depAbs).join(CONFIG_FILE_NAME).toString())) {
                    addModuleDir(depAbs)
                }
            }
        }
    }

    return (workspaceName, roots)
}

private func resolveImportedPackage(rawImport: String, importTargets: HashMap<String, String>): ?String {
    var candidate = rawImport
    if (candidate.endsWith(".*")) {
        candidate = candidate[..candidate.size - 2]
    }
    if (candidate.endsWith(".")) {
        candidate = candidate[..candidate.size - 1]
    }
    // Check longest dotted prefix against known workspace packages.
    var cur = candidate
    while (!cur.isEmpty()) {
        if (let Some(pkg) <- importTargets.get(cur)) { return Some(pkg) }
        if (let Some(dot) <- cur.lastIndexOf(".")) {
            cur = cur[..dot]
        } else {
            break
        }
    }
    return None
}

private func matchesPkgFilter(pkg: String, filter: String): Bool {
    if (filter.isEmpty()) { return true }
    return pkg == filter || pkg.startsWith(filter + ".")
}

func scanWorkspace(config: MapConfig, importTargets: HashMap<String, String>, query: ?SymbolQuery): ?MapReport {
    let tomlInfo: TomlInfo = loadModuleFile(config.rootDir) ?? return None
    let rootCanon = getCanonicalPath(config.rootDir)
    let (workspaceName, moduleRoots) = discoverModuleRoots(rootCanon, tomlInfo)
    let report = MapReport(workspaceName)

    let scannedFiles = report.files
    let seenFiles = HashSet<String>()
    for ((modName, organization, srcAbs) in moduleRoots) {
        let cjFiles = ArrayList<(String, String)>()
        collectCjFilesUnder(srcAbs, modName, srcAbs, config.noTests, cjFiles)
        for ((absFile, defaultPkg) in cjFiles) {
            let canonFile = getCanonicalPath(absFile)
            if (seenFiles.contains(canonFile)) { continue }
            seenFiles.add(canonFile)
            let content = try {
                String.fromUtf8(File.readFrom(canonFile))
            } catch (_: Exception) {
                continue
            }
            let relFile = relativeToRoot(rootCanon, canonFile)
            let sf = scanFile(relFile, defaultPkg, content, query)
            if (!matchesPkgFilter(sf.pkg, config.filterPkg)) { continue }
            scannedFiles.add(sf)
            // Only the owning module can give an unqualified package an org:: alias.
            if (!organization.isEmpty() && !sf.pkg.contains("::")) {
                importTargets["${organization}::${sf.pkg}"] = sf.pkg
            }
        }
    }

    sort(scannedFiles, by: { a: ScannedFile, b: ScannedFile => a.file.compare(b.file) }, stable: true)

    return report
}

public func buildMapReport(config: MapConfig): ?MapReport {
    let importTargets = HashMap<String, String>()
    let report = scanWorkspace(config, importTargets, None) ?? return None
    let scannedFiles = report.files
    // First pass: register all discovered packages.
    let pkgMap = HashMap<String, MapPackageSummary>()
    for (sf in scannedFiles) {
        importTargets[sf.pkg] = sf.pkg
        let summary = if (let Some(existing) <- pkgMap.get(sf.pkg)) {
            existing
        } else {
            let created = MapPackageSummary(sf.pkg)
            pkgMap[sf.pkg] = created
            created
        }
        summary.files++
        summary.lines += sf.lines
        report.totalFiles++
        report.totalLines += sf.lines
        for (sym in sf.symbols) {
            report.symbols.add(sym)
            summary.symbols++
            if (sym.visibility == "public") { summary.publicSymbols++ }
            if (sym.cc > summary.maxCc) {
                summary.maxCc = sym.cc
                summary.maxCcSymbol = sym.name
            }
        }
    }

    // Second pass: resolve package-to-package dependency edges.
    let edgeCounts = HashMap<String, Int64>()
    let adj = HashMap<String, ArrayList<String>>()
    let fanInSets = HashMap<String, HashSet<String>>()
    let fanOutSets = HashMap<String, HashSet<String>>()
    for (pkgName in pkgMap.keys()) {
        adj[pkgName] = ArrayList<String>()
        fanInSets[pkgName] = HashSet<String>()
        fanOutSets[pkgName] = HashSet<String>()
    }

    for (sf in scannedFiles) {
        let fileTargets = HashSet<String>()
        for (imp in sf.imports) {
            if (let Some(targetPkg) <- resolveImportedPackage(imp, importTargets)) {
                if (targetPkg != sf.pkg) {
                    let edgeKey = "${sf.pkg}\t${targetPkg}"
                    edgeCounts[edgeKey] = (edgeCounts.get(edgeKey) ?? 0) + 1
                    if (!fileTargets.contains(targetPkg)) {
                        fileTargets.add(targetPkg)
                        adj[sf.pkg].add(targetPkg)
                        fanOutSets[sf.pkg].add(targetPkg)
                        fanInSets[targetPkg].add(sf.pkg)
                    }
                }
            }
        }
    }

    let pkgNames = ArrayList<String>()
    for (name in pkgMap.keys()) { pkgNames.add(name) }
    sort(pkgNames, by: cmpStr, stable: true)

    for (name in pkgNames) {
        let summary = pkgMap[name]
        summary.fanIn = fanInSets[name].size
        summary.fanOut = fanOutSets[name].size
        report.packages.add(summary)
    }

    let edgeKeys = ArrayList<String>()
    for (k in edgeCounts.keys()) { edgeKeys.add(k) }
    sort(edgeKeys, by: cmpStr, stable: true)
    for (k in edgeKeys) {
        let parts = k.split("\t")
        if (parts.size == 2) {
            report.edges.add(MapEdge(parts[0], parts[1], edgeCounts[k]))
        }
    }

    // Tarjan SCC cycle detection over the workspace package graph.
    let cycles = findTarjanCycles(pkgNames.toArray(), adj)
    report.cycles.add(all: cycles)

    // Hotspot rankings.
    let limit = if (config.limit > 0) { config.limit } else { 10 }

    let bySize = ArrayList<MapSymbol>(report.symbols)
    sort(bySize, by: { a: MapSymbol, b: MapSymbol =>
        if (a.lines != b.lines) { return b.lines.compare(a.lines) }
        if (a.cc != b.cc) { return b.cc.compare(a.cc) }
        let c = a.pkg.compare(b.pkg)
        if (c != Ordering.EQ) { return c }
        return a.name.compare(b.name)
    }, stable: true)
    for (idx in 0..bySize.size) {
        if (idx >= limit) { break }
        report.largestSymbols.add(bySize[idx])
    }

    let byCc = ArrayList<MapSymbol>(report.symbols)
    sort(byCc, by: { a: MapSymbol, b: MapSymbol =>
        if (a.cc != b.cc) { return b.cc.compare(a.cc) }
        if (a.lines != b.lines) { return b.lines.compare(a.lines) }
        let c = a.pkg.compare(b.pkg)
        if (c != Ordering.EQ) { return c }
        return a.name.compare(b.name)
    }, stable: true)
    for (idx in 0..byCc.size) {
        if (idx >= limit) { break }
        report.complexSymbols.add(byCc[idx])
    }

    let byCoupling = ArrayList<MapPackageSummary>(report.packages)
    sort(byCoupling, by: { a: MapPackageSummary, b: MapPackageSummary =>
        let ac = a.fanIn + a.fanOut
        let bc = b.fanIn + b.fanOut
        if (ac != bc) { return bc.compare(ac) }
        if (a.fanIn != b.fanIn) { return b.fanIn.compare(a.fanIn) }
        if (a.lines != b.lines) { return b.lines.compare(a.lines) }
        return a.name.compare(b.name)
    }, stable: true)
    for (idx in 0..byCoupling.size) {
        if (idx >= limit) { break }
        report.coupledPackages.add(byCoupling[idx])
    }

    return Some(report)
}

func mapJsonQuote(text: String): String {
    let out = ArrayList<UInt8>()
    out.add(b'"')
    let hex = "0123456789abcdef".toArray()
    for (c in text.toArray()) {
        if (c == b'"' || c == b'\\') {
            out.add(b'\\')
            out.add(c)
        } else if (c == b'\n') {
            out.add(b'\\'); out.add(b'n')
        } else if (c == b'\r') {
            out.add(b'\\'); out.add(b'r')
        } else if (c == b'\t') {
            out.add(b'\\'); out.add(b't')
        } else if (c < 32) {
            out.add(b'\\'); out.add(b'u'); out.add(b'0'); out.add(b'0')
            out.add(hex[Int64(c / 16)])
            out.add(hex[Int64(c % 16)])
        } else {
            out.add(c)
        }
    }
    out.add(b'"')
    return String.fromUtf8(out.toArray())
}

private func renderSymbolJson(s: MapSymbol): String {
    return "{\"file\":" + mapJsonQuote(s.file) +
        ",\"pkg\":" + mapJsonQuote(s.pkg) +
        ",\"kind\":" + mapJsonQuote(s.kind) +
        ",\"name\":" + mapJsonQuote(s.name) +
        ",\"visibility\":" + mapJsonQuote(s.visibility) +
        ",\"line\":${s.line},\"endLine\":${s.endLine},\"lines\":${s.lines},\"cc\":${s.cc}}"
}

private func renderPackageJson(p: MapPackageSummary): String {
    return "{\"name\":" + mapJsonQuote(p.name) +
        ",\"files\":${p.files},\"lines\":${p.lines},\"symbols\":${p.symbols}" +
        ",\"publicSymbols\":${p.publicSymbols},\"fanIn\":${p.fanIn},\"fanOut\":${p.fanOut}" +
        ",\"maxCc\":${p.maxCc},\"maxCcSymbol\":" + mapJsonQuote(p.maxCcSymbol) + "}"
}

public func renderMapJson(report: MapReport): String {
    let sb = StringBuilder()
    sb.append("{\n")
    sb.append("  \"workspace\": ${mapJsonQuote(report.workspace)},\n")
    sb.append("  \"summary\": {\"packages\":${report.packages.size},\"files\":${report.totalFiles},\"lines\":${report.totalLines},\"symbols\":${report.symbols.size},\"edges\":${report.edges.size},\"cycles\":${report.cycles.size}},\n")

    sb.append("  \"packages\": [")
    for (i in 0..report.packages.size) {
        if (i > 0) { sb.append(",") }
        sb.append("\n    ${renderPackageJson(report.packages[i])}")
    }
    sb.append(if (report.packages.isEmpty()) { "],\n" } else { "\n  ],\n" })

    sb.append("  \"files\": [")
    for (i in 0..report.files.size) {
        if (i > 0) { sb.append(",") }
        let file = report.files[i]
        let imports = file.imports.toArray().map { name => mapJsonQuote(name) }
        sb.append("\n    {\"file\":${mapJsonQuote(file.file)},\"pkg\":${mapJsonQuote(file.pkg)}," +
            "\"lines\":${file.lines},\"symbols\":${file.symbols.size},\"imports\":[" +
            String.join(imports, delimiter: ",") + "]}")
    }
    sb.append(if (report.files.isEmpty()) { "],\n" } else { "\n  ],\n" })

    sb.append("  \"edges\": [")
    for (i in 0..report.edges.size) {
        if (i > 0) { sb.append(",") }
        let e = report.edges[i]
        sb.append("\n    {\"from\":${mapJsonQuote(e.fromPkg)},\"to\":${mapJsonQuote(e.toPkg)},\"count\":${e.count}}")
    }
    sb.append(if (report.edges.isEmpty()) { "],\n" } else { "\n  ],\n" })

    sb.append("  \"cycles\": [")
    for (i in 0..report.cycles.size) {
        if (i > 0) { sb.append(",") }
        sb.append("\n    [")
        for (j in 0..report.cycles[i].size) {
            if (j > 0) { sb.append(",") }
            sb.append(mapJsonQuote(report.cycles[i][j]))
        }
        sb.append("]")
    }
    sb.append(if (report.cycles.isEmpty()) { "],\n" } else { "\n  ],\n" })

    sb.append("  \"symbols\": [")
    for (i in 0..report.symbols.size) {
        if (i > 0) { sb.append(",") }
        sb.append("\n    ${renderSymbolJson(report.symbols[i])}")
    }
    sb.append(if (report.symbols.isEmpty()) { "],\n" } else { "\n  ],\n" })

    sb.append("  \"hotspots\": {\n")
    sb.append("    \"largestSymbols\": [")
    for (i in 0..report.largestSymbols.size) {
        if (i > 0) { sb.append(",") }
        sb.append("\n      ${renderSymbolJson(report.largestSymbols[i])}")
    }
    sb.append(if (report.largestSymbols.isEmpty()) { "],\n" } else { "\n    ],\n" })

    sb.append("    \"complexSymbols\": [")
    for (i in 0..report.complexSymbols.size) {
        if (i > 0) { sb.append(",") }
        sb.append("\n      ${renderSymbolJson(report.complexSymbols[i])}")
    }
    sb.append(if (report.complexSymbols.isEmpty()) { "],\n" } else { "\n    ],\n" })

    sb.append("    \"coupledPackages\": [")
    for (i in 0..report.coupledPackages.size) {
        if (i > 0) { sb.append(",") }
        sb.append("\n      ${renderPackageJson(report.coupledPackages[i])}")
    }
    sb.append(if (report.coupledPackages.isEmpty()) { "]\n" } else { "\n    ]\n" })

    sb.append("  }\n")
    sb.append("}\n")
    return sb.toString()
}

public func renderMapText(report: MapReport, config: MapConfig): String {
    let sb = StringBuilder()
    sb.append("workspace=${report.workspace} packages=${report.packages.size} files=${report.totalFiles} lines=${report.totalLines} symbols=${report.symbols.size} edges=${report.edges.size} cycles=${report.cycles.size}\n")

    if (!report.packages.isEmpty()) {
        sb.append("packages:\n")
        for (p in report.packages) {
            let maxInfo = if (p.maxCcSymbol.isEmpty()) { "" } else { " (${p.maxCcSymbol})" }
            sb.append("  ${p.name} files=${p.files} lines=${p.lines} symbols=${p.symbols} pub=${p.publicSymbols} fan_in=${p.fanIn} fan_out=${p.fanOut} max_cc=${p.maxCc}${maxInfo}\n")
        }
    }

    if (!report.edges.isEmpty()) {
        sb.append("deps:\n")
        for (e in report.edges) {
            sb.append("  ${e.fromPkg} -> ${e.toPkg} (${e.count})\n")
        }
    }

    if (config.showCycles || !report.cycles.isEmpty()) {
        sb.append("cycles:\n")
        if (report.cycles.isEmpty()) {
            sb.append("  none\n")
        } else {
            for (cycle in report.cycles) {
                sb.append("  cycle: ${String.join(cycle.toArray(), delimiter: ", ")}\n")
            }
        }
    }

    if (config.showHotspots) {
        sb.append("hotspots.largest_symbols:\n")
        for (s in report.largestSymbols) {
            sb.append("  ${s.pkg} ${s.visibility} ${s.kind} ${s.name} ${s.file}:${s.line} lines=${s.lines} cc=${s.cc}\n")
        }
        sb.append("hotspots.complex_symbols:\n")
        for (s in report.complexSymbols) {
            sb.append("  ${s.pkg} ${s.visibility} ${s.kind} ${s.name} ${s.file}:${s.line} cc=${s.cc} lines=${s.lines}\n")
        }
        sb.append("hotspots.coupled_packages:\n")
        for (p in report.coupledPackages) {
            sb.append("  ${p.name} fan_in=${p.fanIn} fan_out=${p.fanOut} lines=${p.lines} symbols=${p.symbols}\n")
        }
    }

    if (!report.symbols.isEmpty()) {
        sb.append("symbols:\n")
        var currentFile = ""
        for (s in report.symbols) {
            if (s.file != currentFile) {
                sb.append("  ${s.file} (${s.pkg}):\n")
                currentFile = s.file
            }
            sb.append("    L${s.line} ${s.visibility} ${s.kind} ${s.name} lines=${s.lines} cc=${s.cc}\n")
        }
    }

    return sb.toString()
}

public func doMap(mapConfig: MapConfig): Bool {
    let report = buildMapReport(mapConfig) ?? return false
    if (mapConfig.isJson) {
        print(renderMapJson(report))
    } else {
        print(renderMapText(report, mapConfig))
    }
    return true
}

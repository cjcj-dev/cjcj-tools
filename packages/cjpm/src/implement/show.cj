package cjpm.implement

import cjpm.util.tr
import std.collection.*

func memberName(owner: String, name: String): String {
    if (owner.isEmpty()) { name } else { owner + "." + name }
}

class SymbolHit {
    let symbol: MapSymbol
    let qualified: String
    let line: Int64
    let signature: String

    init(symbol: MapSymbol, owner: String, line: Int64, signature!: String = "") {
        this.symbol = symbol
        qualified = memberName(symbol.pkg, memberName(owner, symbol.name))
        this.line = line
        this.signature = signature
    }

    func json(): String {
        let fields = "{\"name\":" + mapJsonQuote(symbol.name) + ",\"qualified\":" + mapJsonQuote(qualified) +
            ",\"pkg\":" + mapJsonQuote(symbol.pkg) + ",\"kind\":" + mapJsonQuote(symbol.kind) +
            ",\"file\":" + mapJsonQuote(symbol.file) + ",\"line\":${line}"
        if (signature.isEmpty()) { return fields + "}" }
        return fields + ",\"signature\":" + mapJsonQuote(signature) +
            ",\"visibility\":" + mapJsonQuote(symbol.visibility) + ",\"endLine\":${symbol.endLine}}"
    }
}

// Record only matching declarations and call sites while the map scanner
// still has the source text and token offsets for the current file.
class SymbolQuery {
    let name: String
    let simpleName: String
    let includeCallers: Bool
    let definitions = ArrayList<SymbolHit>()
    let callers = ArrayList<SymbolHit>()

    init(name: String, includeCallers: Bool) {
        this.name = name
        simpleName = if (let Some(dot) <- name.lastIndexOf(".")) { name[dot + 1..] } else { name }
        this.includeCallers = includeCallers
    }

    func definition(symbol: MapSymbol, owner: String, content: String, start: Int64, end: Int64): Unit {
        if (symbol.name != simpleName) { return }
        let local = memberName(owner, symbol.name)
        if (name != simpleName && name != local && name != memberName(symbol.pkg, local)) { return }
        definitions.add(SymbolHit(symbol, owner, symbol.line, signature: content[start..end].trimAscii()))
    }

    func calls(symbol: MapSymbol, owner: String, tokens: ArrayList<ScanToken>, start: Int64, end: Int64): Unit {
        if (!includeCallers) { return }
        for (i in start..end) {
            if (tokens[i].text != simpleName || (i > start && tokens[i - 1].text == "func")) { continue }
            var next = i + 1
            if (next < end && tokens[next].text == "<") { next = skipBalanced(tokens, next, "<", ">") }
            if (next < end && tokens[next].text == "(") {
                callers.add(SymbolHit(symbol, owner, tokens[i].line))
            }
        }
    }

    func json(): String {
        let defs = definitions.toArray().map { hit => hit.json() }
        let sites = callers.toArray().map { hit => hit.json() }
        return "{\"symbol\":" + mapJsonQuote(name) + ",\"definitions\":[" + String.join(defs, delimiter: ",") +
            "],\"callers\":[" + String.join(sites, delimiter: ",") + "]}"
    }
}

public func doShow(name: String, sig: Bool, callers: Bool, json: Bool, noTests: Bool): Bool {
    let config = MapConfig()
    config.noTests = noTests
    let query = SymbolQuery(name, callers)
    if (scanWorkspace(config, HashMap<String, String>(), query).isNone()) { return false }
    if (query.definitions.isEmpty()) {
        eprintln(tr("Error: symbol '${name}' not found", "错误：未找到符号 '${name}'"))
        return false
    }
    if (json) {
        println(query.json())
        return true
    }
    for (hit in query.definitions) {
        if (!sig) { print("${hit.symbol.file}:${hit.line} ${hit.qualified}  ") }
        println(hit.signature)
    }
    if (callers) {
        println(tr("Possible callers:", "可能的调用者："))
        for (hit in query.callers) { println("  ${hit.symbol.file}:${hit.line} ${hit.qualified}") }
    }
    return true
}

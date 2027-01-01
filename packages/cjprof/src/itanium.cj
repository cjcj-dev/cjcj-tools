package cjprof

import std.collection.ArrayList

// ELF function names only. Never display a partial decode as a real frame.
func demangleItanium(symbol: String): String {
    if (symbol.size > 4096) { return symbol }
    try {
        return ItaniumName(symbol).functionName()
    } catch (_: IllegalArgumentException) {
        return symbol
    }
}

private class ItaniumName {
    private let text: String
    private var pos: Int64 = 2 // _Z
    private let substitutions = ArrayList<String>()
    private var remaining: Int64 = 16384

    init(text: String) { this.text = text }

    private func reject(): Nothing { throw IllegalArgumentException("unsupported Itanium name") }

    private func peek(): UInt8 {
        if (pos < text.size) { text[pos] } else { 0 }
    }

    private func take(byte: UInt8): Bool {
        if (peek() != byte) { return false }
        pos++
        return true
    }

    // Limit expansion as well as input size: substitutions may reuse a
    // previously expanded template many times in a short symbol.
    private func remember(value: String): String {
        remaining -= value.size
        if (remaining < 0) { reject() }
        substitutions.add(value)
        return value
    }

    private func substitution(): String {
        var index: Int64 = 0
        if (!take(b'_')) {
            while (!take(b'_')) {
                let c = peek()
                if (c >= b'0' && c <= b'9') { index = index * 36 + Int64(c - b'0') }
                else if (c >= b'A' && c <= b'Z') { index = index * 36 + Int64(c - b'A') + 10 }
                else { reject() }
                if (index >= substitutions.size) { reject() }
                pos++
            }
            index++
        }
        if (index >= substitutions.size) { reject() }
        let value = substitutions[index]
        remaining -= value.size
        if (remaining < 0) { reject() }
        return value
    }

    private func identifier(): String {
        if (peek() < b'1' || peek() > b'9') { reject() }
        var length: Int64 = 0
        while (peek() >= b'0' && peek() <= b'9') {
            length = length * 10 + Int64(peek() - b'0')
            pos++
            if (length > text.size - pos) { reject() }
        }
        let start = pos
        for (_ in 0..length) {
            let c = peek()
            if (!(c >= b'a' && c <= b'z' || c >= b'A' && c <= b'Z' ||
                c >= b'0' && c <= b'9' || c == b'_')) { reject() }
            pos++
        }
        return text[start..pos]
    }

    private func member(owner: String): String {
        if (peek() >= b'0' && peek() <= b'9') { return identifier() }
        if (pos + 2 > text.size || text[pos] >= 128 || text[pos + 1] >= 128) { reject() }
        pos += 2
        match (text[pos - 2..pos]) {
            case "C1" | "C2" | "C3" => owner
            case "D0" | "D1" | "D2" => "~" + owner
            case "cl" => "operator()"
            case "ix" => "operator[]"
            case "eq" => "operator=="
            case "aS" => "operator="
            case _ => reject()
        }
    }

    private func qualified(nested: Bool, depth: Int64, isFunction: Bool): String {
        var prefix = ""
        var previous = ""
        if (take(b'S')) {
            if (!take(b't')) { reject() }
            prefix = "std::"
        }
        while (true) {
            let part = if (isFunction && !previous.isEmpty()) { member(previous) } else { identifier() }
            var name = prefix + part
            let template = take(b'I')
            if (template) {
                remember(name)
                let args = ArrayList<String>()
                do { args.add(readType(depth + 1)) } while (!take(b'E'))
                name += "<" + String.join(args.toArray(), delimiter: ", ") + ">"
            }
            if (!nested || take(b'E')) {
                // Function templates encode a return type before the arguments.
                if (isFunction && template) { reject() }
                return name
            }
            prefix = remember(name) + "::"
            previous = part
        }
        reject()
    }

    private func readType(depth: Int64): String {
        if (depth > 32 || pos == text.size) { reject() }
        let code = text[pos]
        pos++
        match (code) {
            case b'v' => "void"
            case b'b' => "bool"
            case b'c' => "char"
            case b'a' => "signed char"
            case b'h' => "unsigned char"
            case b'w' => "wchar_t"
            case b's' => "short"
            case b't' => "unsigned short"
            case b'i' => "int"
            case b'j' => "unsigned int"
            case b'l' => "long"
            case b'm' => "unsigned long"
            case b'x' => "long long"
            case b'y' => "unsigned long long"
            case b'f' => "float"
            case b'd' => "double"
            case b'e' => "long double"
            case b'z' => "..."
            case b'P' => remember(readType(depth + 1) + "*")
            case b'R' => remember(readType(depth + 1) + "&")
            case b'O' => remember(readType(depth + 1) + "&&")
            case b'K' => remember(readType(depth + 1) + " const")
            case b'V' => remember(readType(depth + 1) + " volatile")
            case b'N' => remember(qualified(true, depth, false))
            case b'S' where peek() != b't' => substitution()
            case _ =>
                pos--
                remember(qualified(false, depth, false))
        }
    }

    func functionName(): String {
        let nested = take(b'N')
        let suffix = if (nested && take(b'K')) { " const" } else { "" }
        let name = qualified(nested, 0, true)
        if (take(b'v')) {
            if (pos != text.size) { reject() }
            return name + "()" + suffix
        }
        let args = ArrayList<String>()
        while (pos < text.size) {
            if (peek() == b'v') { reject() }
            args.add(readType(0))
        }
        if (args.isEmpty()) { reject() }
        return name + "(" + String.join(args.toArray(), delimiter: ", ") + ")" + suffix
    }
}

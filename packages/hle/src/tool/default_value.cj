// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package hle.tool

import std.collection.*
import std.ast.*
import std.regex.*

// Map a rune to its hex digit value, or None when it is not [0-9a-fA-F].
private func hexRuneValue(c: Rune): ?UInt32 {
    let u = UInt32(c)
    if (u >= 48 && u <= 57) {
        return u - 48
    }
    if (u >= 97 && u <= 102) {
        return u - 87
    }
    if (u >= 65 && u <= 70) {
        return u - 55
    }
    None
}

// Read exactly `count` hex digits starting at `start`; returns the value and the index of the last digit.
private func readFixedHex(runes: Array<Rune>, start: Int64, count: Int64): ?(UInt32, Int64) {
    if (start + count > runes.size) {
        return None
    }
    var value: UInt32 = 0
    for (k in start..start + count) {
        let digit = hexRuneValue(runes[k]) ?? return None
        value = value * 16 + digit
    }
    Some((value, start + count - 1))
}

// Reject codepoints the compiler lexer refuses (Lexer.cpp IsLegalUnicode): surrogates and anything above
// U+10FFFF.
private func isLegalUnicodeScalar(u: UInt32): Bool {
    u <= 0xD7FF || (u >= 0xE000 && u <= 0x10FFFF)
}

// Parse one complete quoted literal from raw @default comment text. Honors the compiler escape set
// (\" \' \\ \$ \n \r \t \b \f \v \0 and \u{...} with 1-8 hex digits, per Lexer.cpp IsLegalEscape and
// ProcessUnicodeEscape) plus the TS-style \xHH and \uHHHH forms with surrogate pairing; a lone surrogate
// is rejected. Returns the decoded content, or None when the text is not exactly one complete literal
// (unterminated, unsupported escape, or trailing tokens after the closing quote).
private func parseQuotedDefault(runes: Array<Rune>, quoteChar: String): ?String {
    let content = StringBuilder()
    var i = 1 // skip the opening quote
    while (i < runes.size) {
        let cs = runes[i].toString()
        if (cs == quoteChar) {
            if (!onlyBlanksFollow(runes, i)) { return None }
            return content.toString()
        }
        if (cs == "\\") {
            let (text, last) = decodeDefaultEscape(runes, i + 1) ?? return None
            content.append(text)
            i = last
        } else {
            content.append(cs)
        }
        i++
    }
    None // unterminated literal
}

// Check only blanks follow the closing quote at `i` up to the end of the @default value.
private func onlyBlanksFollow(runes: Array<Rune>, i: Int64): Bool {
    for (j in i + 1..runes.size) {
        if (runes[j].toString() != " " && runes[j].toString() != "\t") {
            return false
        }
    }
    true
}

// Decode the escape sequence whose escape character sits at `i` (just after the backslash). Returns the
// decoded text and the index of the last consumed rune, or None for an unsupported escape.
private func decodeDefaultEscape(runes: Array<Rune>, i: Int64): ?(String, Int64) {
    if (i >= runes.size) {
        return None // trailing backslash
    }
    let e = runes[i].toString()
    if (e == "\"" || e == "'" || e == "\\" || e == "$") {
        return Some((e, i))
    }
    match (e) {
        case "n" => Some(("\n", i))
        case "r" => Some(("\r", i))
        case "t" => Some(("\t", i))
        case "b" => Some(("\b", i))
        case "f" => Some(("\f", i))
        case "v" => Some(("\v", i))
        case "0" => Some(("\u{0}", i))
        case "x" =>
            let (v, last) = readFixedHex(runes, i + 1, 2) ?? return None
            Some((Rune(v).toString(), last))
        case "u" => decodeUnicodeEscape(runes, i)
        case _ => None
    }
}

// Decode \u escapes: the Cangjie \u{...} form (1-8 hex digits, Lexer.cpp ProcessUnicodeEscape) or the
// TS-style \uHHHH form with surrogate pairing.
private func decodeUnicodeEscape(runes: Array<Rune>, i: Int64): ?(String, Int64) {
    if (i + 1 < runes.size && runes[i + 1].toString() == "{") {
        return decodeBracedUnicode(runes, i + 2)
    }
    return decodeTsUnicode(runes, i)
}

// Decode \u{...} with 1-8 hex digits; rejects non-scalars (surrogates, > U+10FFFF).
private func decodeBracedUnicode(runes: Array<Rune>, start: Int64): ?(String, Int64) {
    var j = start
    var value: UInt32 = 0
    while (j < runes.size && j - start < 8) {
        let digit = hexRuneValue(runes[j]) ?? break
        value = value * 16 + digit
        j++
    }
    if (j == start || j >= runes.size || runes[j].toString() != "}") {
        return None
    }
    if (!isLegalUnicodeScalar(value)) {
        return None
    }
    Some((Rune(value).toString(), j))
}

// Decode the TS-style \uHHHH form: exactly four hex digits; a high surrogate must be followed immediately
// by \uHHHH forming a low surrogate, and a lone low surrogate is rejected.
private func decodeTsUnicode(runes: Array<Rune>, i: Int64): ?(String, Int64) {
    let (high, last) = readFixedHex(runes, i + 1, 4) ?? return None
    if (isLegalUnicodeScalar(high)) {
        return Some((Rune(high).toString(), last))
    }
    // Only a high surrogate followed immediately by a low surrogate is valid.
    if (high > 0xDBFF || last + 2 >= runes.size ||
        runes[last + 1].toString() != "\\" || runes[last + 2].toString() != "u") {
        return None
    }
    let (low, end) = readFixedHex(runes, last + 3, 4) ?? return None
    if (low < 0xDC00 || low > 0xDFFF) { return None }
    let combined = 0x10000 + ((high - 0xD800) << 10) + (low - 0xDC00)
    Some((Rune(combined).toString(), end))
}

// Number literals accepted by the Cangjie lexer (Lexer.cpp ScanNumber, verified against cjc 1.2.0): integers in
// hex/octal/binary/decimal form with '_' grouping and an optional lowercase i/u width suffix, decimal floats
// (leading dot allowed, e/E exponent with optional '-' sign, f16/f32/f64 suffix only with a fraction or an
// exponent), and hex floats which require a p/P exponent and take no suffix.
private let NUMBER_LITERAL_REGEX: Regex = Regex("^-?(" +
    "0[xX]([0-9a-fA-F][0-9a-fA-F_]*(\\.[0-9a-fA-F][0-9a-fA-F_]*)?|\\.[0-9a-fA-F][0-9a-fA-F_]*)[pP][-]?[0-9][0-9_]*" +
    "|0[xX][0-9a-fA-F][0-9a-fA-F_]*(i(8|16|32|64)|u(8|16|32|64))?" +
    "|0[oO][0-7][0-7_]*(i(8|16|32|64)|u(8|16|32|64))?" +
    "|0[bB][01][01_]*(i(8|16|32|64)|u(8|16|32|64))?" +
    "|(0[_]*|[1-9][0-9_]*)?\\.[0-9][0-9_]*([eE][-]?[0-9][0-9_]*)?(f(16|32|64))?" +
    "|(0[_]*|[1-9][0-9_]*)[eE][-]?[0-9][0-9_]*(f(16|32|64))?" +
    "|(0[_]*|[1-9][0-9_]*)(i(8|16|32|64)|u(8|16|32|64))?)" +
    "$")

// Drop a '+' directly following the exponent marker when a decimal digit follows: decimal e/E and, in hex
// form, p/P (Lexer.cpp ProcessNumberExponentPart accepts no '+' sign). Other '+' positions stay untouched so
// '1e++2', '1e+-2', '1e+_2', '1e+' and '0x1e+2' all remain invalid.
private func dropExponentPlus(bytes: Array<UInt8>): Array<UInt8> {
    let out = ArrayList<UInt8>()
    let hex = bytes.size >= 2 && bytes[0] == b'0' && (bytes[1] == b'x' || bytes[1] == b'X')
    for (k in 0..bytes.size) {
        if (bytes[k] == b'+' && k > 0 && k + 1 < bytes.size && bytes[k + 1].isAsciiNumber()) {
            let prev = bytes[k - 1]
            let exponent = if (hex) { prev == b'p' || prev == b'P' } else { prev == b'e' || prev == b'E' }
            if (exponent) { continue }
        }
        out.add(bytes[k])
    }
    out.toArray()
}

// Strip decimal leading zeros from the integer part when the spelling is non-canonical: everything before the
// first nonzero digit is removed ('001'->'1', '0_1'->'1', '00_10'->'10'), an all-zero integer part collapses
// to a single '0' ('00.5'->'0.5', '00e2'->'0e2'). Hex/octal/binary and leading-dot forms are left untouched.
// Returns None when stripping would re-spell the text as a radix-prefixed literal ('00o17'->'0o17',
// '0_0x10'->'0x10'): the approved normalization covers decimal forms only.
private func stripDecimalLeadingZeros(bytes: Array<UInt8>): ?Array<UInt8> {
    if (bytes.size >= 2 && bytes[0] == 48 && (bytes[1] == 120 || bytes[1] == 88 ||
        bytes[1] == 111 || bytes[1] == 79 || bytes[1] == 98 || bytes[1] == 66)) {
        return bytes // 0x / 0o / 0b prefixes keep their form
    }
    if (bytes[0] == 46) {
        return bytes // leading-dot forms such as '.5' are untouched
    }
    var intEnd = 0
    while (intEnd < bytes.size && ((bytes[intEnd] >= 48 && bytes[intEnd] <= 57) || bytes[intEnd] == 95)) {
        intEnd += 1
    }
    if (intEnd < bytes.size && (bytes[intEnd] == 120 || bytes[intEnd] == 88 || bytes[intEnd] == 111 ||
        bytes[intEnd] == 79 || bytes[intEnd] == 98 || bytes[intEnd] == 66)) {
        return None // a radix prefix after the integer part is not decimal garbage to repair
    }
    var firstNonZero = -1
    for (k in 0..intEnd) {
        if (bytes[k] >= 49 && bytes[k] <= 57) {
            firstNonZero = k
            break
        }
    }
    let out = ArrayList<UInt8>()
    if (firstNonZero == -1) {
        out.add(48) // an all-zero integer part collapses to a single '0'
    } else {
        for (k in firstNonZero..intEnd) {
            out.add(bytes[k])
        }
    }
    for (k in intEnd..bytes.size) {
        out.add(bytes[k])
    }
    Some(out.toArray())
}

// Try to repair non-canonical but recognizable numeric spellings so they satisfy NUMBER_LITERAL_REGEX:
// exponent '+' removal and decimal leading-zero stripping. Returns None when the value is not numeric at all
// or still does not match the canonical grammar after normalization.
private func normalizeNumericLiteral(v: String): ?String {
    if (v.isEmpty()) {
        return None
    }
    var bytes = v.toArray()
    var negBytes: Array<UInt8> = []
    if (bytes[0] == 45) { // leading '-' is kept verbatim; '+' is never accepted
        negBytes = bytes[0..1]
        bytes = bytes[1..]
    }
    if (bytes.isEmpty() || bytes[0] < 48 || bytes[0] > 57) {
        return None // only digit-leading text can be a number ('.' forms are canonical or rejected as-is)
    }
    let fixed = stripDecimalLeadingZeros(dropExponentPlus(bytes)) ?? return None
    let candidate = String.fromUtf8(negBytes.concat(fixed))
    if (!NUMBER_LITERAL_REGEX.matches(candidate)) {
        return None
    }
    candidate
}

// Check whether the 8 bytes starting at `i` spell '@default'.
private func isDefaultTagStart(bytes: Array<UInt8>, i: Int64): Bool {
    bytes[i] == 64 && bytes[i + 1] == 100 && bytes[i + 2] == 101 && bytes[i + 3] == 102 &&
        bytes[i + 4] == 97 && bytes[i + 5] == 117 && bytes[i + 6] == 108 && bytes[i + 7] == 116
}

// Byte predicates for the comment scan: blank (space/tab), line break (LF/CR).
private func isBlankByte(b: UInt8): Bool {
    b == 32 || b == 9
}

private func isBreakByte(b: UInt8): Bool {
    b == 10 || b == 13
}

// Scan state while locating an '@default' tag in raw comment text.
private struct DefaultTagScan {
    var after = -1        // byte index just after a standalone '@default' tag, -1 when none found
    var inBlock = false   // the tag sits inside a block comment: a trailing '*/' on the value line is content
    var inLine = false    // the scan is inside a line comment: '/*' must not open there
}

// Locate the first standalone '@default' tag (the tag must be followed by whitespace or the end of its line,
// so prefixed spellings like '@defaultValue' never match) and record whether it sits inside a block comment.
private func locateDefaultTag(bytes: Array<UInt8>): DefaultTagScan {
    let size = bytes.size
    var st = DefaultTagScan()
    var i = 0
    while (i < size && st.after < 0) {
        if (i + 8 <= size && isDefaultTagStart(bytes, i)) {
            let after = i + 8
            if (after < size && !isBlankByte(bytes[after]) && !isBreakByte(bytes[after])) {
                i += 1 // not a standalone tag, keep scanning
                continue
            }
            st.after = after
            continue
        }
        if (i + 1 < size && bytes[i] == 47) { // '/'
            if (bytes[i + 1] == 42 && !st.inLine) { // '/*' opens a block comment
                st.inBlock = true
                i += 2
                continue
            }
            if (bytes[i + 1] == 47 && !st.inBlock && !st.inLine) { // '//' opens a line comment
                st.inLine = true
                i += 2
                continue
            }
        }
        if (st.inBlock && i + 1 < size && bytes[i] == 42 && bytes[i + 1] == 47) { // '*/' closes a block comment
            st.inBlock = false
            i += 2
            continue
        }
        if (isBreakByte(bytes[i])) {
            st.inLine = false
        }
        i += 1
    }
    st
}

// Check the raw leading-comment text for the first standalone '@default' tag and return the raw value text
// that follows it on the same line: the bytes from the first non-blank after the tag to the end of the line;
// inside a block comment a trailing '*/' is stripped first. Returns None when no tag with a value exists
// (a bare tag yields no default, no warning).
func extractDefaultValueText(comment: String): ?String {
    let bytes = comment.toArray()
    let st = locateDefaultTag(bytes)
    if (st.after < 0) {
        return None
    }
    var end = st.after
    while (end < bytes.size && !isBreakByte(bytes[end])) { end++ }
    var value = comment[st.after..end].trimStart(" \t").trimEnd(" \t")
    if (st.inBlock && value.endsWith("*/")) {
        value = value[..value.size - 2].trimEnd(" \t")
    }
    if (value.isEmpty()) { None } else { Some(value) }
}

// Normalize an @default tag value into a literal that is safe to embed into generated code: booleans, a numeric
// literal accepted by NUMBER_LITERAL_REGEX (non-canonical numeric spellings are normalized first), or a quoted
// string parsed as one complete literal and re-escaped. Anything else (expressions, bare identifiers, null,
// trailing tokens) is rejected to prevent code injection through the default-value splice sites. Returns the
// normalized Cangjie literal, or None when the value is unsafe.
public func safeDefaultValueLiteral(value: String): ?String {
    let v = value.trimStart(" \t").trimEnd(" \t")
    if (v == "true" || v == "false") {
        return v
    }
    if (NUMBER_LITERAL_REGEX.matches(v)) {
        return v
    }
    if (let Some(n) <- normalizeNumericLiteral(v)) {
        return n
    }
    let runes = v.toRuneArray()
    if (runes.size >= 2 && (runes[0].toString() == "\"" || runes[0].toString() == "'")) {
        return parseQuotedDefault(runes, runes[0].toString()).map { content => toCangjieStringLiteral(content) }
    }
    return None
}

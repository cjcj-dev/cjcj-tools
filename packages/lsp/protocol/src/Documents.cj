// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// Licensed under Apache-2.0 with Runtime Library Exception.
package cangjie_lsp_protocol

import std.collection.*

public struct ProtocolPosition {
    public let line: Int64
    public let character: Int64
    public init(line: Int64, character: Int64) {
        if (line < 0 || character < 0) { throw IllegalArgumentException("Negative document position") }
        this.line = line
        this.character = character
    }
}

public struct TextChange {
    public let range: Option<(ProtocolPosition, ProtocolPosition)>
    public let text: String
    public init(text: String, range!: Option<(ProtocolPosition, ProtocolPosition)> = None) {
        this.text = text
        this.range = range
    }
}

// LSP columns are UTF-16 code units; compiler positions are UTF-8 bytes.
// Columns beyond a line clamp to its end and missing lines clamp to EOF.
// Only positions on valid character boundaries round-trip through ProtocolPositionAt.
public func ProtocolOffset(text: String, position: ProtocolPosition): Int64 {
    var offset: Int64 = 0
    var line: Int64 = 0
    while (line < position.line && offset < text.size) {
        if (text[offset] == 13) {
            offset++
            if (offset < text.size && text[offset] == 10) { offset++ }
            line++
        } else if (text[offset] == 10) { offset++; line++ }
        else { offset++ }
    }
    if (line < position.line) { return text.size }
    var units: Int64 = 0
    while (offset < text.size && text[offset] != 10 && text[offset] != 13) {
        if (units == position.character) { return offset }
        // String is valid UTF-8. Only four-byte sequences use a surrogate pair.
        units += if (text[offset] >= 0xf0) { 2 } else { 1 }
        if (units > position.character) { throw IllegalArgumentException("Position splits a UTF-16 surrogate pair") }
        offset++
        while (offset < text.size && (text[offset] & 0xc0) == 0x80) { offset++ }
    }
    return offset
}

public class DocumentSnapshot {
    public let uri: String
    public let version: Int64
    public let text: String
    public init(uri: String, version: Int64, text: String) {
        this.uri = uri; this.version = version; this.text = text
    }
}

public class DocumentStore {
    private let documents = HashMap<String, DocumentSnapshot>()
    public init() {}
    public func Open(uri: String, version: Int64, text: String): DocumentSnapshot {
        let snapshot = DocumentSnapshot(uri, version, text)
        documents[uri] = snapshot
        return snapshot
    }
    public func Find(uri: String): Option<DocumentSnapshot> { return documents.get(uri) }
    public func Get(uri: String): DocumentSnapshot {
        return documents.get(uri).getOrThrow()
    }
    public func Snapshots(): Array<DocumentSnapshot> { return documents.values().toArray() }
    public func Close(uri: String): Unit { documents.remove(uri) }
    public func Change(uri: String, version: Int64, changes: Array<TextChange>): DocumentSnapshot {
        let previous = Get(uri)
        if (version <= previous.version) { throw IllegalArgumentException("Non-increasing document version") }
        var text = previous.text
        // Ordered changes refer to the result of the previous change. Publish
        // only after the whole notification has passed range validation.
        for (change in changes) {
            if (let Some(range) <- change.range) {
                let (start, finish) = range
                // Clamping can map two distinct positions to the same offset.
                if (start.line > finish.line || (start.line == finish.line && start.character > finish.character)) {
                    throw IllegalArgumentException("Reversed document range")
                }
                let begin = ProtocolOffset(text, start)
                let end = ProtocolOffset(text, finish)
                text = text[0..begin] + change.text + text[end..text.size]
            } else { text = change.text }
        }
        return Open(uri, version, text)
    }
}

// Inverse of ProtocolOffset for source ranges returned by the frontend.
public func ProtocolPositionAt(text: String, byteOffset: Int64): ProtocolPosition {
    if (byteOffset < 0 || byteOffset > text.size) { throw IllegalArgumentException("Byte offset outside document") }
    if (byteOffset < text.size && (text[byteOffset] & 0xc0) == 0x80) {
        throw IllegalArgumentException("Byte offset splits UTF-8 character")
    }
    return advancePosition(text, 0, ProtocolPosition(0, 0), byteOffset)
}

private func advancePosition(text: String, start: Int64, position: ProtocolPosition, byteOffset: Int64): ProtocolPosition {
    var offset = start
    var line = position.line
    var units = position.character
    while (offset < byteOffset) {
        let byte = text[offset]
        if (byte == 13) {
            offset++
            if (offset < text.size && text[offset] == 10) {
                if (offset == byteOffset) { throw IllegalArgumentException("Byte offset splits CRLF") }
                offset++
            }
            line++; units = 0
        } else if (byte == 10) { offset++; line++; units = 0 }
        else {
            if ((byte & 0xc0) != 0x80) { units += if (byte >= 0xf0) { 2 } else { 1 } }
            offset++
        }
    }
    return ProtocolPosition(line, units)
}

// Diagnostic spans may begin or end inside a character or CRLF pair; widen them to whole characters.
public func ProtocolRangeCovering(text: String, begin: Int64, end: Int64): (ProtocolPosition, ProtocolPosition) {
    func inside(offset: Int64): Bool {
        offset > 0 && offset < text.size &&
            ((text[offset] & 0xC0) == 0x80 || (text[offset] == 10 && text[offset - 1] == 13))
    }
    var first = min(max(begin, 0), text.size)
    var last = min(max(end, first), text.size)
    while (inside(first)) { first-- }
    while (inside(last)) { last++ }
    let start = ProtocolPositionAt(text, first)
    return (start, advancePosition(text, first, start, last))
}

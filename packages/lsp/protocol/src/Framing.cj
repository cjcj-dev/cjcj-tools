// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// Licensed under Apache-2.0 with Runtime Library Exception.
package cangjie_lsp_protocol

import std.collection.*
import std.convert.*

// The byte framing layer deliberately does not parse JSON or pretend to be a
// semantic server. It accepts fragmented/coalesced stdio reads and emits only
// complete payloads. The existing transport's 2^25 byte body limit is retained.
public class MessageFramer {
    private static const MAX_CONTENT_LENGTH: Int64 = 33554432
    private static const MAX_HEADER_BYTES: Int64 = 65536
    private static const RESYNC_TAIL_BYTES: Int64 = 64
    private static let CONTENT_LENGTH_PREFIX: Array<UInt8> = "content-length:".toArray()
    private var pending = ArrayList<UInt8>()
    private var contentLength: Int64 = -1
    private var discardRemaining: Int64 = 0
    private var resync: Bool = false
    public init() {}

    public func FeedChunk(bytes: Array<UInt8>): Unit {
        if (bytes.isEmpty()) { return }
        if (discardRemaining > 0) {
            if (bytes.size <= discardRemaining) {
                discardRemaining -= bytes.size
                return
            }
            let offset = discardRemaining
            discardRemaining = 0
            pending.add(all: bytes[offset..bytes.size])
            return
        }
        pending.add(all: bytes)
    }

    private func rejectAndResync(message: String): Nothing {
        resync = true
        throw IllegalArgumentException(message)
    }

    private func findResyncHeaderStart(): Int64 {
        let prefixLen = CONTENT_LENGTH_PREFIX.size
        let total = pending.size
        var i: Int64 = 0
        while (i + prefixLen < total) {
            var matched = true
            var k: Int64 = 0
            while (k < prefixLen) {
                if (pending[i + k].toAsciiLowerCase() != CONTENT_LENGTH_PREFIX[k]) {
                    matched = false
                    break
                }
                k++
            }
            if (matched) {
                var j = i + prefixLen
                while (j < total && (pending[j] == 32 || pending[j] == 9)) { j++ }
                let digitsStart = j
                while (j < total && pending[j] >= 48 && pending[j] <= 57) { j++ }
                let digitCount = j - digitsStart
                if (digitCount >= 1 && digitCount <= 18) {
                    while (j < total && (pending[j] == 32 || pending[j] == 9)) { j++ }
                    if (j < total && pending[j] == 13 && j + 1 < total && pending[j + 1] == 10) {
                        return i
                    }
                    if (j < total && pending[j] == 10) {
                        return i
                    }
                }
            }
            i++
        }
        return -1
    }

    public func TryReadMessage(): Option<String> {
        if (discardRemaining > 0) {
            if (pending.size <= discardRemaining) {
                discardRemaining -= pending.size
                pending.clear()
                return None
            }
            let offset = discardRemaining
            discardRemaining = 0
            pending = ArrayList<UInt8>(pending.toArray()[offset..pending.size])
        }
        if (resync) {
            let start = findResyncHeaderStart()
            if (start < 0) {
                if (pending.size > RESYNC_TAIL_BYTES) {
                    pending = ArrayList<UInt8>(pending.toArray()[(pending.size - RESYNC_TAIL_BYTES)..pending.size])
                }
                return None
            }
            if (start > 0) {
                pending = ArrayList<UInt8>(pending.toArray()[start..pending.size])
            }
            resync = false
        }
        if (contentLength < 0) {
            var boundary: Int64 = -1
            var separator: Int64 = 0
            var idx: Int64 = 0
            while (idx + 1 < pending.size) {
                if (pending[idx] == 10 && pending[idx + 1] == 10) { boundary = idx; separator = 2; break }
                if (idx + 3 < pending.size && pending[idx] == 13 && pending[idx + 1] == 10 && pending[idx + 2] == 13 && pending[idx + 3] == 10) {
                    boundary = idx; separator = 4; break
                }
                idx++
            }
            if (boundary < 0) {
                if (pending.size > MAX_HEADER_BYTES) {
                    pending.clear()
                    rejectAndResync("Header too large")
                }
                return None
            }
            let headerBytes = pending.toArray()[0..boundary]
            pending = ArrayList<UInt8>(pending.toArray()[(boundary + separator)..pending.size])
            let header = try {
                String.fromUtf8(headerBytes)
            } catch (_: Exception) {
                rejectAndResync("Invalid frame header encoding")
            }
            var length: Int64 = 0
            var hasLength = false
            for (line in header.split("\n")) {
                let trimmed = line.trimAscii()
                if (trimmed.startsWith("#")) { continue }
                if (trimmed.toAsciiLower().startsWith("content-length:")) {
                    let raw = trimmed[15..trimmed.size].trimAscii()
                    if (raw.isEmpty()) { rejectAndResync("Missing Content-Length") }
                    for (byte in raw.toArray()) {
                        if (byte < 48 || byte > 57) { rejectAndResync("Invalid Content-Length") }
                    }
                    if (raw.size > 18) { rejectAndResync("Invalid Content-Length") }
                    length = Int64.parse(raw)
                    hasLength = true
                }
            }
            if (!hasLength || length <= 0) { rejectAndResync("Invalid Content-Length") }
            if (length > MAX_CONTENT_LENGTH) {
                if (pending.size <= length) {
                    discardRemaining = length - pending.size
                    pending.clear()
                } else {
                    pending = ArrayList<UInt8>(pending.toArray()[length..pending.size])
                }
                throw IllegalArgumentException("Invalid Content-Length")
            }
            contentLength = length
        }
        if (pending.size < contentLength) { return None }
        let body = pending.toArray()[0..contentLength]
        pending = ArrayList<UInt8>(pending.toArray()[contentLength..pending.size])
        contentLength = -1
        return Some(String.fromUtf8(body))
    }

    public func Feed(bytes: Array<UInt8>): Array<String> {
        FeedChunk(bytes)
        let messages = ArrayList<String>()
        while (let Some(message) <- TryReadMessage()) {
            messages.add(message)
        }
        return messages.toArray()
    }

    public func EndOfInput(): Unit {
        if (contentLength >= 0 || discardRemaining > 0 || resync || !pending.isEmpty()) { throw IllegalArgumentException("Truncated protocol frame") }
    }
}

public func EncodeMessage(json: String): Array<UInt8> {
    return ("Content-Length: "+json.size.toString()+"\r\n\r\n"+json).toArray()
}

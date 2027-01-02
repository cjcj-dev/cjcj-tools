// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// Licensed under Apache-2.0 with Runtime Library Exception.
package cangjie_lsp_protocol

import std.unittest.*
import std.unittest.testmacro.*

@Test
func headerNamesIgnoreCase(): Unit {
    for (name in ["Content-Length", "content-length", "CONTENT-LENGTH"]) {
        let framer = MessageFramer()
        framer.FeedChunk("Content-Type: x\r\n${name}: 2\r\n\r\n{}".toArray())
        @Expect(framer.TryReadMessage(), Some("{}"))
    }
}

@Test
func resynchronizesAtLowerCaseHeader(): Unit {
    let framer = MessageFramer()
    framer.FeedChunk("Content-Length: x\r\n\r\njunk content-length: 2\r\n\r\n[]".toArray())
    @ExpectThrows[IllegalArgumentException](framer.TryReadMessage())
    @Expect(framer.TryReadMessage(), Some("[]"))
}

@Test
func positionsRespectUtf8AndLineBoundaries(): Unit {
    let text = "aé中😀\r\nx\ry"
    for ((byte, line, column) in [(0, 0, 0), (1, 0, 1), (3, 0, 2), (6, 0, 3), (10, 0, 5),
        (12, 1, 0), (13, 1, 1), (14, 2, 0), (15, 2, 1)]) {
        let p = ProtocolPositionAt(text, byte)
        @Expect(p.line, line)
        @Expect(p.character, column)
        @Expect(ProtocolOffset(text, p), byte)
    }
    for (byte in [2, 4, 5, 7, 8, 9, 11]) {
        @ExpectThrows[IllegalArgumentException](ProtocolPositionAt(text, byte))
    }
    @ExpectThrows[IllegalArgumentException](ProtocolOffset(text, ProtocolPosition(0, 4)))
}

@Test
func diagnosticRangesCoverWholeCharacters(): Unit {
    let text = "a😀b\r\n中"
    for ((begin, end, first, last) in [(0, 1, (0, 0), (0, 1)), (1, 2, (0, 1), (0, 3)), (3, 3, (0, 1), (0, 3)),
        (5, 7, (0, 3), (1, 0)), (7, 7, (0, 4), (1, 0)), (9, 99, (1, 0), (1, 1)), (11, 11, (1, 1), (1, 1))]) {
        let (start, finish) = ProtocolRangeCovering(text, begin, end)
        @Expect((start.line, start.character) == first && (finish.line, finish.character) == last)
    }
}

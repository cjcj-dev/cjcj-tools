// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.toml

import std.unittest.*
import std.unittest.testmacro.*

@Test
func stripRightHandlesMultibyteText(): Unit {
    @Expect("é".stripRight(" \t\r"), "é")
    @Expect("中文 \t\r".stripRight(" \t\r"), "中文")
    @Expect(" a ".stripRight(" "), " a")
    @Expect(" \t".stripRight(" \t"), "")
}

@Test
func splitUsesRunePositions(): Unit {
    @Expect("é,".split({r => r == r','}), ["é"])
    @Expect("é,中文,,z".split({r => r == r','}), ["é", "中文", "z"])
}

@Test
func escapedNewlineFoldingFollowsTomlRules(): Unit {
    let parser = parse("key = 1")
    for ((input, expected) in [
        // An earlier escape does not cancel the trailing backslash.
        ("\\nx\\\ny", "\\nxy"),
        // Only the escaped newline is removed.
        ("a\\\nb\nc", "ab\nc"),
        // Whitespace-only lines after the backslash belong to the fold.
        ("a \\\n\n  \t\n  b\nc", "a b\nc"),
        ("a\\\n  b\\\n  c\nd", "abc\nd"),
        ("a\\\n  ", "a"),
        // An even run of backslashes keeps the newline.
        ("a\\\\\nb", "a\\\\\nb"),
        ("é\r\nb", "é\nb"),
        ("中\\\né\n", "中é\n")
    ]) {
        @Expect(parser.stripEscapedNewlines(input), expected)
    }
}

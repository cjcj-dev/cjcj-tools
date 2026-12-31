// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.toml

import std.unittest.*
import std.unittest.testmacro.*

@Test
func specialFloatTokensRequireMatchingSuffixes(): Unit {
    for ((value, expected) in [
        ("inf", ITEMTYPE.FLOAT), ("nan", ITEMTYPE.FLOAT),
        ("ian", ITEMTYPE.ERROR), ("nnf", ITEMTYPE.ERROR)
    ]) {
        let lexer = Lexer("x = ${value}".toArray())
        @Assert(lexer.nextItem().typ, ITEMTYPE.KEYSTART)
        @Assert(lexer.nextItem().typ, ITEMTYPE.TEXT)
        @Assert(lexer.nextItem().typ, ITEMTYPE.KEYEND)
        @Expect(lexer.nextItem().typ, expected)
    }
}

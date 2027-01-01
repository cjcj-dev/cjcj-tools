// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjfmt

import std.unittest.*
import std.unittest.testmacro.*

@Test
func nonAsciiOptionLetterIsReported(): Unit {
    for (option in ["-é", "-中文"]) {
        var message = ""
        try {
            parseArguments([option])
        } catch (e: Exception) {
            message = e.message
        }
        @Expect(message, tr("invalid option or option requires an argument: ${option}",
            "选项无效或缺少参数：${option}"))
    }
    @Expect(parseArguments(["-fé.cj"]).input, "é.cj")
}

@Test
func explicitRegionsAreOneBasedAndBounded(): Unit {
    for (region in ["0:1", "0:0", "1:2147483648", "1:999999999999999999999999"]) {
        var rejected = false
        try { parseArguments(["-f", "input.cj", "-l", region]) }
        catch (_: Exception) { rejected = true }
        @Expect(rejected)
    }
    @Expect(parseArguments(["-f", "input.cj", "-l", "1:2147483647"]).first, 1)
}

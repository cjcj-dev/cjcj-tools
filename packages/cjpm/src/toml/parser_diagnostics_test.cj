// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.toml

import cjpm.util.tr
import std.unittest.*
import std.unittest.testmacro.*

private func parseError(input: String): String {
    try {
        parse(input)
        return "accepted"
    } catch (e: ParseException) {
        return e.message
    } catch (e: Exception) {
        return "unexpected exception: " + e.toString()
    }
}

@Test
func literalArraysCannotBecomeTables(): Unit {
    for (value in ["[]", "[1]", "[{x = 1}]"]) {
        for (suffix in ["[a.b]", "a.b = 1", "[[a]]", "[[a.b]]"]) {
            let message = parseError("a = " + value + "\n" + suffix)
            @Expect(message.contains(tr("line 2", "第 2 行")))
            @Expect(message.contains("'a'"))
        }
    }
}

@Test
func tableArrayPathsUseTheMostRecentElement(): Unit {
    let literal = parse("a = [{x = 1}, {x = 2}]").mapping["a"].asArray()
    @Assert(literal.size, 2)
    @Expect(literal[1].asObject()["x"].asInt().value, 2)

    let parsed = parse("[[a]]\nb = []\n[[a]]\n[[a.b]]\nc.d = 1\n[a.b.e]\nf = 2")
    let tables = parsed.mapping["a"].asArray()
    @Assert(tables.size, 2)
    @Expect(tables[0].asObject()["b"].asArray().size, 0)
    let inner = tables[1].asObject()["b"].asArray()[0].asObject()
    @Expect(inner["c"].asObject().contains("d"))
    @Expect(inner["e"].asObject().contains("f"))
}

@Test
func malformedFloatsAreDistinctFromOverflow(): Unit {
    let message = parseError("n = 1.2.3")
    @Expect(message.contains(tr("Invalid float 1.2.3", "无效的浮点数 1.2.3")))
    @Expect(!message.contains(tr("range", "范围")))
    let overflow = parseError("n = 1e9999")
    @Expect(overflow.contains(tr("Invalid float 1e9999", "无效的浮点数 1e9999")))
    @Expect(overflow.contains(tr("Float64 range", "Float64 范围")))
    parse("n = +inf\nm = -inf\nx = nan")
}

@Test
func eofDiagnosticsKeepThePhysicalLine(): Unit {
    @Expect(parseError("a").contains(tr("line 1", "第 1 行")))
    @Expect(parseError("a = 2\nb").contains(tr("line 2", "第 2 行")))
    @Expect(parseError("a = \"unfinished\n").contains(tr("line 1", "第 1 行")))
}

@Test
func signedIntegersParse(): Unit {
    for ((input, expected) in [("+0", 0), ("+1", 1), ("-1", -1), ("-0", 0), ("+1_000", 1000), ("0x1F", 31),
        ("+9223372036854775807", 9223372036854775807)]) {
        @Expect(parse("key = ${input}").mapping["key"].asInt().value, expected)
    }
}

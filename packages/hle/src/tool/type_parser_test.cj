// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package hle.tool

import std.unittest.*
import std.unittest.testmacro.*

func scannerError(input: String): String {
    try {
        let token = Scanner(input).nextToken()
        return "token ${token}"
    } catch (e: IllegalArgumentException) {
        return e.message
    } catch (e: Exception) {
        return "unexpected exception: ${e}"
    }
}

@Test
func identifierEndsAtEndOfInput(): Unit {
    for (input in ["a", "_", "ns.name1"]) {
        let scanner = Scanner(input)
        @Expect(scanner.nextToken().toString(), "Identifier(${input})")
        @Expect(scanner.nextToken().toString(), "EOS")
    }
}

@Test
func numberEndsAtEndOfInput(): Unit {
    let scanner = Scanner("70")
    @Expect(scanner.nextToken().toString(), "Num(70)")
    @Expect(scanner.nextToken().toString(), "EOS")
}

@Test
func unterminatedStringIsDiagnosed(): Unit {
    for (input in ["\"", "\"abc"]) {
        @Expect(scannerError(input), "Unterminated string literal")
    }
    @Expect(Scanner("\"\"").nextToken().toString(), "Str(\"\")")
}

@Test
func numericLiteralRangeIsChecked(): Unit {
    @Expect(Scanner("9223372036854775807)").nextToken().toString(), "Num(9223372036854775807)")
    for (input in ["9223372036854775808)", "92233720368547758070)"]) {
        @Expect(scannerError(input), "Numeric literal is out of range")
    }
}

@Test
func identifierAfterMultibyteTextKeepsItsSpelling(): Unit {
    let scanner = Scanner("\"é中\" number)")
    @Expect(scanner.nextToken().toString(), "Str(\"é中\")")
    @Expect(scanner.nextToken().toString(), "Identifier(number)")
    @Expect(scanner.nextToken().toString(), ")")
    @Expect(TypeParser("(tuple (StringLiteral \"é\") (number))").parse().toString(),
        TsTuple([TsStringLiteral("é"), TsNumber]).toString())
}

@Test
func staticMethodUsesSyntaxKindName(): Unit {
    let method = MethodType()
    @Expect(method.isStatic(), false)
    method.modifiers.add("StaticKeyword")
    @Expect(method.isStatic(), true)
}

@Test
func qualifiedTypeConsumesAllSegmentsBeforeArguments(): Unit {
    let parsed = TypeParser("(ref A . B . C (number))").parse()
    @Expect(parsed.toString(), TsTypeRef("A.B.C", [TsNumber]).toString())
}

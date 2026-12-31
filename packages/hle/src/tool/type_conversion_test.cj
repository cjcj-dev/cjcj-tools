// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package hle.tool

import std.ast.*
import std.unittest.*
import std.unittest.testmacro.*

@Test
func conversionDiagnosesInvalidGenericArity(): Unit {
    let config = GlobalConfig("demo", false)
    for ((name, arity) in [("HashMap", 2), ("Record", 2), ("Callback", 1), ("AsyncCallback", 1)]) {
        let valid = if (arity == 2) { [TsString, TsNumber] } else { [TsNumber] }
        let typed = TsTypeRef(name, valid)
        @Expect(!typed.toJSValue(config, quote(x), quote(ctx)).toString().isEmpty())
        @Expect(!typed.fromJSValue(config, quote(x), quote(ctx)).toString().isEmpty())
        let invalid = [TsTypeRef(name), TsTypeRef(name, []), TsTypeRef(name, valid[..arity - 1]),
            TsTypeRef(name, Array<TsType>(arity + 1, repeat: TsString))]
        for (ty in invalid) {
            for (toJS in [true, false]) {
                var diagnosed = false
                try {
                    if (toJS) {
                        ty.toJSValue(config, quote(x), quote(ctx))
                    } else {
                        ty.fromJSValue(config, quote(x), quote(ctx))
                    }
                } catch (e: IllegalArgumentException) {
                    diagnosed = e.message.contains(name) && e.message.contains(arity.toString())
                } catch (_: Exception) {}
                @Expect(diagnosed)
            }
        }
    }
}

@Test
func voidInUnionUsesOptionalAliasAndConversions(): Unit {
    let config = GlobalConfig("demo", false)
    let ty = TypeParser("(union (number) (void))").parse()
    let optional = TypeParser("(union (number) (undefined))").parse()
    let alias = TypeType("MaybeNumber", "", "", ty)
    @Expect(alias.generate().toString().contains("Option<Float64>"))
    @Expect(ty.toCJType(), "Option<Float64>")
    @Expect(ty.toJSValue(config, quote(x), quote(ctx)).toString(),
        optional.toJSValue(config, quote(x), quote(ctx)).toString())
    @Expect(ty.fromJSValue(config, quote(x), quote(ctx)).toString(),
        optional.fromJSValue(config, quote(x), quote(ctx)).toString())
}

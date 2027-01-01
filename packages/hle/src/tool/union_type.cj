// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package hle.tool

import std.collection.*
import std.ast.*
import std.regex.*

//描述一个联合类型
public class UnionType {
    let name: String
    // metaInfo like: string | number
    let metaInfo: TsType
    var typeList = ArrayList<TsType>()
    let ctxName = "context"
    let ctxToken = Token(TokenKind.IDENTIFIER, ctxName)
    let genericParams: ArrayList<TypeParameter>
    let genericSet = HashSet<String>()
    let nativeTypeMap = HashMap<String, (String, String, String, String)>(
        [
            ("null", ("NULL", "NULL", "${ctxName}.null().toJSValue()", ###"
        if (input.isNull()) {
            return NULL
        }"###)),
            ("undefined", ("UNDEFINED", "UNDEFINED", "${ctxName}.undefined().toJSValue()", ###"
        if (input.isUndefined()) {
            return UNDEFINED
        }"###)),
            ("number", ("NUMBER(Float64)", "NUMBER(x)", "${ctxName}.number(x).toJSValue()", ###"
        if (input.isNumber()) {
            return NUMBER(Float64.fromJSValue(context, input))
        } "###)),
            ("string", ("STRING(String)", "STRING(x)", "${ctxName}.string(x).toJSValue()", ###"
        if (input.isString()) {
            return STRING(String.fromJSValue(context, input))
        }"###)),
            ("boolean", ("BOOLEAN(Bool)", "BOOLEAN(x)", "${ctxName}.boolean(x).toJSValue()", ###"
        if (input.isBoolean()) {
            return BOOLEAN(Bool.fromJSValue(context, input))
        }"###)),
            ("Uint8Array", ("BYTEARRAY(Array<UInt8>)", "BYTEARRAY(x)",
                    "${ctxName}.global[\"Uint8Array\"].asClass().new(x.toJSValue(${ctxName}))", ###"
        if (instanceof(input, "Uint8Array")) {
            let jsArray: JSValue = context.global["Uint8Array"].asObject().callMethod("from", [input])
            return BYTEARRAY(fromJSArray<UInt8>(context, jsArray))
        }"###)),
            ("Float32Array", ("FLOAT32ARRAY(Array<Float32>)", "FLOAT32ARRAY(x)",
                    "${ctxName}.global[\"Float32Array\"].asClass().new(${ctxName}.arrayBuffer(x).toJSValue())", ###"
        if (instanceof(input, "Float32Array")) {
            let jsArray: JSValue = context.global["Float32Array"].asObject().callMethod("from", [input])
            return FLOAT32ARRAY(fromJSArray<Float32>(context, jsArray))
        }"###)),
            ("Int8Array", ("INT8ARRAY(Array<Int8>)", "INT8ARRAY(x)",
                    "${ctxName}.global[\"Int8Array\"].asClass().new(${ctxName}.arrayBuffer(x).toJSValue())", ###"
        if (instanceof(input, "Int8Array")) {
            let jsArray: JSValue = context.global["Int8Array"].asObject().callMethod("from", [input])
            return INT8ARRAY(fromJSArray<Int8>(context, jsArray))
        }"###)),
            ("Int16Array", ("INT16ARRAY(Array<Int16>)", "INT16ARRAY(x)",
                    "${ctxName}.global[\"Int16Array\"].asClass().new(${ctxName}.arrayBuffer(x).toJSValue())", ###"
        if (instanceof(input, "Int16Array")) {
            let jsArray: JSValue = context.global["Int16Array"].asObject().callMethod("from", [input])
            return INT16ARRAY(fromJSArray<Int16>(context, jsArray))
        }"###)),
            ("Uint16Array", ("UINT16ARRAY(Array<UInt16>)", "UINT16ARRAY(x)",
                    "${ctxName}.global[\"Uint16Array\"].asClass().new(${ctxName}.arrayBuffer(x).toJSValue())", ###"
        if (instanceof(input, "Uint16Array")) {
            let jsArray: JSValue = context.global["Uint16Array"].asObject().callMethod("from", [input])
            return UINT16ARRAY(fromJSArray<UInt16>(context, jsArray))
        }"###)),
            ("Uint32Array", ("UINT32ARRAY(Array<UInt32>)", "UINT32ARRAY(x)",
                    "${ctxName}.global[\"Uint32Array\"].asClass().new(${ctxName}.arrayBuffer(x).toJSValue())", ###"
        if (instanceof(input, "Uint32Array")) {
            let jsArray: JSValue = context.global["Uint32Array"].asObject().callMethod("from", [input])
            return UINT32ARRAY(fromJSArray<UInt32>(context, jsArray))
        }"###)),
            ("Int32Array", ("INT32ARRAY(Array<Int32>)", "INT32ARRAY(x)",
                    "${ctxName}.global[\"Int32Array\"].asClass().new(${ctxName}.arrayBuffer(x).toJSValue())", ###"
        if (instanceof(input, "Int32Array")) {
            let jsArray: JSValue = context.global["Int32Array"].asObject().callMethod("from", [input])
            return INT32ARRAY(fromJSArray<Int32>(context, jsArray))
        }"###)),
            ("BigInt64Array", ("INT64ARRAY(Array<Int64>)", "INT64ARRAY(x)",
                    "${ctxName}.global[\"BigInt64Array\"].asClass().new(${ctxName}.arrayBuffer(x).toJSValue())", ###"
        if (instanceof(input, "BigInt64Array")) {
            let jsArray: JSValue = context.global["BigInt64Array"].asObject().callMethod("from", [input])
            return INT64ARRAY(fromJSArray<Int64>(context, jsArray))
        }"###)),
            ("BigUint64Array", ("UINT64ARRAY(Array<UInt64>)", "UINT64ARRAY(x)",
                    "${ctxName}.global[\"BigUint64Array\"].asClass().new(${ctxName}.arrayBuffer(x).toJSValue())", ###"
        if (instanceof(input, "BigUint64Array")) {
            let jsArray: JSValue = context.global["BigUint64Array"].asObject().callMethod("from", [input])
            return UINT64ARRAY(fromJSArray<UInt64>(context, jsArray))
        }"###)),
            ("Float64Array", ("FLOAT64ARRAY(Array<Float64>)", "FLOAT64ARRAY(x)",
                    "${ctxName}.global[\"Float64Array\"].asClass().new(${ctxName}.arrayBuffer(x).toJSValue())", ###"
        if (instanceof(input, "Float64Array")) {
            let jsArray: JSValue = context.global["Float64Array"].asObject().callMethod("from", [input])
            return FLOAT64ARRAY(fromJSArray<Float64>(context, jsArray))
        }"###)),
            ("bigint", ("BIGINT(BigInt)", "BIGINT(x)", "${ctxName}.bigint(x).toJSValue()", ###"
        if (input.isBigInt()) {
            return BIGINT(input.toBigInt())
        }"###))
        ]
    )
    var gconfig: Option<GlobalConfig> = None

    public init(_name: String, _metaInfo: TsType, _genericParams: ArrayList<String>, gconfig: Option<GlobalConfig>) {
        name = _name
        metaInfo = _metaInfo
        match (metaInfo) {
            case TsUnion(list) => typeList = ArrayList(list)
            case _ => throw IllegalArgumentException("Input is not a union type")
        }
        this.gconfig = gconfig
        genericParams = _genericParams |> map {item =>
            let result = TypeParameter()
            result.name = item
            result
        } |> collectArrayList
        _genericParams |> forEach {item =>
            genericSet.add(item)
        }
    }

    private func isStringLiteral(t: String): Bool {
        (t.startsWith("\"") && t.endsWith("\"")) || (t.startsWith("\'") && t.endsWith("\'"))
    }

    private func genIdentifier(t: String): String {
        let base = Regex("[^\\p{XID_Continue}]", [Unicode]).replaceAll(t.replace(" ", ""), "_").toAsciiUpper()
        if (!Regex("^\\p{XID_Start}", [Unicode]).matches(base)) {
            return "LITERAL_${base}"
        }
        return base
    }

    public func signature(): String {
        var ret: String = ""

        ret = ret + "public enum ${name} {\n"

        for (t in typeList) {
            let s = getStringToken(t)
            ret = ret + ("\t | ${s} \n")
        }

        ret = ret + "\t}\n"
        ret
    }

    func getStringToken(ty: TsType): String {
        let t = ty.toString()
        let cjType = ty.toCJType()
        return if (let Some(v) <- nativeTypeMap.get(t)) {
            // handle native type
            v[0]
        } else if (genericSet.contains(t)) {
            t + 0.toString() + "(${t})"
        // additionally judge for the cases such as "AutoGenType*?"、"AutoGenType*[]"
        } else if (isUserDefinedName(t) || (t.startsWith("AutoGenType") && cjType.startsWith("AutoGenType"))) {
            // handle user-defined type
            "${name}" + t.toAsciiUpper() + "(${t})"
        } else if (isStringLiteral(t)) {
            // String Literal
            genIdentifier(t.trimStart("\"").trimStart("\'").trimEnd("\"").trimEnd("\'"))
        } else {
            // handle unknown type
            genIdentifier(t) + "(${ty.toCJTypeTokens()})"
        }
    }

    func getIdentifierToken(ty: TsType): (Token, Tokens) {
        let t = ty.toString()
        let cjType = ty.toCJType()
        return if (let Some(c) <- nativeTypeMap.get(t)) {
            (Token(TokenKind.IDENTIFIER, c[1]), Tokens(Token(TokenKind.IDENTIFIER, c[2])))
        } else if (genericSet.contains(t)) {
            let x = Token(TokenKind.IDENTIFIER, t + 0.toString() + "(x)")
            let y = quote(x.toJSValue(context))
            (x, y)
        // additionally judge for the cases such as "AutoGenType*?"、"AutoGenType*[]"
        } else if (isUserDefinedName(t) || (t.startsWith("AutoGenType") && cjType.startsWith("AutoGenType"))) {
            let x = Token(TokenKind.IDENTIFIER, "${name}" + t.toAsciiUpper() + "(x)")
            let y = quote(x.toJSValue(context))
            (x, y)
        } else if (isStringLiteral(t)) {
            let tmp = genIdentifier(t.trimStart("\"").trimStart("\'").trimEnd("\"").trimEnd("\'"))
            let x = Token(TokenKind.IDENTIFIER, tmp.toAsciiUpper())
            let y = quote($(ctxToken).string($(t)).toJSValue())
            (x, y)
        } else {
            let x = Token(TokenKind.IDENTIFIER, genIdentifier(t) + "(x)")
            let y = if (let Some(config) <- gconfig) {
                ty.toJSValue(config, quote(x), quote($(ctxToken)))
            } else {
                Tokens()
            }
            (x, y)
        }
    }

    public func genTokens(): Tokens {
        var ret = Tokens()
        let nameToken = Token(TokenKind.IDENTIFIER, name)
        let typeParameters = getTypeParametersToken(genericParams)
        let typeConstraintsToken = getTypeConstraintsToken(genericParams)
        ret.append(quote(public enum $(nameToken)$(typeParameters)$(typeConstraintsToken){ ) + nl)
        for (t in typeList) {
            let vToken = Token(TokenKind.IDENTIFIER, getStringToken(t))
            ret.append(quote(| $(vToken)) + nl)
        }
        ret.append(nl)

        let ctxToken = Token(TokenKind.IDENTIFIER, ctxName)
        ret.append(quote(public func toJSValue($(ctxToken): JSContext): JSValue {) + nl)

        // toJSValue function body
        ret.append(quote(match(this) {) + nl)
        for (t in typeList) {
            let (cs, cv) = getIdentifierToken(t)
            ret.append(quote(case $(cs) => $(cv)) + nl)
        }

        ret.append(quote(}) + nl + quote(}) + nl)

        ret.append(quote(public static func fromJSValue(context: JSContext, input: JSValue): $(nameToken)$(typeParameters) {) + nl)
        for (t in typeList) {
            if (let Some(c) <- nativeTypeMap.get(t.toString())) {
                ret.append(Token(TokenKind.IDENTIFIER, c[3]))
            }
        }
        ret.append(nl)
        ret.append(quote(throw Exception("unsupport type!")))
        ret.append(nl)

        ret.append(quote(}) + nl)
        ret.append(quote(}) + nl)

        ret
    }
}

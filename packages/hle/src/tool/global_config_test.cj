// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package hle.tool

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*

@Test
func unionScansKeepMethodTypeParametersLocal(): Unit {
    for (isClass in [true, false]) {
        let ns = NameSpace()
        ns.interfaces["T"] = ObjectType()
        let service = ObjectType()
        if (isClass) {
            ns.classes["Service"] = service
        } else {
            ns.interfaces["Service"] = service
        }
        let ownerParam = TypeParameter()
        ownerParam.name = "U"
        service.typeParameters.add(ownerParam)
        let methodParam = TypeParameter()
        methodParam.name = "T"
        let first = MethodType()
        first.typeParameters.add(methodParam)
        first.returnTypeNode = TsUnion(ArrayList<TsType>([TsTypeRef("T"), TsTypeRef("U")]))
        let second = MethodType()
        second.returnTypeNode = TsUnion(ArrayList<TsType>([TsTypeRef("T"), TsString]))
        let third = MethodType()
        third.typeParameters.add(methodParam)
        third.returnTypeNode = TsUnion(ArrayList<TsType>([TsTypeRef("T"), TsString]))
        service.methods.add(all: [first, second, third])

        let config = GlobalConfig("demo", false)
        config.moduleMeta.namespaces.add(ns)
        config.collectRequiredUnionMemberCounts()
        // The same union text uses the module's T in second and a type parameter in third.
        let unions = config.requiredUnionMembers
        @Assert(unions.size, 3)
        @Expect(unions[0][2].toArray(), ["T", "U"])
        @Expect(unions[1][2].isEmpty())
        @Expect(unions[2][2].toArray(), ["T"])
        @Expect(second.returnTypeNode.toString(), unions[1][0])
    }
}

@Test
func anonymousArrayElementCapturesOwnerTypeParameter(): Unit {
    let owner = ObjectType()
    let param = TypeParameter()
    param.name = "T"
    owner.typeParameters.add(param)
    let rows = Property()
    rows.propKey = "rows"
    rows.typeNode = TsArray(TsTypeLiteral([
        TsProperty("value", TsTypeRef("T"), false),
        TsProperty("label", TsString, false)
    ]))
    owner.properties.add(rows)

    let ns = NameSpace()
    ns.interfaces["Box"] = owner
    let config = GlobalConfig("demo", false)
    config.moduleMeta.namespaces.add(ns)
    config.collectRequiredUnionMemberCounts()

    @Assert(config.requiredAnonymousInterfaces.size, 1)
    let element = config.requiredAnonymousInterfaces[0]
    @Expect(element.typeParameters.map {p => p.name}.toArray(), ["T"])
    @Expect(rows.typeNode.toString(), "${element.name}<T>[]")
}

@Test
func arrayRenderingPreservesIntersectionGrouping(): Unit {
    let a = TsTypeRef("A")
    let b = TsTypeRef("B")
    @Expect(TsArray(TsIntersection([a, b])).toString(), "(A & B)[]")
    @Expect(TsIntersection([a, TsArray(b)]).toString(), "A & B[]")
    @Expect(TsArray(TsUnion(ArrayList<TsType>([a, b]))).toString(), "(A | B)[]")
}

// Generates the class of an anonymous object type with a single property, the way hle.entry does it.
func generateAnonymousObject(propertyName: String): (Property, String) {
    let holder = ObjectType()
    holder.name = "Holder"
    let nested = Property()
    nested.propKey = "nested"
    nested.typeNode = TsTypeLiteral([TsProperty(propertyName, TsNumber, false)])
    holder.properties.add(nested)

    let nameSpace = NameSpace()
    nameSpace.interfaces[holder.name] = holder
    let config = GlobalConfig("my_module", false)
    config.fileName = "case"
    config.moduleMeta.namespaces.add(nameSpace)
    config.collectRequiredUnionMemberCounts()

    let object = config.requiredAnonymousInterfaces[0]
    let transObject = TransObject(object, config)
    transObject.arkCategory = "interface"
    transObject.cjCategory = "class"
    (object.properties[0], transObject.generate().toString())
}

@Test
func anonymousObjectPropertyNameCannotInjectCode(): Unit {
    for ((name, identifier, literal) in [
        ("k\"; import std.process.*; //", "k___import_std_process______", "\"k\\\"; import std.process.*; //\""),
        ("a: Int64 = evil(); var b", "a__Int64___evil____var_b", "\"a: Int64 = evil(); var b\""),
        ("line\nevil()", "line_evil__", "\"line\\nevil()\"")
    ]) {
        let (property, code) = generateAnonymousObject(name)
        @Expect(property.propKey, name)
        @Expect(property.cjKey, identifier)
        @Expect(code.contains("public var ${identifier}: Float64"))
        @Expect(code.contains("obj[${literal}]"))
        @Expect(!code.contains("public var ${name}"))
        @Expect(!code.contains("this.${name}"))
    }
}

@Test
func anonymousObjectPropertyNameEscapesKeywords(): Unit {
    let (keyword, code) = generateAnonymousObject("class")
    @Expect(keyword.cjKey, "`class`")
    @Expect(code.contains("public var `class`: Float64"))
    @Expect(code.contains("obj[\"class\"]"))
    let (plain, _) = generateAnonymousObject("plain")
    @Expect(plain.cjKey, "plain")
}

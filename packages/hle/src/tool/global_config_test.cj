// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package hle.tool

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*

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

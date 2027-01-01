// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package hle.tool

import std.collection.*
import std.ast.*
import stdx.serialization.serialization.*

//描述一个对象的成员变量
public class Property <: Serializable<Property> & Comparable<Property> {
    public var propKey: String = ""
    public var propValue: String = ""
    public var propType: String = ""
    public var modifiers: ArrayList<String> = ArrayList<String>()
    public var comment: String = ""
    public var isOptional: Bool = false
    public var defValue: ?String = None
    public var cjKey: String = ""
    public var cjType: String = ""
    public var typeNode: TsType = TsAny
    public var inferredType: TsType = TsAny

    public init() {}

    public func compare(that: Property): Ordering {
        match ((this.isOptional, that.isOptional)) {
            case (true, false) => GT
            case (false, true) => LT
            case _ => EQ
        }
    }

    public func signature(): String {
        var msg: String = ""
        var optionFlg = ""
        if (isOptional) {
            optionFlg = "?"
        }
        for (i in 0..modifiers.size) {
            msg += modifiers[i]
        }
        if (propValue != "") {
            msg += "${propKey}${optionFlg}: ${propType} = ${propValue};"
        } else {
            msg += "${propKey}${optionFlg}: ${propType};"
        }
        return msg
    }

    public func isReadOnly(): Bool {
        modifiers.contains("ReadonlyKeyword")
    }

    public func isStatic(): Bool {
        modifiers.contains("StaticKeyword")
    }

    public func serialize(): DataModel {
        var dms = DataModelStruct()
        dms = dms.add(field<String>("prop_key", propKey))
        dms = dms.add(field<String>("prop_value", propValue))
        dms = dms.add(field<String>("prop_type", propType))
        dms = dms.add(field<ArrayList<String>>("modifiers", modifiers))
        dms = dms.add(field<String>("comment", comment))
        return dms
    }

    public static func deserialize(dm: DataModel): Property {
        let info = declarationInfo(dm)
        let result = Property()
        result.propKey = String.deserialize(info.get("name"))
        result.propValue = String.deserialize(info.get("value"))
        result.propType = String.deserialize(info.get("type"))
        result.modifiers = ArrayList<String>.deserialize(info.get("modifier"))
        result.comment = String.deserialize(info.get("comment"))
        result.isOptional = Bool.deserialize(info.get("isOptional"))
        // The first standalone '@default' tag provides the candidate value; it must survive the literal
        // whitelist before it can reach generated code as a default.
        if (let Some(value) <- extractDefaultValueText(result.comment)) {
            match (safeDefaultValueLiteral(value)) {
                case Some(literal) => result.defValue = literal
                case None =>
                    println("WARNING: @default value \"${value}\" of property \"${result.propKey}\" ignored")
            }
        }
        // propKey is raw d.ts text; cjKey must stay a legal Cangjie identifier.
        result.cjKey = checkCangjieKeyword(toCJIdentifier(result.propKey))
        result.typeNode = TsType.fromSExp(String.deserialize(info.get("typeNode")))
        result.cjType = result.typeNode.toCJType()
        return result
    }
}

//描述一个对象，可以是arkts的interface/class，也可以是仓颉的class/struct
public class ObjectType <: Serializable<ObjectType> & Equatable<ObjectType> {
    public var name: String = ""
    public var modifiers: ArrayList<String> = ArrayList<String>()
    public var parents: ArrayList<String> = ArrayList<String>()
    public var parentsProperties: ArrayList<Property> = ArrayList<Property>()
    public var properties: ArrayList<Property> = ArrayList<Property>()
    public var parentsMethods: ArrayList<MethodType> = ArrayList<MethodType>()
    public var methods: ArrayList<MethodType> = ArrayList<MethodType>()
    public var comment: String = ""
    public var typeParameters: ArrayList<TypeParameter> = ArrayList<TypeParameter>()
    public var nameSpace: NameSpace = NameSpace()

    public init() {}

    public operator func ==(that: ObjectType): Bool {
        return this.name == that.name && this.modifiers == that.modifiers && this.parents == that.parents &&
            this.comment == that.comment
    }

    public operator func !=(that: ObjectType) {
        return !(this == that)
    }

    public func signature(): String {
        var msg: String = ""

        for (i in 0..modifiers.size) {
            msg += " ${modifiers[i]}"
        }

        msg = msg + " ${name} {\n"
        for (i in 0..properties.size) {
            msg += "    ${properties[i].signature()}\n"
        }
        for (i in 0..methods.size) {
            msg += "    ${methods[i].signature()}\n"
        }
        msg = msg + "    }"
        return msg
    }

    public func isChild(): Bool {
        parents.size > 0
    }

    public func isMI(): Bool {
        parents.size > 1
    }

    public func serialize(): DataModel {
        var dms = DataModelStruct()
        dms = dms.add(field<String>("name", name))
        dms = dms.add(field<ArrayList<String>>("modifiers", modifiers))
        dms = dms.add(field<ArrayList<String>>("parents", parents))
        dms = dms.add(field<ArrayList<TypeParameter>>("typeParameters", typeParameters))
        dms = dms.add(field<ArrayList<Property>>("properties", properties))
        dms = dms.add(field<ArrayList<MethodType>>("methods", methods))
        dms = dms.add(field<String>("comment", comment))
        return dms
    }

    public static func deserialize(dm: DataModel): ObjectType {
        let fields = requireStruct(dm)
        let info = requireStruct(fields.get("info"))

        let result = ObjectType()
        result.name = String.deserialize(info.get("name"))
        result.modifiers = ArrayList<String>.deserialize(info.get("modifier"))
        result.parents = ArrayList<String>.deserialize(info.get("father"))
        result.typeParameters = ArrayList<TypeParameter>.deserialize(info.get("typeParameters"))
        result.properties = ArrayList<Property>.deserialize(fields.get("variable"))
        result.methods = ArrayList<MethodType>.deserialize(fields.get("method"))
        for (m in result.methods) {
            m.obj = result
        }
        result.comment = String.deserialize(info.get("comment"))
        addUserDefinedName(result.name)
        return result
    }
}

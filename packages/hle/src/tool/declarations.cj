// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package hle.tool

import std.collection.*
import std.ast.*
import stdx.serialization.serialization.*

func requireStruct(dm: DataModel): DataModelStruct {
    (dm as DataModelStruct) ?? throw IllegalArgumentException("this data is not DataModelStruct")
}

// ArkTS declarations store their fields in a nested info object.
func declarationInfo(dm: DataModel): DataModelStruct {
    requireStruct(requireStruct(dm).get("info"))
}

// generic type for class or method
public class TypeParameter <: Serializable<TypeParameter> {
    public var name: String = ""

    public func serialize(): DataModel {
        var dms = DataModelStruct()
        dms = dms.add(field<String>("name", name))
        return dms
    }

    public static func deserialize(dm: DataModel): TypeParameter {
        let dms = requireStruct(dm)

        let result = TypeParameter()
        result.name = String.deserialize(dms.get("name"))
        addUserDefinedName(result.name)
        return result
    }
}

//描述一个ENUM
public class EnumType <: Serializable<EnumType> {
    protected var name: String = ""
    protected var keyValues: ArrayList<String> = ArrayList<String>()
    public var comment: String = ""

    public init() {
    }

    public init(_name: String, _keyValues: ArrayList<String>) {
        this.name = _name
        this.keyValues = _keyValues
        this.comment = ""
    }

    //暂时用不着
    public func serialize(): DataModel {
        var dms = DataModelStruct()
        dms = dms.add(field<String>("name", name))
        dms = dms.add(field<ArrayList<String>>("item-value", keyValues))
        dms = dms.add(field<String>("comment", comment))
        return dms
    }

    public static func deserialize(dm: DataModel): EnumType {
        let info = declarationInfo(dm)
        let result = EnumType()
        result.name = String.deserialize(info.get("name"))
        result.keyValues = ArrayList<String>.deserialize(info.get("item-value"))
        result.comment = String.deserialize(info.get("comment"))
        addUserDefinedName(result.name)
        return result
    }

    public func signature(): String {
        let n = keyValues.size
        var msg: String = ""
        msg = msg + " enum ${name} {\n"
        for (i in 0..n) {
            msg += "\t ${keyValues[i]}"
            if (i < n - 1) {
                msg += ",\n"
            } else {
                msg += "\n"
            }
        }
        msg = msg + "\t}"
        return msg
    }
}

//描述一个函数，可以是全局函数，也可以是成员函数
public class MethodType <: Serializable<MethodType> & Equatable < MethodType > {
    public var namespace: ?NameSpace = None
    public var obj: ?ObjectType = None
    public var name: String = ""
    public var modifiers: ArrayList<String> = ArrayList<String>()
    public var params: ArrayList<String> = ArrayList<String>()
    public var parameters: ArrayList<TsParameter> = ArrayList<TsParameter>()
    public var isConstructor: Bool = false
    public var returns: String = ""
    public var returnTypeNode: TsType = TsVoid
    public var comment: String = ""
    public var typeParameters: ArrayList<TypeParameter> = ArrayList<TypeParameter>()

    public init() {}

    public func signature(): String {
        let n = params.size
        var msg: String = ""
        msg = msg + "${name}("
        for (i in 0..n) {
            msg += "${params[i]}"
            if (i < n - 1) {
                msg += comma + " "
            }
        }
        msg = msg + "): ${returns}"
        return msg
    }

    public func isStatic(): Bool {
        modifiers.contains("StaticKeyword")
    }

    //暂时用不着
    public func serialize(): DataModel {
        var dms = DataModelStruct()
        dms = dms.add(field<String>("name", name))
        dms = dms.add(field<ArrayList<String>>("param", params))
        dms = dms.add(field<String>("return", returns))
        dms = dms.add(field<ArrayList<String>>("modifier", modifiers))
        dms = dms.add(field<String>("comment", comment))
        dms = dms.add(field<Bool>("isConstructor", isConstructor))
        dms = dms.add(field<ArrayList<TypeParameter>>("typeParameters", typeParameters))
        return dms
    }

    public static func deserialize(dm: DataModel): MethodType {
        let info = declarationInfo(dm)
        let result = MethodType()
        result.modifiers = ArrayList<String>.deserialize(info.get("modifier"))
        result.name = String.deserialize(info.get("name"))
        result.params = ArrayList<String>.deserialize(info.get("param"))
        result.returns = String.deserialize(info.get("return"))
        result.comment = String.deserialize(info.get("comment"))
        result.isConstructor = Bool.deserialize(info.get("isConstructor"))
        result.parameters = ArrayList<TsParameter>.deserialize(info.get("parameters"))
        result.typeParameters = ArrayList<TypeParameter>.deserialize(info.get("typeParameters"))
        // Parse return type node if available
        try {
            result.returnTypeNode = TsType.fromSExp(String.deserialize(info.get("returnTypeNode")))
        } catch (e: Exception) {
            result.returnTypeNode = TsVoid  // Fallback to void if parsing fails
        }
        return result
    }

    public override operator func ==(that: MethodType): Bool {
        if (name != that.name || parameters.size != that.parameters.size) {
            return false
        }
        for (i in 0..parameters.size) {
            if (parameters[i].ty.toString() != that.parameters[i].ty.toString()) {
                return false
            }
        }
        return true
    }

    public override operator func !=(that: MethodType): Bool {
        !(this == that)
    }
}

//描述一个const常量
public class VariableType <: Serializable<VariableType> {
    public var name: String = ""
    public var value: String = ""
    public var varType: String = ""
    public var comment: String = ""

    public init() {}

    public init(_name: String, _value: String, _varType: String, _comment: String) {
        this.name = _name
        this.value = _value
        this.varType = _varType
        this.comment = _comment
    }

    public func signature(): String {
        "public const ${name} = ${value}"
    }

    //暂时用不着
    public func serialize(): DataModel {
        var dms = DataModelStruct()
        dms = dms.add(field<String>("name", name))
        dms = dms.add(field<String>("value", value))
        dms = dms.add(field<String>("type", varType))
        dms = dms.add(field<String>("comment", comment))
        return dms
    }

    public static func deserialize(dm: DataModel): VariableType {
        let info = declarationInfo(dm)
        let result = VariableType()
        result.name = String.deserialize(info.get("name"))
        result.value = String.deserialize(info.get("value"))
        result.varType = String.deserialize(info.get("type"))
        result.comment = String.deserialize(info.get("comment"))
        return result
    }
}

//描述一个type alias
public class TypeType <: Serializable<TypeType> {
    public var name: String = ""
    public var comment: String = ""
    public var aliasType: String = ""
    public var tsType: TsType = TsAny
    public var typeParameters: Array<TsGeneric> = []
    public var gconfig: Option<GlobalConfig> = None

    public init() {}

    public init(_name: String, _comment: String, _type: String, _tsType: TsType) {
        this.name = _name
        this.comment = _comment
        this.aliasType = _type
        this.tsType = _tsType
    }

    public func signature(): String {
        "type ${name} = ${tsType}"
    }

    public func generate(): Tokens {
        let tok = Tokens()
        if (!typeParameters.isEmpty()) {
            // Keep alias constraints separate from the function's own parameters.
            // Generic constraints still require manual translation in generated CJ.
            let parameters = typeParameters.map {it => it.toString()} |> collectString<String>(delimiter: ", ")
            tok.append(addComment("FIXME: type alias parameters <${parameters}>"))
        }
        match (tsType) {
            case TsUnion(arr) =>
                let nonNullTypes = unionValueTypes(arr)
                if (nonNullTypes.size != 1) {
                    // handle union type, convert it to enum
                    let ut = UnionType(name, tsType, ArrayList<String>(), gconfig)
                    tok.append(ut.genTokens())
                    return tok
                }
            case _ => ()
        }
        let nameToken = Token(TokenKind.IDENTIFIER, name)
        tok.append(quote(public type $(nameToken) = ))
        tok.append(Token(TokenKind.IDENTIFIER, tsType.toCJType()) + nl)
        return tok
    }

    //暂时用不着
    public func serialize(): DataModel {
        var dms = DataModelStruct()
        dms = dms.add(field<String>("name", name))
        dms = dms.add(field<String>("comment", comment))
        return dms
    }

    public static func deserialize(dm: DataModel): TypeType {
        let info = declarationInfo(dm)
        var typeName: String = String.deserialize(info.get("name"))
        let tsType: TsType = TsType.fromSExp(String.deserialize(info.get("typeNode")))
        var aliasParameters: Array<TsGeneric> = []
        match (tsType) {
            case TsFunction(_, _, _) =>
                aliasParameters = TypeParser(String.deserialize(info.get("typeParameters"))).parseGenerics()
                if (aliasParameters.size != 0) {
                    typeName = typeName + "< "
                    for (i in 0..aliasParameters.size) {
                        typeName = typeName + aliasParameters[i].name
                        if (i != aliasParameters.size - 1) {
                            typeName = typeName + ", "
                        }
                    }
                    typeName = typeName + " >"
                }
            case _ => ()
        }
        let result = TypeType(typeName, String.deserialize(info.get("comment")),
            String.deserialize(info.get("type")), tsType)
        result.typeParameters = aliasParameters
        addUserDefinedName(result.name)
        return result
    }
}

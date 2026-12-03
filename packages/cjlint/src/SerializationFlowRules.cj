package cjlint

import cjcj::chir.*
import std.collection.*

func flowDetailedType(types: ChirTypeReader, input: ChirTypeId): String {
    let id = flowBaseType(types, input)
    if (id == ARENA_INVALID_ID) { return "" }
    let row = types.ReadType(id)
    let name = flowTypeName(types, id)
    if (row.defId == ARENA_INVALID_ID) { return name }
    let prefix = if (row.kind == UInt8(TypeKindIndex(TypeKind.TYPE_CLASS))) { "Class-" }
        else if (row.kind == UInt8(TypeKindIndex(TypeKind.TYPE_STRUCT))) { "Struct-" }
        else if (row.kind == UInt8(TypeKindIndex(TypeKind.TYPE_ENUM))) { "Enum-" } else { "" }
    let args = Array<String>(Int64(row.argLen), { index => flowDetailedType(types, types.TypeArgument(id, UInt32(index))) })
    return prefix + name + (if (args.isEmpty()) { "" } else { "<" + String.join(args, delimiter: ", ") + ">" })
}

func flowMemberName(body: ChirBodyReader, value: ValId): String {
    let name = flowValueName(body, value)
    if (!name.isEmpty()) { return name }
    let address = FlowAddresses().resolve(body, value, [])
    let types = body.Types()
    var def = flowTypeDef(types, flowType(address.root.body, address.root.value))
    let fields = ArrayList<String>()
    for (index in address.path) {
        let member = flowMember(types, def, index) ?? continue
        fields.add(flowString(types, member.name))
        def = flowTypeDef(types, member.typeId)
    }
    return String.join(fields.toArray(), delimiter: ".")
}

class SerialTypeInfo {
    let name: String
    let location: DebugLocation
    init(name: String, location: DebugLocation) {
        this.name = name
        this.location = location
    }
}

class SerializationFlowCheck {
    let findings: ArrayList<Finding>
    let pkg: ChirArenaPackage
    let types = ArrayList<SerialTypeInfo>()
    let returnedFields = HashMap<String, ArrayList<SerialTypeInfo>>()
    let fields = HashMap<String, ArrayList<SerialTypeInfo>>()
    let visited = HashSet<FuncId>()
    let location: DebugLocation

    init(findings: ArrayList<Finding>, pkg: ChirArenaPackage, location: DebugLocation) {
        this.findings = findings
        this.pkg = pkg
        this.location = location
    }

    func serializeInfo(body: ChirBodyReader, expr: ExprId, field: Bool): Option<SerialTypeInfo> {
        if (expr == ARENA_INVALID_ID) { return None }
        let callee = flowCallee(body, expr)
        let types = pkg.typeArena
        if (!FlowFunctionSpec("serialize", "NOT_CARE", ["NOT_CARE"], "DataModel", "NOT_CARE", 0).matches(types, callee)) {
            return None
        }
        let args = flowArgs(body, expr)
        if (args.isEmpty()) { return None }
        var pos = flowLocation(body, expr)
        if (field) {
            let argExpr = flowDef(body, args[0])
            if (argExpr != ARENA_INVALID_ID) {
                let address = flowDef(body, flowLoadedFrom(body, args[0]))
                pos = flowLocation(body, if (address != ARENA_INVALID_ID) { address } else { argExpr })
            }
        }
        let signature = types.ReadFunction(callee).signature
        return Some(SerialTypeInfo(flowDetailedType(types, types.TypeArgument(signature, 0)), pos))
    }

    func add(map: HashMap<String, ArrayList<SerialTypeInfo>>, key: String, info: SerialTypeInfo): Unit {
        if (!map.contains(key)) { map[key] = ArrayList<SerialTypeInfo>() }
        map[key].add(info)
    }

    func collect(body: ChirBodyReader, expr: ExprId): Unit {
        if (flowKind(body, expr) == ExprKind.STORE && flowReturnSlot(body, body.Operand(expr, 1))) {
            let call = flowDef(body, body.Operand(expr, 0))
            if (let Some(info) <- serializeInfo(body, call, false)) {
                types.add(info)
                var value = flowArgs(body, call)[0]
                let arg = flowDef(body, value)
                if (arg != ARENA_INVALID_ID && flowCast(flowKind(body, arg))) { value = body.Operand(arg, 0) }
                let addr = flowLoadedFrom(body, value)
                if (addr != value) { add(returnedFields, flowMemberName(body, addr), info) }
            }
            return
        }
        let callee = flowCallee(body, expr)
        if (callee == ARENA_INVALID_ID) { return }
        let args = flowArgs(body, expr)
        let arena = pkg.typeArena
        if (args.size == 3 &&
            FlowFunctionSpec("init", "NOT_CARE", ["Field", "String", "DataModel"], "Field", "stdx.serialization.serialization", 0)
                .matches(arena, callee)) {
            if (let Some(key) <- flowLiteral(body, args[1])) {
                if (let Some(info) <- serializeInfo(body, flowDef(body, args[2]), true)) { add(fields, key, info) }
            }
        } else if (args.size == 2 &&
            FlowFunctionSpec("add", "NOT_CARE", ["DataModelStruct", "Field"], "DataModelStruct", "stdx.serialization.serialization", 0)
                .matches(arena, callee)) {
            let fieldExpr = flowDef(body, args[1])
            if (fieldExpr == ARENA_INVALID_ID || flowCallee(body, fieldExpr) == ARENA_INVALID_ID) { return }
            let fieldArgs = flowArgs(body, fieldExpr)
            if (fieldArgs.size < 2) { return }
            if (let Some(key) <- flowLiteral(body, fieldArgs[0])) {
                let address = flowLoadedFrom(body, fieldArgs[1])
                if (address != fieldArgs[1]) {
                    add(fields, key, SerialTypeInfo(flowDetailedType(arena, flowType(body, address)), flowLocation(body, expr)))
                }
            }
        }
    }

    func joinInfos(infos: ArrayList<SerialTypeInfo>, dataModel!: Bool = false): String {
        var text = ""
        for (index in 0..infos.size) {
            let info = infos[index]
            if (index > 0) { text += if (index == infos.size - 1) { " or " } else { ", " } }
            text += "'" + (if (dataModel) { "DataModel" + info.name } else { info.name }) + "'(line ${info.location.GetBeginPos().line})"
        }
        return text
    }

    func hasType(infos: ArrayList<SerialTypeInfo>, name: String): Bool {
        for (info in infos) { if (info.name == name) { return true } }
        return false
    }

    func checkFunction(id: FuncId): Unit {
        if (visited.contains(id)) { return }
        visited.add(id)
        if (let Some(body) <- pkg.GetBody(id)) {
            if (body.RootGroup() != ARENA_INVALID_ID) { walkFlow(body, body.RootGroup(), { expr => check(body, expr) }) }
        }
    }

    func check(body: ChirBodyReader, expr: ExprId): Unit {
        let callee = flowCallee(body, expr)
        if (callee == ARENA_INVALID_ID) { return }
        let arena = pkg.typeArena
        let args = flowArgs(body, expr)
        if (args.isEmpty() || !FlowFunctionSpec("deserialize", "NOT_CARE", ["DataModel"], "NOT_CARE", "NOT_CARE", 0)
            .matches(arena, callee)) {
            checkFunction(callee)
            return
        }
        let result = flowResult(body, expr)
        if (result == ARENA_INVALID_ID) { return }
        let name = flowDetailedType(arena, flowType(body, result))
        let line = flowLocation(body, expr).GetBeginPos().line
        let description = "'" + name + "'(line ${line})"
        let arg = flowDef(body, args[0])
        if (arg != ARENA_INVALID_ID &&
            FlowFunctionSpec("get", "DataModelStruct", ["DataModelStruct", "String"], "DataModel", "stdx.serialization.serialization", 0)
                .matches(arena, flowCallee(body, arg))) {
            let getArgs = flowArgs(body, arg)
            if (getArgs.size == 2) {
                if (let Some(key) <- flowLiteral(body, getArgs[1])) {
                    let fieldTypes = fields.get(key) ?? ArrayList<SerialTypeInfo>()
                    let returnTypes = returnedFields.get(key) ?? ArrayList<SerialTypeInfo>()
                    if (fieldTypes.isEmpty() && !returnTypes.isEmpty()) {
                        flowEmit(findings, location, "G_SER_03_return_error", [key, description, joinInfos(returnTypes, dataModel: true)])
                    } else if (fieldTypes.isEmpty()) {
                        flowEmit(findings, location, "G_SER_03_key_lack", [key, description, key])
                    } else if (!hasType(fieldTypes, name)) {
                        flowEmit(findings, location, "G_SER_03_type_error", [key, description, joinInfos(fieldTypes)])
                    }
                }
            }
        }
        if (!types.isEmpty() && !hasType(types, name)) {
            flowEmit(findings, location, "G_SER_03_type_lack", [name, line.toString(), joinInfos(types)])
        }
    }
}

func checkSerializationFlow(findings: ArrayList<Finding>, pkg: ChirArenaPackage, declarations: Package): Unit {
    let types = pkg.typeArena
    let shells = HashMap<FuncId, Function>()
    for (function in declarations.GetGlobalFunctionsRef()) {
        if (let Some(id) <- pkg.FindFunctionId(function)) { shells[id] = function }
    }
    for (id in pkg.definitions) {
        let def = types.ReadDefinition(id)
        if (flowAttr((def.attrBits, def.attrHigh), Attribute.GENERIC_INSTANTIATED) ||
            !flowSubtype(types, id, "Serializable", "stdx.serialization.serialization", HashSet<DefId>())) { continue }
        let name = flowString(types, def.sourceName)
        var serialize = ARENA_INVALID_ID
        var deserialize = ARENA_INVALID_ID
        for (index in 0..def.methods.len) {
            let method = types.DeclarationIdAt(def.methods, index)
            if (FlowFunctionSpec("serialize", name, [name], "DataModel", "NOT_CARE", 0).matches(types, method)) { serialize = method }
            if (FlowFunctionSpec("deserialize", name, ["DataModel"], name, "NOT_CARE", 0).matches(types, method)) { deserialize = method }
        }
        if (serialize == ARENA_INVALID_ID || deserialize == ARENA_INVALID_ID) { continue }
        let serial = pkg.GetBody(serialize) ?? continue
        let deserial = shells.get(deserialize) ?? continue
        if (serial.RootGroup() == ARENA_INVALID_ID) { continue }
        let check = SerializationFlowCheck(findings, pkg, deserial.GetDebugLocation())
        walkFlow(serial, serial.RootGroup(), { expr => check.collect(serial, expr) })
        check.checkFunction(deserialize)
    }
}

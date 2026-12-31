package cjlint

import cjcj::chir.*
import std.collection.*

private let flowPrimitiveTypes = buildFlowPrimitiveTypes()

func flowTypeName(types: ChirTypeReader, input: ChirTypeId): String {
    let id = flowBaseType(types, input)
    if (id == ARENA_INVALID_ID) { return "" }
    let row = types.ReadType(id)
    if (row.defId != ARENA_INVALID_ID) { return flowString(types, types.ReadDefinition(row.defId).sourceName) }
    return flowPrimitiveTypes.get(row.kind) ?? ""
}

private func buildFlowPrimitiveTypes(): HashMap<UInt8, String> {
    let names = HashMap<UInt8, String>()
    for (kind in [TypeKind.TYPE_INT8, TypeKind.TYPE_INT16, TypeKind.TYPE_INT32, TypeKind.TYPE_INT64,
        TypeKind.TYPE_INT_NATIVE, TypeKind.TYPE_UINT8, TypeKind.TYPE_UINT16, TypeKind.TYPE_UINT32, TypeKind.TYPE_UINT64,
        TypeKind.TYPE_UINT_NATIVE, TypeKind.TYPE_FLOAT16, TypeKind.TYPE_FLOAT32, TypeKind.TYPE_FLOAT64, TypeKind.TYPE_RUNE,
        TypeKind.TYPE_BOOLEAN, TypeKind.TYPE_UNIT, TypeKind.TYPE_NOTHING, TypeKind.TYPE_VOID, TypeKind.TYPE_TUPLE,
        TypeKind.TYPE_FUNC, TypeKind.TYPE_RAWARRAY, TypeKind.TYPE_VARRAY, TypeKind.TYPE_CPOINTER, TypeKind.TYPE_CSTRING,
        TypeKind.TYPE_GENERIC, TypeKind.TYPE_THIS, TypeKind.TYPE_BOXTYPE]) {
        names[UInt8(TypeKindIndex(kind))] = TypeKindName(kind)
    }
    return names
}

func flowReturnType(types: ChirTypeReader, signature: ChirTypeId): ChirTypeId {
    types.TypeArgument(signature, types.ReadType(signature).argLen - 1)
}

func flowReturnSlot(body: ChirBodyReader, value: ValId): Bool {
    if (ArenaValueTag(value) != ARENA_LOCAL) { return false }
    return body.ReadValue(value).meta == 1
}

class FlowFunctionSpec {
    let name: String
    let parent: String
    let params: Array<String>
    let result: String
    let packageName: String
    let destination: Int64

    init(name: String, parent: String, params: Array<String>, result: String, packageName: String, destination: Int64) {
        this.name = name
        this.parent = parent
        this.params = params
        this.result = result
        this.packageName = packageName
        this.destination = destination
    }

    func matches(types: ChirTypeReader, id: FuncId): Bool {
        if (id == ARENA_INVALID_ID) { return false }
        let function = types.ReadFunction(id)
        if (flowString(types, function.sourceName) != name ||
            (packageName != "NOT_CARE" && packageName != flowString(types, function.packageName))) { return false }
        if (parent != "NOT_CARE" && parent != "ANY_TYPE") {
            let owner = if (function.owner == ARENA_INVALID_ID) { "" } else {
                flowString(types, types.ReadDefinition(function.owner).sourceName)
            }
            if (owner != parent) { return false }
        }
        let signature = function.signature
        if (signature == ARENA_INVALID_ID) { return false }
        let returned = flowTypeName(types, flowReturnType(types, signature))
        if (result != "NOT_CARE" && result != "ANY_TYPE" && result != returned) { return false }
        if (result == "ANY_TYPE" && returned.isEmpty()) { return false }
        let count = Int64(types.ReadType(signature).argLen) - 1
        for (index in 0..min(params.size, count)) {
            if (params[index] == "NOT_CARE") { return true }
            if (params[index] != "ANY_TYPE" && params[index] != flowTypeName(types, types.TypeArgument(signature, UInt32(index)))) {
                return false
            }
        }
        return params.size == count
    }
}

func argumentOrdinal(position: Int64): String {
    let lastTwo = position % 100
    if (lastTwo >= 11 && lastTwo <= 13) { return "${position}th" }
    return match (position % 10) {
        case 1 => "${position}st"
        case 2 => "${position}nd"
        case 3 => "${position}rd"
        case _ => "${position}th"
    }
}

class ExternalFlowCheck {
    let findings: ArrayList<Finding>
    let globals = HashSet<GlobalId>()
    let returnDiagnostics = HashSet<String>()

    init(findings: ArrayList<Finding>) { this.findings = findings }

    func returns(body: ChirBodyReader, block: BlockId): Bool {
        var expr = body.ReadBlock(block).firstExpr
        while (expr != ARENA_INVALID_ID) {
            let kind = flowKind(body, expr)
            if (kind == ExprKind.EXIT ||
                (kind == ExprKind.STORE && flowReturnSlot(body, body.Operand(expr, 1)))) { return true }
            expr = body.ReadLink(expr).next
        }
        return false
    }

    func successors(body: ChirBodyReader, block: BlockId, result: HashSet<BlockId>): Unit {
        let pending = ArrayList<BlockId>([block])
        while (!pending.isEmpty()) {
            let current = pending.remove(at: pending.size - 1)
            if (current == ARENA_INVALID_ID || !result.add(current)) { continue }
            let term = body.ReadBlock(current).lastExpr
            if (term == ARENA_INVALID_ID) { continue }
            for (index in body.FirstSuccessor(term)..body.OperandCount(term)) {
                pending.add(flowSuccessor(body, term, index))
            }
        }
    }

    func decontaminate(body: ChirBodyReader, value: ValId, result: HashSet<BlockId>): Unit {
        let visited = HashSet<ValId>()
        let pending = ArrayList<ValId>([value])
        while (!pending.isEmpty()) {
            let current = pending.remove(at: pending.size - 1)
            if (current == ARENA_INVALID_ID || !visited.add(current)) { continue }
            for (index in 0..body.ReadValue(current).userLen) {
                let expr = body.User(current, index)
                if (flowKind(body, expr) == ExprKind.BRANCH) {
                    if (body.Operand(expr, 0) != current) { continue }
                    let first = body.FirstSuccessor(expr)
                    let yes = flowSuccessor(body, expr, first)
                    let no = flowSuccessor(body, expr, first + 1)
                    if (returns(body, yes)) { successors(body, no, result) }
                    if (returns(body, no)) { successors(body, yes, result) }
                } else {
                    pending.add(flowResult(body, expr))
                }
            }
        }
    }

    func tainted(body: ChirBodyReader, state: HashSet<ValId>, value: ValId): Bool {
        return state.contains(value) ||
            (ArenaValueTag(value) == ARENA_GLOBAL && globals.contains(body.ReadValue(value).meta))
    }

    func destination(body: ChirBodyReader, expr: ExprId, args: Array<ValId>, spec: FlowFunctionSpec): ValId {
        if (spec.destination == -1) { return flowResult(body, expr) }
        if (spec.destination > 0 && spec.destination <= args.size) { return args[spec.destination - 1] }
        return ARENA_INVALID_ID
    }

    func analyze(body: ChirFuncArena, entry: BlockId, initializeGlobals: Bool): Unit {
        let types = body.Types()
        let sources = HashMap<ExprId, ValId>()
        let propagation = HashMap<ExprId, ValId>()
        walkFlow(body, body.ReadBlock(entry).group, { expr =>
            let callee = flowCallee(body, expr)
            if (callee == ARENA_INVALID_ID) { return }
            for (spec in flowSources) {
                if (spec.matches(types, callee)) {
                    sources[expr] = destination(body, expr, flowArgs(body, expr), spec)
                    return
                }
            }
            for (spec in flowPropagation) {
                if (spec.matches(types, callee)) {
                    propagation[expr] = destination(body, expr, flowArgs(body, expr), spec)
                    return
                }
            }
        }, nested: false)
        let guarded = HashMap<ValId, HashSet<BlockId>>()
        flowMay<ValId>(body, entry, HashSet<ValId>(), { state, expr =>
            if (let Some(result) <- sources.get(expr)) {
                if (result != ARENA_INVALID_ID) {
                    state.add(result)
                    state.add(flowLoadedFrom(body, result))
                }
                return
            }
            if (let Some(result) <- propagation.get(expr)) {
                var marked = false
                for (arg in flowArgs(body, expr)) { if (tainted(body, state, arg)) { marked = true } }
                if (marked && result != ARENA_INVALID_ID) {
                    state.add(result)
                    state.add(flowLoadedFrom(body, result))
                }
                return
            }
            let kind = flowKind(body, expr)
            if (kind == ExprKind.STORE || kind == ExprKind.STORE_ELEMENT_REF) {
                let value = body.Operand(expr, 0)
                let target = body.Operand(expr, 1)
                if (tainted(body, state, value)) { state.add(target) }
                else if (kind == ExprKind.STORE) { state.remove(target) }
            } else if (kind == ExprKind.LOAD || kind == ExprKind.FIELD || kind == ExprKind.TUPLE || flowCast(kind)) {
                let result = flowResult(body, expr)
                if (result != ARENA_INVALID_ID) {
                    for (index in 0..body.FirstSuccessor(expr)) {
                        if (tainted(body, state, body.Operand(expr, index))) { state.add(result) }
                    }
                }
            }
        }, { state, expr =>
            let kind = flowKind(body, expr)
            if (kind == ExprKind.STORE && tainted(body, state, body.Operand(expr, 0))) {
                let target = body.Operand(expr, 1)
                if (initializeGlobals && ArenaValueTag(target) == ARENA_GLOBAL) { globals.add(body.ReadValue(target).meta) }
                if (!initializeGlobals && flowReturnSlot(body, target)) {
                    var location = flowLocation(body, expr)
                    if (location.GetBeginPos().IsZero()) {
                        let term = body.ReadBlock(body.ReadLink(expr).parent).lastExpr
                        if (term != ARENA_INVALID_ID) { location = flowLocation(body, term) }
                    }
                    if (location.GetBeginPos().IsZero()) { location = flowValueLocation(body, body.Operand(expr, 0)) }
                    let key = "${location.GetFileID()}:${location.GetBeginPos().line}:${location.GetBeginPos().column}"
                    if (!returnDiagnostics.contains(key)) {
                        returnDiagnostics.add(key)
                        flowEmit(findings, location, "G_CHK_01_illegal_return", [])
                    }
                }
            }
            let callee = flowCallee(body, expr)
            if (initializeGlobals || callee == ARENA_INVALID_ID || sources.contains(expr) || propagation.contains(expr)) { return }
            let function = types.ReadFunction(callee)
            let name = flowString(types, function.sourceName)
            let member = function.defined && !flowAttr((function.attrBits, function.attrHigh), Attribute.STATIC) &&
                (function.owner != ARENA_INVALID_ID || function.kind == UInt8(FuncKindIndex(FuncKind.LAMBDA)))
            let args = flowArgs(body, expr)
            for (index in 0..args.size) {
                let value = args[index]
                if (!tainted(body, state, value)) { continue }
                let root = flowLoadedFrom(body, value)
                if (!guarded.contains(root)) {
                    let blocks = HashSet<BlockId>()
                    decontaminate(body, root, blocks)
                    guarded[root] = blocks
                }
                if (guarded[root].contains(body.ReadLink(expr).parent)) { continue }
                let position = if (member) { index } else { index + 1 }
                flowEmit(findings, flowLocation(body, expr), "G_CHK_01_illegal_func_arg",
                    [name, "the ${argumentOrdinal(position)} argument is untrusted, we can't deliver it outter."])
            }
        })
    }

    func run(pkg: ChirArenaPackage, bodies: ArrayList<ChirFuncArena>): Unit {
        let types = pkg.typeArena
        let initializers = HashSet<FuncId>()
        for (id in pkg.globals) {
            let global = types.ReadGlobal(id)
            if (global.initializerKind == 2) { initializers.add(global.initializer) }
        }
        for (body in bodies) {
            if (initializers.contains(body.FunctionId())) { analyze(body, flowEntry(body), true) }
        }
        for (body in bodies) {
            if (flowGenerated(types, types.ReadFunction(body.FunctionId()))) { continue }
            for (group in 0u32..body.GroupCount()) {
                let entry = body.ReadGroup(group).entry
                if (entry != ARENA_INVALID_ID) { analyze(body, entry, false) }
            }
        }
    }
}

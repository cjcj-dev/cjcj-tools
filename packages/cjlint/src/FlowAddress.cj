package cjlint

import cjcj::chir.*
import std.collection.*

class FlowValueRef {
    let body: ChirBodyReader
    let value: ValId
    init(body: ChirBodyReader, value: ValId) {
        this.body = body
        this.value = value
    }
}

class FlowAddress {
    let root: FlowValueRef
    let path: Array<UInt64>
    init(root: FlowValueRef, path: Array<UInt64>) {
        this.root = root
        this.path = path
    }
    func globalId(): GlobalId {
        if (ArenaValueTag(root.value) == ARENA_GLOBAL) { return root.body.ReadValue(root.value).meta }
        return ARENA_INVALID_ID
    }
    func key(): String {
        let global = globalId()
        var result = if (global != ARENA_INVALID_ID) { "global/${global}" } else {
            "${root.body.FunctionId()}/${root.value}"
        }
        for (index in path) { result += ".${index}" }
        return result
    }
}

func flowIndexPath(body: ChirBodyReader, expr: ExprId): Array<UInt64> {
    let span = body.Payload(expr)
    return Array<UInt64>(Int64(span.len), { index => body.WordAt(span, UInt32(index)) })
}

func flowCast(kind: ExprKind): Bool {
    return kind == ExprKind.NUMERIC_CAST || kind == ExprKind.CLASS_STATIC_CAST ||
        kind == ExprKind.CAST_TO_GENERIC || kind == ExprKind.CAST_TO_CONCRETE ||
        kind == ExprKind.UNBOX_TO_REF || kind == ExprKind.UNBOX_TO_VALUE ||
        kind == ExprKind.TRY_NUMERIC_CAST
}

// Resolve a lifted lambda's receiver back to the caller's environment and the
// captured values stored in its fields. Each value ID remains scoped to its body.
class FlowAddresses {
    var aliases = HashMap<String, FlowAddress>()

    func bind(target: ChirBodyReader, caller: ChirBodyReader, args: Array<ValId>): HashMap<String, FlowAddress> {
        let previous = aliases
        let next = HashMap<String, FlowAddress>()
        for ((key, address) in previous) { next[key] = address }
        let group = target.ReadGroup(target.RootGroup())
        let params = ArenaSpan(start: group.paramStart, len: group.paramLen)
        for (index in 0..min(Int64(params.len), args.size)) {
            let param = target.IdAt(params, UInt32(index))
            let binding = resolve(caller, args[index], [])
            if (binding.root.value == ARENA_INVALID_ID ||
                binding.root.body.FunctionId() != target.FunctionId() || binding.root.value != param) {
                next["${target.FunctionId()}/${param}"] = binding
            }
        }
        aliases = next
        return previous
    }

    func resolve(body: ChirBodyReader, value: ValId, path: Array<UInt64>): FlowAddress {
        var currentBody = body
        var current = value
        var currentPath = path
        let visited = HashSet<UInt64>()
        while (current != ARENA_INVALID_ID &&
            visited.add((UInt64(currentBody.FunctionId()) << 32) | UInt64(current))) {
            if (let Some(alias) <- aliases.get("${currentBody.FunctionId()}/${current}")) {
                currentBody = alias.root.body
                current = alias.root.value
                currentPath = alias.path.concat(currentPath)
                continue
            }
            let expr = flowDef(currentBody, current)
            if (expr != ARENA_INVALID_ID) {
                let kind = flowKind(currentBody, expr)
                if (kind == ExprKind.LOAD || flowCast(kind)) {
                    current = currentBody.Operand(expr, 0)
                    continue
                }
                if (kind == ExprKind.GET_ELEMENT_REF || kind == ExprKind.FIELD) {
                    currentPath = flowIndexPath(currentBody, expr).concat(currentPath)
                    current = currentBody.Operand(expr, 0)
                    continue
                }
            }
            if (!currentPath.isEmpty()) {
                let capture = capturedValue(currentBody, current, currentPath[0])
                if (capture != ARENA_INVALID_ID) {
                    current = capture
                    currentPath = currentPath[1..]
                    continue
                }
            }
            return FlowAddress(FlowValueRef(currentBody, current), currentPath)
        }
        return FlowAddress(FlowValueRef(body, ARENA_INVALID_ID), [])
    }

    private func capturedValue(body: ChirBodyReader, value: ValId, index: UInt64): ValId {
        let types = body.Types()
        let def = flowTypeDef(types, flowType(body, value))
        if (def == ARENA_INVALID_ID || !flowEnvironment(types.ReadDefinition(def), types)) { return ARENA_INVALID_ID }
        for (i in 0..body.ReadValue(value).userLen) {
            let store = body.User(value, i)
            if (flowKind(body, store) != ExprKind.STORE_ELEMENT_REF || body.Operand(store, 1) != value) { continue }
            let field = flowIndexPath(body, store)
            if (field.size == 1 && field[0] == index) { return body.Operand(store, 0) }
        }
        return ARENA_INVALID_ID
    }
}

func flowMemberCount(types: ChirTypeReader, def: DefId): UInt64 {
    if (def == ARENA_INVALID_ID) { return 0 }
    let row = types.ReadDefinition(def)
    return UInt64(row.members.len) + flowMemberCount(types, flowTypeDef(types, row.superClass))
}

func flowMemberWithId(types: ChirTypeReader, def: DefId, index: UInt64): Option<(UInt32, ArenaMemberSlot)> {
    var count = flowMemberCount(types, def)
    if (index >= count) { return None }
    var owner = def
    while (owner != ARENA_INVALID_ID) {
        let row = types.ReadDefinition(owner)
        let inherited = count - UInt64(row.members.len)
        if (index >= inherited) {
            let member = types.DeclarationIdAt(row.members, UInt32(index - inherited))
            return Some((member, types.ReadMember(member)))
        }
        owner = flowTypeDef(types, row.superClass)
        count = inherited
    }
    return None
}

func flowMember(types: ChirTypeReader, def: DefId, index: UInt64): Option<ArenaMemberSlot> {
    flowMemberWithId(types, def, index).map({ entry => entry[1] })
}

func flowEnvironment(def: DefSlot, types: ChirTypeReader): Bool {
    let name = flowString(types, def.name)
    return name.startsWith("$Cl") || name.startsWith("@$Cl")
}

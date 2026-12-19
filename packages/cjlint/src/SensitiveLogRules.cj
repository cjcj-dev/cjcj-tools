package cjlint

import cjcj::chir.*
import cjcj::chir.opt.ArenaConstAnalysis
import std.collection.*

func flowSubtype(types: ChirTypeReader, id: DefId, name: String, packageName: String): Bool {
    let visited = HashSet<DefId>()
    let pending = ArrayList<DefId>([id])
    while (!pending.isEmpty()) {
        let current = pending.remove(at: pending.size - 1)
        if (current == ARENA_INVALID_ID || !visited.add(current)) { continue }
        let def = types.ReadDefinition(current)
        if (flowString(types, def.sourceName) == name && flowString(types, def.packageName) == packageName) { return true }
        for (parents in [def.parents, def.extendInterfaces]) {
            for (index in 0..parents.len) {
                pending.add(flowTypeDef(types, types.DeclarationIdAt(parents, index)))
            }
        }
        pending.add(flowTypeDef(types, def.superClass))
    }
    return false
}

func flowLogLevel(body: ChirBodyReader, value: ValId): Bool {
    let root = flowLoadedFrom(body, value)
    return ArenaValueTag(root) == ARENA_GLOBAL && flowValueName(body, root) != "OFF"
}

func flowLogArgument(body: ChirBodyReader, expr: ExprId): ValId {
    let callee = flowCallee(body, expr)
    if (callee == ARENA_INVALID_ID) { return ARENA_INVALID_ID }
    let types = body.Types()
    let function = types.ReadFunction(callee)
    let name = flowString(types, function.sourceName)
    if (!["trace", "debug", "info", "warn", "error", "log"].contains(name)) { return ARENA_INVALID_ID }
    if (function.signature == ARENA_INVALID_ID || flowTypeName(types, flowReturnType(types, function.signature)) != "Unit") {
        return ARENA_INVALID_ID
    }
    let args = flowArgs(body, expr)
    let index = if (name == "log") { 2 } else { 1 }
    if (args.size <= index || (name == "log" && !flowLogLevel(body, args[1]))) { return ARENA_INVALID_ID }
    if (!flowSubtype(types, function.owner, "Logger", "stdx.log") &&
        !flowSubtype(types, flowTypeDef(types, flowType(body, args[0])), "Logger", "stdx.log")) {
        return ARENA_INVALID_ID
    }
    return args[index]
}

func flowKnownString(body: ChirBodyReader, strings: HashMap<ValId, String>, value: ValId): Option<String> {
    if (let Some(text) <- flowLiteral(body, value)) { return Some(text) }
    return strings.get(value)
}

func flowConcat(body: ChirBodyReader, expr: ExprId): Bool {
    let callee = flowCallee(body, expr)
    if (callee == ARENA_INVALID_ID || body.FirstSuccessor(expr) != 3) { return false }
    let types = body.Types()
    let function = types.ReadFunction(callee)
    return flowString(types, function.sourceName) == "+" && flowString(types, function.packageName) == "std.core" &&
        function.signature != ARENA_INVALID_ID && flowTypeName(types, flowReturnType(types, function.signature)) == "String"
}

func flowStringTransfer(body: ChirBodyReader, concatenations: HashSet<ExprId>, state: HashMap<ValId, String>, expr: ExprId): Unit {
    let kind = flowKind(body, expr)
    let result = flowResult(body, expr)
    var target = result
    var text: Option<String> = None
    if (kind == ExprKind.STORE) {
        target = body.Operand(expr, 1)
        text = flowKnownString(body, state, body.Operand(expr, 0))
    } else if (kind == ExprKind.LOAD) {
        text = state.get(body.Operand(expr, 0))
    } else if (concatenations.contains(expr)) {
        if ((let Some(left) <- flowKnownString(body, state, body.Operand(expr, 1))) &&
            (let Some(right) <- flowKnownString(body, state, body.Operand(expr, 2)))) {
            text = Some(left + right)
        }
    }
    if (target == ARENA_INVALID_ID) { return }
    if (let Some(value) <- text) { state[target] = value } else { state.remove(target) }
}

func flowDefinitelyContains(body: ChirBodyReader, concatenations: HashSet<ExprId>, state: HashMap<ValId, String>,
    value: ValId, keyword: String): Bool {
    if (let Some(text) <- flowKnownString(body, state, value)) { return text.contains(keyword) }
    let expr = flowDef(body, value)
    if (!concatenations.contains(expr)) { return false }
    // A known fragment can contain a keyword on its own. An unknown fragment
    // cannot be removed to form a new match across its boundaries.
    return flowDefinitelyContains(body, concatenations, state, body.Operand(expr, 1), keyword) ||
        flowDefinitelyContains(body, concatenations, state, body.Operand(expr, 2), keyword)
}

func checkSensitiveLogs(findings: ArrayList<Finding>, bodies: ArrayList<ChirFuncArena>, settings: JsonValue): Unit {
    let keywords = settingStrings(settings, "SensitiveKeyword")
    for (body in bodies) {
        let logs = HashMap<ExprId, ValId>()
        let concatenations = HashSet<ExprId>()
        walkFlow(body, body.RootGroup(), { expr =>
            let argument = flowLogArgument(body, expr)
            if (argument != ARENA_INVALID_ID) { logs[expr] = argument }
            if (flowConcat(body, expr)) { concatenations.add(expr) }
        })
        if (logs.isEmpty()) { continue }
        // Scalar facts determine executable edges. String facts meet at CFG
        // joins and are discarded when incoming literal values disagree.
        let constants = ArenaConstAnalysis(body)
        let groups = HashSet<GroupId>()
        for ((expr, _) in logs) { groups.add(body.ReadBlock(body.ReadLink(expr).parent).group) }
        for (group in groups) {
            let entry = body.ReadGroup(group).entry
            if (entry == ARENA_INVALID_ID || !constants.Reached(entry)) { continue }
            flowForward<HashMap<ValId, String>>(body, entry, HashMap<ValId, String>(), { state =>
                let result = HashMap<ValId, String>()
                for ((value, text) in state) { result[value] = text }
                return result
            }, { target, other =>
                let removed = ArrayList<ValId>()
                for ((value, text) in target) {
                    if (let Some(next) <- other.get(value)) { if (next == text) { continue } }
                    removed.add(value)
                }
                for (value in removed) { target.remove(value) }
                return !removed.isEmpty()
            }, { block, next =>
                let target = constants.ResolvedTarget(block)
                return constants.Reached(next) && (target == ARENA_INVALID_ID || target == next)
            }, { state, expr => flowStringTransfer(body, concatenations, state, expr) }, { state, expr =>
                if (let Some(value) <- logs.get(expr)) {
                    let emitted = HashSet<String>()
                    for (keyword in keywords) {
                        if (!keyword.isEmpty() && !emitted.contains(keyword) &&
                            flowDefinitelyContains(body, concatenations, state, value, keyword)) {
                            emitted.add(keyword)
                            flowEmit(findings, flowLocation(body, expr), "G_OTH_01_log_sensitive_information", [keyword])
                        }
                    }
                }
            })
        }
    }
}

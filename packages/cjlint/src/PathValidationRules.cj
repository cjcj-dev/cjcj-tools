package cjlint

import cjcj::chir.*
import std.collection.*

func flowPathValue(body: ChirBodyReader, value: ValId): Bool {
    let types = body.Types()
    let def = flowTypeDef(types, flowType(body, value))
    if (def == ARENA_INVALID_ID) { return false }
    let row = types.ReadDefinition(def)
    return flowString(types, row.sourceName) == "Path" && flowString(types, row.packageName) == "std.fs"
}

func flowLoadedFrom(body: ChirBodyReader, value: ValId): ValId {
    let expr = flowDef(body, value)
    if (expr != ARENA_INVALID_ID && flowKind(body, expr) == ExprKind.LOAD) { return body.Operand(expr, 0) }
    return value
}

func checkPathFunction(findings: ArrayList<Finding>, body: ChirFuncArena, settings: JsonValue,
    parameters: HashSet<UInt32>, canonicalize: Bool): Unit {
    let types = body.Types()
    let group = body.ReadGroup(body.RootGroup())
    let params = ArenaSpan(start: group.paramStart, len: group.paramLen)
    let initial = HashSet<ValId>()
    for (index in parameters) {
        if (index < params.len) {
            let value = body.IdAt(params, index)
            if (flowPathValue(body, value)) { initial.add(value) }
        }
    }
    if (initial.isEmpty()) { return }
    let verify = HashSet<ExprId>()
    let canonical = HashSet<ExprId>()
    walkFlow(body, body.RootGroup(), { expr =>
        let callee = flowCallee(body, expr)
        if (flowFunctionMatches(types, callee, settings, "VerifyFunc")) { verify.add(expr) }
        if (flowFunctionMatches(types, callee, settings, "CanonicalizeFunc")) { canonical.add(expr) }
    }, nested: false)
    flowMay<ValId>(body, group.entry, initial, { state, expr =>
        if (flowInlineAsmSideEffecting(body, expr)) {
            // Arbitrary memory effects invalidate path facts. `pure`/`nomem`
            // asm remains transparent and keeps the validated-value state.
            state.clear()
            return
        }
        let result = flowResult(body, expr)
        if (canonical.contains(expr)) {
            if (result != ARENA_INVALID_ID) {
                if (canonicalize) { state.remove(result) }
                else {
                    for (arg in flowArgs(body, expr)) {
                        if (state.contains(arg)) { state.add(result) }
                    }
                }
            }
        } else if (!canonicalize && verify.contains(expr)) {
            for (arg in flowArgs(body, expr)) {
                state.remove(arg)
                state.remove(flowLoadedFrom(body, arg))
            }
        }
        let kind = flowKind(body, expr)
        if (kind == ExprKind.STORE) {
            let value = body.Operand(expr, 0)
            let target = body.Operand(expr, 1)
            let _ = if (state.contains(value)) { state.add(target) } else { state.remove(target) }
        } else if (kind == ExprKind.LOAD && result != ARENA_INVALID_ID) {
            let _ = if (state.contains(body.Operand(expr, 0))) { state.add(result) } else { state.remove(result) }
        }
    }, { state, expr =>
        if (flowCallee(body, expr) == ARENA_INVALID_ID) { return }
        if (canonicalize && !verify.contains(expr)) { return }
        if (!canonicalize && (verify.contains(expr) || canonical.contains(expr))) { return }
        for (value in flowArgs(body, expr)) {
            if (!state.contains(value) || !flowPathValue(body, value)) { continue }
            let debug = flowDebug(body, value)
            let name = if (debug == ARENA_INVALID_ID) { flowValueName(body, value) } else { flowDebugName(body, debug) }
            flowEmit(findings, flowLocation(body, expr),
                if (canonicalize) { "G_CHK_03_without_canonicalize" } else { "G_CHK_03_without_verify" }, [name])
        }
    })
}

func pathConsumers(body: ChirBodyReader, value: ValId, consumers: HashMap<FuncId, HashSet<UInt32>>,
    visited: HashSet<ValId>): Unit {
    if (visited.contains(value)) { return }
    visited.add(value)
    for (index in 0..body.ReadValue(value).userLen) {
        let expr = body.User(value, index)
        let callee = flowCallee(body, expr)
        if (callee != ARENA_INVALID_ID) {
            let args = flowArgs(body, expr)
            for (arg in 0..args.size) {
                if (args[arg] != value) { continue }
                if (!consumers.contains(callee)) { consumers[callee] = HashSet<UInt32>() }
                consumers[callee].add(UInt32(arg))
            }
        } else if (flowKind(body, expr) == ExprKind.STORE && body.Operand(expr, 0) == value) {
            pathConsumers(body, body.Operand(expr, 1), consumers, visited)
        } else if (flowKind(body, expr) == ExprKind.LOAD) {
            let result = flowResult(body, expr)
            if (result != ARENA_INVALID_ID) { pathConsumers(body, result, consumers, visited) }
        }
    }
}

func checkPathValidation(findings: ArrayList<Finding>, pkg: ChirArenaPackage, bodies: ArrayList<ChirFuncArena>,
    settings: JsonValue): Unit {
    let consumers = HashMap<FuncId, HashSet<UInt32>>()
    for (body in bodies) {
        let function = pkg.typeArena.ReadFunction(body.FunctionId())
        if (flowGenerated(pkg.typeArena, function) || flowGeneric(pkg.typeArena, function)) { continue }
        walkFlow(body, body.RootGroup(), { expr =>
            if (flowFunctionMatches(pkg.typeArena, flowCallee(body, expr), settings, "ExternalDateFunc")) {
                let result = flowResult(body, expr)
                if (result != ARENA_INVALID_ID) { pathConsumers(body, result, consumers, HashSet<ValId>()) }
            }
        })
    }
    for ((callee, parameters) in consumers) {
        if (let Some(body) <- pkg.GetBody(callee)) {
            if (body.RootGroup() == ARENA_INVALID_ID || flowEntry(body) == ARENA_INVALID_ID) { continue }
            checkPathFunction(findings, body, settings, parameters, true)
            checkPathFunction(findings, body, settings, parameters, false)
        }
    }
}

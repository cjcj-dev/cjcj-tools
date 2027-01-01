package cjlint

import cjcj::chir.*
import std.collection.*
import std.sort.sort

func flowSyncMutexType(types: ChirTypeReader, ty: ChirTypeId): Bool {
    let id = flowTypeDef(types, ty)
    if (id == ARENA_INVALID_ID) { return false }
    let definition = types.ReadDefinition(id)
    return flowString(types, definition.packageName) == "std.sync" &&
        ["Mutex", "ReentrantMutex"].contains(flowString(types, definition.sourceName))
}

class SharedLocation {
    let name: String
    let key: String
    let location: DebugLocation

    init(name: String, key: String, location: DebugLocation) {
        this.name = name
        this.key = key
        this.location = location
    }
}

class SpawnMutexCheck {
    let findings: ArrayList<Finding>
    let pkg: ChirArenaPackage
    let source: FlowSourceInfo
    let addresses = FlowAddresses()
    let targets = HashMap<String, SharedLocation>()
    let writes = HashSet<String>()
    let unlocked = HashMap<String, HashMap<String, DebugLocation>>()
    let locked = HashMap<String, HashMap<String, HashMap<String, DebugLocation>>>()
    let mutexes = HashMap<String, SharedLocation>()

    init(findings: ArrayList<Finding>, pkg: ChirArenaPackage, source: FlowSourceInfo) {
        this.findings = findings
        this.pkg = pkg
        this.source = source
    }

    func describe(address: FlowAddress): SharedLocation {
        let types = pkg.typeArena
        let body = address.root.body
        let value = address.root.value
        let debug = flowDebug(body, value)
        var name = if (debug == ARENA_INVALID_ID) { flowValueName(body, value) } else { flowDebugName(body, debug) }
        var location = if (debug == ARENA_INVALID_ID) { flowValueLocation(body, value) } else { flowLocation(body, debug) }
        let global = address.globalId()
        if (global != ARENA_INVALID_ID) {
            let row = types.ReadGlobal(global)
            let globalLoc = source.globalLocation(pkg, global)
            if (!globalLoc.IsInvalidPos()) { location = globalLoc }
            if (row.owner != ARENA_INVALID_ID && flowAttr((row.attrBits, row.attrHigh), Attribute.STATIC)) {
                name = flowString(types, types.ReadDefinition(row.owner).sourceName) + "." + name
            }
        }
        var def = flowTypeDef(types, flowType(body, value))
        for (index in address.path) {
            let (memberId, member) = flowMemberWithId(types, def, index) ?? break
            if (name == "this") {
                let memberLoc = source.memberLocation(pkg, memberId)
                if (!memberLoc.IsInvalidPos()) { location = memberLoc }
            }
            name += "." + flowString(types, member.name)
            def = flowTypeDef(types, member.typeId)
        }
        return SharedLocation(name, address.key(), location)
    }

    func shared(body: ChirBodyReader, block: BlockId, address: FlowAddress): Bool {
        if (address.globalId() != ARENA_INVALID_ID) { return true }
        if (address.path.isEmpty()) { return false }
        if (address.root.body.FunctionId() != body.FunctionId()) { return true }
        let def = flowDef(body, address.root.value)
        if (def == ARENA_INVALID_ID) { return ArenaValueTag(address.root.value) == ARENA_PARAMETER }
        return body.ReadBlock(body.ReadLink(def).parent).group != body.ReadBlock(block).group
    }

    func access(variable: SharedLocation, position: DebugLocation, mutex: Option<SharedLocation>, write: Bool): Unit {
        let key = variable.key
        targets[key] = variable
        if (write) { writes.add(key) }
        let pos = if (position.GetBeginPos().line == 0) { variable.location } else { position }
        let posKey = pos.GetAbsPath() + ":${pos.GetBeginPos().line}:${pos.GetBeginPos().column}"
        if (let Some(lock) <- mutex) {
            mutexes[lock.key] = lock
            if (!locked.contains(key)) { locked[key] = HashMap<String, HashMap<String, DebugLocation>>() }
            if (!locked[key].contains(lock.key)) { locked[key][lock.key] = HashMap<String, DebugLocation>() }
            locked[key][lock.key][posKey] = pos
        } else {
            if (!unlocked.contains(key)) { unlocked[key] = HashMap<String, DebugLocation>() }
            unlocked[key][posKey] = pos
        }
    }

    func visitFunction(id: FuncId, body: ChirBodyReader, args: Array<ValId>, incoming: (Bool, Option<SharedLocation>),
        seen: HashSet<String>, active: HashSet<FuncId>): Unit {
        if (active.contains(id)) { return }
        let target = match (pkg.GetBody(id)) {
            case Some(value) => value
            case None => return
        }
        if (target.RootGroup() == ARENA_INVALID_ID || flowEntry(target) == ARENA_INVALID_ID) { return }
        active.add(id)
        let previous = addresses.bind(target, body, args)
        try { visit(target, flowEntry(target), incoming, seen, active) }
        finally {
            addresses.aliases = previous
            active.remove(id)
        }
    }

    func visit(body: ChirBodyReader, block: BlockId, incoming: (Bool, Option<SharedLocation>), seen: HashSet<String>,
        active: HashSet<FuncId>): Unit {
        let pending = ArrayList<(BlockId, Bool, Option<SharedLocation>)>([(block, incoming[0], incoming[1])])
        while (!pending.isEmpty()) {
            let (current, unknownLock, mutex) = pending.remove(at: pending.size - 1)
            let lockKey = if (let Some(lock) <- mutex) { lock.key } else { if (unknownLock) { "unknown" } else { "unlocked" } }
            if (current == ARENA_INVALID_ID || !seen.add("${body.FunctionId()}/${current}/" + lockKey)) { continue }
            visitBlock(body, current, (unknownLock, mutex), pending, seen, active)
        }
    }

    private func visitBlock(body: ChirBodyReader, block: BlockId, lock: (Bool, Option<SharedLocation>),
        pending: ArrayList<(BlockId, Bool, Option<SharedLocation>)>, seen: HashSet<String>, active: HashSet<FuncId>): Unit {
        var unknownLock = lock[0]
        var mutex = lock[1]
        let types = pkg.typeArena
        let row = body.ReadBlock(block)
        var expr = row.firstExpr
        while (expr != ARENA_INVALID_ID) {
            let kind = flowKind(body, expr)
            let callee = flowCallee(body, expr)
            if (callee != ARENA_INVALID_ID) {
                let fn = types.ReadFunction(callee)
                let name = flowString(types, fn.sourceName)
                let args = flowArgs(body, expr)
                // flowCallee resolves both direct Mutex calls and dynamic Lock dispatch.
                if (args.size == 1 && (name == "lock" || name == "unlock") &&
                    fn.signature != ARENA_INVALID_ID && flowTypeName(types, flowReturnType(types, fn.signature)) == "Unit" &&
                    (flowSubtype(types, fn.owner, "Lock", "std.sync") ||
                        flowSubtype(types, fn.owner, "Mutex", "std.sync") ||
                        flowSubtype(types, fn.owner, "ReentrantMutex", "std.sync"))) {
                    let address = addresses.resolve(body, args[0], [])
                    if (name == "lock") {
                        unknownLock = address.root.value == ARENA_INVALID_ID
                        mutex = if (unknownLock) { None } else { Some(describe(address)) }
                    } else if (let Some(held) <- mutex) {
                        if (address.root.value != ARENA_INVALID_ID && held.key == address.key()) { mutex = None }
                    } else {
                        unknownLock = false
                    }
                }
                if (fn.kind == UInt8(FuncKindIndex(FuncKind.LAMBDA))) {
                    visitFunction(callee, body, args, (unknownLock, mutex), seen, active)
                }
            }
            if (kind == ExprKind.STORE || kind == ExprKind.STORE_ELEMENT_REF) {
                let path = if (kind == ExprKind.STORE) { Array<UInt64>() } else { flowIndexPath(body, expr) }
                let address = addresses.resolve(body, body.Operand(expr, 1), path)
                if (!unknownLock && address.root.value != ARENA_INVALID_ID && shared(body, block, address)) { access(describe(address), flowLocation(body, expr), mutex, true) }
            } else if (kind == ExprKind.LOAD) {
                let value = body.Operand(expr, 0)
                let result = flowResult(body, expr)
                let intermediate = result != ARENA_INVALID_ID && body.ReadValue(result).userLen == 1 &&
                    flowKind(body, body.User(result, 0)) == ExprKind.GET_ELEMENT_REF
                if (!intermediate && !flowAttr(body.ValueAttributes(value), Attribute.READONLY) &&
                    !flowSyncMutexType(types, flowType(body, value))) {
                    let address = addresses.resolve(body, value, [])
                    if (!unknownLock && address.root.value != ARENA_INVALID_ID && shared(body, block, address)) { access(describe(address), flowLocation(body, expr), mutex, false) }
                }
            }
            expr = body.ReadLink(expr).next
        }
        let term = row.lastExpr
        if (term != ARENA_INVALID_ID) {
            for (index in body.FirstSuccessor(term)..body.OperandCount(term)) {
                pending.add((flowSuccessor(body, term, index), unknownLock, mutex))
            }
        }
    }

    func closureValue(body: ChirBodyReader, value: ValId): Unit {
        if (ArenaValueTag(value) == ARENA_FUNCTION) {
            visitFunction(body.ReadValue(value).meta, body, [], (false, None), HashSet<String>(), HashSet<FuncId>())
            return
        }
        let expr = flowDef(body, value)
        if (expr != ARENA_INVALID_ID) {
            let kind = flowKind(body, expr)
            if (flowCast(kind)) { closureValue(body, body.Operand(expr, 0)); return }
            if (kind == ExprKind.LAMBDA) {
                let groups = body.OwnedGroups(expr)
                for (index in 0..groups.len) {
                    let entry = body.ReadGroup(body.IdAt(groups, index)).entry
                    if (entry != ARENA_INVALID_ID) { visit(body, entry, (false, None), HashSet<String>(), HashSet<FuncId>()) }
                }
                return
            }
        }
        let types = pkg.typeArena
        let id = flowTypeDef(types, flowType(body, value))
        if (id == ARENA_INVALID_ID) { return }
        let methods = types.ReadDefinition(id).methods
        for (index in 0..methods.len) {
            let method = types.DeclarationIdAt(methods, index)
            let name = flowString(types, types.ReadFunction(method).sourceName)
            if (name == "$GenericVirtualFunc" || name == "$InstVirtualFunc") {
                visitFunction(method, body, [value], (false, None), HashSet<String>(), HashSet<FuncId>())
            }
        }
    }

    func run(bodies: ArrayList<ChirFuncArena>): Unit {
        let constructor = FlowFunctionSpec("init", "Future", ["Future", "NOT_CARE"], "ANY_TYPE", "std.core", 0)
        for (body in bodies) {
            walkFlow(body, body.RootGroup(), { expr =>
                if (constructor.matches(pkg.typeArena, flowCallee(body, expr))) {
                    let args = flowArgs(body, expr)
                    if (args.size >= 2) { closureValue(body, args[1]) }
                }
            })
        }
        for ((key, positions) in unlocked) {
            if (!writes.contains(key)) { continue }
            let lines = HashSet<UInt32>(); var first: Option<DebugLocation> = None
            for ((_, pos) in positions) {
                lines.add(pos.GetBeginPos().line)
                if (let Some(current) <- first) {
                    if (pos.GetBeginPos().line < current.GetBeginPos().line ||
                        (pos.GetBeginPos().line == current.GetBeginPos().line && pos.GetBeginPos().column < current.GetBeginPos().column)) { first = pos }
                } else { first = pos }
            }
            let sorted = lines.toArray(); sort(sorted); var text = ""
            for (line in sorted) { text += "${line}," }
            if (let Some(location) <- first) {
                flowEmit(findings, location, "P_02_no_mutex", [targets[key].name, text])
            }
        }
        for ((key, locks) in locked) {
            if (locks.size <= 1) { continue }
            var tips = ""; var complete = true
            for ((lockKey, positions) in locks) {
                let line = mutexes[lockKey].location.GetBeginPos().line
                if (line == 0) { complete = false; break }
                for ((_, pos) in positions) { tips += "'" + targets[key].name + "' used in line ${pos.GetBeginPos().line} is protected by mutex in line ${line}, " }
            }
            if (complete) { flowEmit(findings, targets[key].location, "P_02_diff_mutex", [tips]) }
        }
    }
}

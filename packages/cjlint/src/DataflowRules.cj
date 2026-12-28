package cjlint

import cjcj::chir.*
import cjcj::chir.opt.ArenaDataflowFramework
import cjcj::basic.Position as SourcePosition
import std.collection.*

let dataflowRuleIds = ["G.FIO.01", "G.CHK.03", "G.CHK.01", "G.OTH.01", "G.VAR.01", "G.SER.03", "P.02"]

func flowString(types: ChirTypeReader, id: StrId): String {
    if (id == ARENA_INVALID_ID) { return "" }
    return types.ReadString(id)
}

func flowUnprefixedName(types: ChirTypeReader, id: StrId): String {
    let name = flowString(types, id)
    return if (name.startsWith("@") || name.startsWith("%")) { name[1..] } else { name }
}

func flowAttr(bits: (UInt64, UInt64), attr: Attribute): Bool {
    let index = AttributeIndex(attr)
    let word = if (index < 64) { bits[0] } else { bits[1] }
    return (word & (1u64 << UInt64(index % 64))) != 0
}

func flowKind(body: ChirBodyReader, expr: ExprId): ExprKind { ArenaExprKind(body.ReadExpr(expr).kind) }
func flowResult(body: ChirBodyReader, expr: ExprId): ValId { body.ReadExpr(expr).result }
func flowLocation(body: ChirBodyReader, expr: ExprId): DebugLocation { body.DecodeLocation(body.ReadExpr(expr).packedLoc) }
func flowValueLocation(body: ChirBodyReader, value: ValId): DebugLocation { body.DecodeLocation(body.ValueLocation(value)) }
func flowDef(body: ChirBodyReader, value: ValId): ExprId { body.ReadValue(value).defExpr }
func flowType(body: ChirBodyReader, value: ValId): ChirTypeId { body.ReadValue(value).typeId }

func flowBaseType(types: ChirTypeReader, ty: ChirTypeId): ChirTypeId {
    var base = ty
    while (base != ARENA_INVALID_ID && types.ReadType(base).kind == UInt8(TypeKindIndex(TypeKind.TYPE_REFTYPE))) {
        base = types.TypeArgument(base, 0)
    }
    return base
}

func flowTypeDef(types: ChirTypeReader, ty: ChirTypeId): DefId {
    let base = flowBaseType(types, ty)
    return if (base == ARENA_INVALID_ID) { ARENA_INVALID_ID } else { types.ReadType(base).defId }
}

func flowValueName(body: ChirBodyReader, value: ValId): String {
    let types = body.Types()
    let tag = ArenaValueTag(value)
    if (tag == ARENA_GLOBAL) { return flowString(types, types.ReadGlobal(body.ReadValue(value).meta).sourceName) }
    if (tag == ARENA_FUNCTION) { return flowString(types, types.ReadFunction(body.ReadValue(value).meta).sourceName) }
    return flowString(types, body.ValueNames(value)[1])
}

func flowDebug(body: ChirBodyReader, value: ValId): ExprId {
    let visited = HashSet<ValId>()
    var current = value
    while (current != ARENA_INVALID_ID && visited.add(current)) {
        let debug = body.GetDebugExpr(current)
        if (debug != ARENA_INVALID_ID) { return debug }
        let expr = flowDef(body, current)
        if (expr == ARENA_INVALID_ID || flowKind(body, expr) != ExprKind.LOAD) { break }
        current = body.Operand(expr, 0)
    }
    return ARENA_INVALID_ID
}

func flowDebugName(body: ChirBodyReader, expr: ExprId): String {
    flowString(body.Types(), UInt32(body.WordAt(body.Payload(expr), 0)))
}

func flowInlineAsmMayWriteMemory(body: ChirBodyReader, expr: ExprId): Bool {
    if (flowKind(body, expr) != ExprKind.INLINE_ASM) { return false }
    let flags = body.WordAt(body.Payload(expr), 2)
    return (flags & INLINE_ASM_FLAG_SIDE_EFFECT) != 0u64 &&
        (flags & (INLINE_ASM_FLAG_PURE | INLINE_ASM_FLAG_NOMEM | INLINE_ASM_FLAG_READONLY)) == 0u64
}

func flowCallee(body: ChirBodyReader, expr: ExprId): FuncId {
    match (flowKind(body, expr)) {
        case ExprKind.APPLY | ExprKind.TRY_APPLY | ExprKind.INVOKE | ExprKind.TRY_INVOKE |
            ExprKind.INVOKESTATIC | ExprKind.TRY_INVOKESTATIC =>
            let callee = body.Operand(expr, 0)
            return if (ArenaValueTag(callee) == ARENA_FUNCTION) { body.ReadValue(callee).meta } else { ARENA_INVALID_ID }
        case _ => return ARENA_INVALID_ID
    }
}

func flowArgs(body: ChirBodyReader, expr: ExprId): Array<ValId> {
    if (flowKind(body, expr) == ExprKind.INLINE_ASM) {
        return Array<ValId>(Int64(body.OperandCount(expr)), { index => body.Operand(expr, UInt32(index)) })
    }
    let first = match (flowKind(body, expr)) {
        case ExprKind.INVOKESTATIC | ExprKind.TRY_INVOKESTATIC => 2u32
        case _ => 1u32
    }
    Array<ValId>(Int64(body.FirstSuccessor(expr) - first), { index => body.Operand(expr, first + UInt32(index)) })
}

func flowLiteral(body: ChirBodyReader, value: ValId): Option<String> {
    var literal = value
    let expr = flowDef(body, value)
    if (expr != ARENA_INVALID_ID && flowKind(body, expr) == ExprKind.CONSTANT) { literal = body.Operand(expr, 0) }
    if (ArenaValueTag(literal) != ARENA_LITERAL) { return None }
    let constant = body.Types().ReadConstant(body.ReadValue(literal).meta)
    if (constant.kind != UInt8(LiteralKindIndex(LiteralKind.STRING))) { return None }
    return Some(body.Types().ReadString(UInt32(constant.bits)))
}

func flowEmit(findings: ArrayList<Finding>, location: DebugLocation, kind: String, args: Array<String>): Unit {
    if (location.IsInvalidPos() || location.GetAbsPath().isEmpty()) { return }
    let begin = location.GetBeginPos()
    let end = location.GetEndPos()
    findings.add(Finding(location.GetAbsPath(), SourcePosition(UInt64(location.GetFileID()), Int64(begin.line), Int64(begin.column)),
        SourcePosition(UInt64(location.GetFileID()), Int64(end.line), Int64(end.column)), kind, args))
}

func flowBlock(body: ChirBodyReader, block: BlockId, action: (ExprId) -> Unit): Unit {
    var expr = body.ReadBlock(block).firstExpr
    while (expr != ARENA_INVALID_ID) {
        action(expr)
        expr = body.ReadLink(expr).next
    }
}

func walkFlow(body: ChirBodyReader, group: GroupId, action: (ExprId) -> Unit, nested!: Bool = true): Unit {
    let row = body.ReadGroup(group)
    let blocks = ArenaSpan(start: row.blockStart, len: row.blockLen)
    for (index in 0..blocks.len) {
        flowBlock(body, body.IdAt(blocks, index), { expr =>
            action(expr)
            if (nested) {
                let children = body.OwnedGroups(expr)
                for (i in 0..children.len) { walkFlow(body, body.IdAt(children, i), action) }
            }
        })
    }
}

func flowSuccessor(body: ChirBodyReader, expr: ExprId, operand: UInt32): BlockId {
    body.ReadValue(body.Operand(expr, operand)).meta
}

func flowEntry(body: ChirBodyReader): BlockId { body.ReadGroup(body.RootGroup()).entry }

func flowGeneric(types: ChirTypeReader, function: FuncSlot): Bool {
    if (flowAttr((function.attrBits, function.attrHigh), Attribute.GENERIC_INSTANTIATED)) { return true }
    if (function.owner == ARENA_INVALID_ID) { return false }
    let owner = types.ReadDefinition(function.owner)
    return flowAttr((owner.attrBits, owner.attrHigh), Attribute.GENERIC_INSTANTIATED)
}

func flowGenerated(types: ChirTypeReader, function: FuncSlot): Bool {
    flowString(types, function.name).startsWith("@_CGV")
}

func flowFunctionMatches(types: ChirTypeReader, id: FuncId, settings: JsonValue, category: String): Bool {
    if (id == ARENA_INVALID_ID) { return false }
    let function = types.ReadFunction(id)
    let parent = if (function.owner == ARENA_INVALID_ID) { "" } else {
        flowString(types, types.ReadDefinition(function.owner).sourceName)
    }
    let list = settings.field(category)
    if (list.kind != "array") { fail(category + " must be an array") }
    for (item in list.items) {
        if (item.field("name").text() == flowString(types, function.sourceName) && item.field("parent").text() == parent &&
            item.field("lib").text() == flowString(types, function.packageName)) { return true }
    }
    return false
}

func flowBodies(pkg: ChirArenaPackage): ArrayList<ChirFuncArena> {
    let imported = HashSet<FuncId>()
    for (id in pkg.srcCodeImportedFuncs) { imported.add(id) }
    let bodies = ArrayList<ChirFuncArena>()
    for (id in 0u32..pkg.FunctionCount()) {
        if (imported.contains(id)) { continue }
        if (let Some(body) <- pkg.GetBody(id)) {
            if (body.RootGroup() != ARENA_INVALID_ID && flowEntry(body) != ARENA_INVALID_ID) { bodies.add(body) }
        }
    }
    return bodies
}

// Missing incoming facts represent unreachable blocks. Evaluate findings after
// the transfer reaches a fixed point so loop and branch visits do not emit twice.
func flowForward<T>(body: ChirBodyReader, entry: BlockId, initial: T,
    copy: (T) -> T, join: (T, T) -> Bool, edge: (BlockId, BlockId) -> Bool,
    transfer: (T, ExprId) -> Unit, observe: (T, ExprId) -> Unit): Unit {
    let framework = ArenaDataflowFramework(body)
    let incoming = HashMap<BlockId, T>()
    incoming[entry] = initial
    framework.Solve({ block =>
        let facts = incoming.get(block) ?? return
        let outgoing = copy(facts)
        flowBlock(body, block, { expr => transfer(outgoing, expr) })
        let term = body.ReadBlock(block).lastExpr
        if (term == ARENA_INVALID_ID || !body.IsTerminator(term)) { return }
        for (index in body.FirstSuccessor(term)..body.OperandCount(term)) {
            let next = flowSuccessor(body, term, index)
            if (!edge(block, next)) { continue }
            if (let Some(target) <- incoming.get(next)) {
                if (join(target, outgoing)) { framework.Schedule(next) }
            } else {
                incoming[next] = copy(outgoing)
                framework.Schedule(next)
            }
        }
    })
    for (rank in 0..framework.OrderCount()) {
        let block = framework.BlockAt(rank)
        if (let Some(facts) <- incoming.get(block)) {
            let state = copy(facts)
            flowBlock(body, block, { expr =>
                observe(state, expr)
                transfer(state, expr)
            })
        }
    }
}

func flowMay<T>(body: ChirBodyReader, entry: BlockId, initial: HashSet<T>,
    transfer: (HashSet<T>, ExprId) -> Unit, observe: (HashSet<T>, ExprId) -> Unit): Unit where T <: Hashable & Equatable<T> {
    flowForward<HashSet<T>>(body, entry, initial, { facts =>
        let result = HashSet<T>()
        for (fact in facts) { result.add(fact) }
        return result
    }, { target, other =>
        let size = target.size
        for (fact in other) { target.add(fact) }
        return size != target.size
    }, { _, _ => true }, transfer, observe)
}

func runDataflowRules(selected: HashSet<String>, findings: ArrayList<Finding>, pkg: ChirArenaPackage,
    config: String, source: FlowSourceInfo): Unit {
    let bodies = flowBodies(pkg)
    if (selected.contains("P.02")) { SpawnMutexCheck(findings, pkg, source).run(bodies) }
    if (selected.contains("G.SER.03")) { checkSerializationFlow(findings, pkg, source) }
    if (selected.contains("G.VAR.01")) { ImmutableCheck(findings, source).run(pkg, bodies) }
    if (selected.contains("G.OTH.01")) { checkSensitiveLogs(findings, bodies, readJson(config + "/config/dataflow_rule_G_OTH_01.json")) }
    if (selected.contains("G.CHK.01")) { ExternalFlowCheck(findings).run(pkg, bodies) }
    if (selected.contains("G.FIO.01")) { checkTemporaryFiles(findings, pkg, source, bodies) }
    if (selected.contains("G.CHK.03")) { checkPathValidation(findings, pkg, bodies, readJson(config + "/config/dataflow_rule_G_CHK_03.json")) }
}

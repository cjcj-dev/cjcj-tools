package cjlint

import cjcj::chir.*
import cjcj::ast.{Node, Walker, VisitAction, ASTKind, PropDecl, VarDecl, FuncDecl, InlineAsmExpr, GlobalAsmDecl,
    AsmOperand, AsmOperandKind, ASM_OPT_NOMEM, ASM_OPT_READONLY}
import cjcj::ast.Attribute as AstAttribute
import cjcj::basic.Position as FlowPosition
import cjcj::chir.Position as ChirPosition
import std.collection.*
import std.fs.File as InputFile

class FlowSourceInfo {
    let unsafeRanges = ArrayList<(FlowPosition, FlowPosition)>()
    let properties = ArrayList<(String, PropDecl)>()
    let globalLocations = HashMap<String, DebugLocation>()
    let memberLocations = HashMap<String, DebugLocation>()
    let funcLocations = HashMap<String, DebugLocation>()
    let asmWrites = HashSet<String>()

    // A single output store still requires a mutable lvalue. Module assembly
    // loses its symbol references when lowered to text, so record them here too.
    func collectAsmWrites(operands: ArrayList<AsmOperand>, mayWriteMemory: Bool): Unit {
        for (operand in operands) {
            let expression = if (mayWriteMemory && operand.kind == AsmOperandKind.SYM) {
                operand.inExpr
            } else { operand.OutputExpr() }
            let expr = expression ?? continue
            let target = expr.GetTarget() ?? continue
            if (target is VarDecl) {
                let pos = target.begin
                asmWrites.add("${pos.fileID}:${pos.line}:${pos.column}")
            }
        }
    }
    func writtenByAsm(location: DebugLocation): Bool {
        if (asmWrites.isEmpty()) { return false }
        let pos = location.GetBeginPos()
        return asmWrites.contains("${location.GetFileID()}:${pos.line}:${pos.column}")
    }
    func toLocation(path: String, begin: FlowPosition, end: FlowPosition): DebugLocation {
        DebugLocation(path, UInt32(begin.fileID),
            ChirPosition(UInt32(begin.line), UInt32(begin.column)),
            ChirPosition(UInt32(end.line), UInt32(end.column)))
    }
    func collect(root: Node, path: String): Unit {
        Walker(root, visitPre: { node: Node =>
            if (let Some(property) <- (node as PropDecl)) { properties.add((path, property)) }
            if (node.astKind == ASTKind.BLOCK && node.TestAttr(AstAttribute.UNSAFE)) {
                unsafeRanges.add((node.begin, node.end)); return VisitAction.SKIP_CHILDREN
            }
            return VisitAction.WALK_CHILDREN
        }).Walk()
    }
    func collectDeclarations(root: Node, path: String): Unit {
        Walker(root, visitPre: { node: Node =>
            if (let Some(asm) <- (node as InlineAsmExpr)) {
                collectAsmWrites(asm.operands, !asm.HasOption(ASM_OPT_NOMEM | ASM_OPT_READONLY))
            } else if (let Some(asm) <- (node as GlobalAsmDecl)) {
                collectAsmWrites(asm.operands, true)
            }
            if (let Some(variable) <- (node as VarDecl)) {
                let loc = toLocation(path, variable.begin, variable.end)
                if (!variable.mangledName.isEmpty()) { globalLocations[variable.mangledName] = loc }
                if (!variable.TestAttr(AstAttribute.STATIC)) {
                    if (let Some(owner) <- variable.outerDecl) {
                        if (!owner.mangledName.isEmpty()) {
                            memberLocations["${owner.mangledName}/${variable.identifier.Val()}"] = loc
                        }
                    }
                }
            }
            if (let Some(function) <- (node as FuncDecl)) {
                if (!function.mangledName.isEmpty()) {
                    funcLocations[function.mangledName] = toLocation(path, function.begin, function.end)
                }
            }
            return VisitAction.WALK_CHILDREN
        }).Walk()
    }
    func globalLocation(pkg: ChirArenaPackage, id: GlobalId): DebugLocation {
        let loc = pkg.GlobalLocation(id)
        if (!loc.IsInvalidPos()) { return loc }
        let types = pkg.typeArena
        return globalLocations.get(flowUnprefixedName(types, types.ReadGlobal(id).name)) ?? loc
    }
    func memberLocation(pkg: ChirArenaPackage, memberId: UInt32): DebugLocation {
        let loc = pkg.MemberLocation(memberId)
        if (!loc.IsInvalidPos()) { return loc }
        let types = pkg.typeArena
        let member = types.ReadMember(memberId)
        if (member.owner == ARENA_INVALID_ID) { return loc }
        let ownerName = flowUnprefixedName(types, types.ReadDefinition(member.owner).name)
        return memberLocations.get("${ownerName}/${flowString(types, member.name)}") ?? loc
    }
    func functionLocation(pkg: ChirArenaPackage, id: FuncId): DebugLocation {
        let loc = pkg.FunctionLocation(id)
        if (!loc.IsInvalidPos()) { return loc }
        let types = pkg.typeArena
        return funcLocations.get(flowUnprefixedName(types, types.ReadFunction(id).name)) ?? loc
    }
    func propertyLocation(pkg: ChirArenaPackage, setterId: FuncId): DebugLocation {
        let types = pkg.typeArena
        let setter = types.ReadFunction(setterId)
        let mangled = flowUnprefixedName(types, setter.name)
        // This frontend leaves CHIR propLocation unset. Bind the actual mangled
        // setter to its retained typed AST property; no synthetic AST or range.
        for ((path, property) in properties) {
            for (accessor in property.setters) {
                if (accessor.mangledName == mangled) {
                    return toLocation(path, property.begin, property.end)
                }
            }
        }
        let location = types.DecodeFunctionLocation(setter.propLoc)
        return if (location.IsInvalidPos()) { functionLocation(pkg, setterId) } else { location }
    }
    func inUnsafe(location: DebugLocation): Bool {
        let pos = location.GetBeginPos()
        for ((begin, end) in unsafeRanges) {
            if (begin.fileID != UInt64(location.GetFileID())) { continue }
            if ((Int64(pos.line) > begin.line || (Int64(pos.line) == begin.line && Int64(pos.column) > begin.column)) &&
                (Int64(pos.line) < end.line || (Int64(pos.line) == end.line && Int64(pos.column) < end.column))) { return true }
        }
        return false
    }
    func derivedMacro(location: DebugLocation): Bool {
        let line = Int64(location.GetBeginPos().line)
        if (line <= 0 || location.GetFileID() == 0) { return false }
        let lines = String.fromUtf8(InputFile.readFrom(location.GetAbsPath())).split("\n")
        if (line > lines.size) { return false }
        let text = lines[line - 1].trimAscii()
        for (name in ["@Derive", "@DeriveExclude", "@DeriveInclude", "@DeriveOrder"]) {
            if (text.startsWith(name)) { return true }
        }
        return false
    }
}

class ImmutableCheck {
    let findings: ArrayList<Finding>
    let source: FlowSourceInfo
    let addresses = FlowAddresses()
    let writes = HashMap<String, Int64>()
    let memberWrites = HashMap<String, HashSet<UInt64>>()
    let changed = HashSet<String>()
    let calledSetters = HashSet<FuncId>()
    let genericSetterUsed = HashSet<DefId>()
    let locals = HashMap<String, (DebugLocation, String)>()

    init(findings: ArrayList<Finding>, source: FlowSourceInfo) {
        this.findings = findings
        this.source = source
    }

    func write(pkg: ChirArenaPackage, body: ChirBodyReader, expr: ExprId, address: FlowAddress): Unit {
        let root = FlowAddress(address.root, [])
        let global = root.globalId()
        let function = body.FunctionId()
        let types = pkg.typeArena
        let fn = types.ReadFunction(function)
        var initialization = false
        if (global != ARENA_INVALID_ID) {
            let declaration = types.ReadGlobal(global)
            // Literal globals are written by a generated per-file initializer.
            // Nonliteral globals name their own initializer in GlobalSlot.
            initialization = function == pkg.literalInit || function == pkg.initFunc ||
                (fn.kind == UInt8(FuncKindIndex(FuncKind.GLOBALVAR_INIT)) &&
                    (declaration.initializerKind == 1 || declaration.initializer == function))
        }
        if (!initialization) {
            let rootKey = root.key()
            writes[rootKey] = (writes.get(rootKey) ?? 0) + 1
        }
        if (address.path.isEmpty()) { return }
        var def = flowTypeDef(types, flowType(address.root.body, address.root.value))
        for (index in 0..address.path.size) {
            let field = address.path[index]
            let member = match (flowMember(types, def, field)) {
                case Some(value) => value
                case None => return
            }
            if (index == address.path.size - 1) {
                let declaration = types.ReadDefinition(member.owner).genericDecl
                let owner = if (declaration == ARENA_INVALID_ID) { member.owner } else { declaration }
                let fieldKey = "${owner}/${field}"
                // ExprId is body-local, and a lifted body can be scanned more than once.
                if (!memberWrites.contains(fieldKey)) { memberWrites[fieldKey] = HashSet<UInt64>() }
                let site = (UInt64(function) << 32) | UInt64(expr)
                memberWrites[fieldKey].add(site)
            } else {
                def = flowTypeDef(types, member.typeId)
            }
        }
    }

    func scan(pkg: ChirArenaPackage, body: ChirFuncArena, active: HashSet<FuncId>, bindings!: Bool = false): Unit {
        let id = body.FunctionId()
        if (active.contains(id)) { return }
        active.add(id)
        let types = pkg.typeArena
        walkFlow(body, body.RootGroup(), { expr =>
            let kind = flowKind(body, expr)
            if (kind == ExprKind.STORE || kind == ExprKind.STORE_ELEMENT_REF) {
                let target = body.Operand(expr, 1)
                if (kind == ExprKind.STORE_ELEMENT_REF) {
                    let def = flowTypeDef(types, flowType(body, target))
                    // The closure environment stores a reference to the capture.
                    // Writes through that reference target the capture's box.
                    if (def != ARENA_INVALID_ID && flowEnvironment(types.ReadDefinition(def), types)) { return }
                }
                let path = if (kind == ExprKind.STORE) { Array<UInt64>() } else { flowIndexPath(body, expr) }
                let address = addresses.resolve(body, target, path)
                if (address.root.value != ARENA_INVALID_ID && (!bindings || address.root.body.FunctionId() != id)) {
                    write(pkg, body, expr, address)
                }
            }
            if (flowInlineAsmMayWriteMemory(body, expr)) {
                for (operand in 0..body.OperandCount(expr)) {
                    let value = body.Operand(expr, UInt32(operand))
                    if (ArenaValueTag(value) == ARENA_GLOBAL) { continue }
                    let address = addresses.resolve(body, value, [])
                    if (address.root.value != ARENA_INVALID_ID) { changed.add(FlowAddress(address.root, []).key()) }
                }
            }
            let callee = flowCallee(body, expr)
            if (callee == ARENA_INVALID_ID) { return }
            let function = types.ReadFunction(callee)
            if (function.kind == UInt8(FuncKindIndex(FuncKind.SETTER))) {
                calledSetters.add(callee)
                if (function.owner != ARENA_INVALID_ID) {
                    let generic = types.ReadDefinition(function.owner).genericDecl
                    if (generic != ARENA_INVALID_ID) { genericSetterUsed.add(generic) }
                }
                let args = flowArgs(body, expr)
                if (!args.isEmpty() && !flowAttr((function.attrBits, function.attrHigh), Attribute.STATIC)) {
                    let address = addresses.resolve(body, args[0], [])
                    if (address.root.value != ARENA_INVALID_ID) { changed.add(FlowAddress(address.root, []).key()) }
                }
            }
            if (function.kind == UInt8(FuncKindIndex(FuncKind.LAMBDA)) && !active.contains(callee)) {
                if (let Some(target) <- pkg.GetBody(callee)) {
                    if (target.RootGroup() == ARENA_INVALID_ID) { return }
                    let previous = addresses.bind(target, body, flowArgs(body, expr))
                    try { scan(pkg, target, active, bindings: true) }
                    finally { addresses.aliases = previous }
                }
            }
        })
        active.remove(id)
    }

    func collectLocals(body: ChirFuncArena): Unit {
        walkFlow(body, body.RootGroup(), { expr =>
            if (flowKind(body, expr) != ExprKind.DEBUGEXPR) { return }
            let value = body.Operand(expr, 0)
            let result = flowResult(body, expr)
            if (ArenaValueTag(value) != ARENA_LOCAL || result == ARENA_INVALID_ID ||
                flowAttr(body.ValueAttributes(result), Attribute.READONLY) ||
                flowAttr(body.ValueAttributes(value), Attribute.READONLY)) { return }
            let location = flowLocation(body, expr)
            if (location.IsInvalidPos() || location.GetAbsPath().isEmpty() || source.inUnsafe(location)) { return }
            let address = addresses.resolve(body, value, [])
            if (address.root.value == ARENA_INVALID_ID) { return }
            let root = FlowAddress(address.root, [])
            locals[root.key()] = (location, flowDebugName(body, expr))
        })
    }

    func globalKey(types: ChirTypeReader, global: GlobalSlot, owner: DefId): String {
        "${owner}/" + flowString(types, global.sourceName)
    }

    func run(pkg: ChirArenaPackage, bodies: ArrayList<ChirFuncArena>): Unit {
        let types = pkg.typeArena
        for (body in bodies) {
            scan(pkg, body, HashSet<FuncId>())
            if (!flowGeneric(types, types.ReadFunction(body.FunctionId()))) { collectLocals(body) }
        }
        for ((key, (location, name)) in locals) {
            if ((writes.get(key) ?? 0) <= 1 && !changed.contains(key) && !source.writtenByAsm(location) &&
                !source.derivedMacro(location)) {
                flowEmit(findings, location, "G_VAR_01_prefer_immutable_var", [name])
            }
        }

        let setterKind = UInt8(FuncKindIndex(FuncKind.SETTER))
        for (id in pkg.definitions) {
            let definition = types.ReadDefinition(id)
            if (flowAttr((definition.attrBits, definition.attrHigh), Attribute.IMPORTED) ||
                flowAttr((definition.attrBits, definition.attrHigh), Attribute.PUBLIC) ||
                flowAttr((definition.attrBits, definition.attrHigh), Attribute.GENERIC_INSTANTIATED)) { continue }
            if (!genericSetterUsed.contains(id)) {
                for (m in 0..definition.methods.len) {
                    let setterId = types.DeclarationIdAt(definition.methods, m)
                    let setter = types.ReadFunction(setterId)
                    if (setter.kind != setterKind || calledSetters.contains(setterId)) { continue }
                    var name = flowString(types, setter.sourceName)
                    if (name.startsWith("$")) {
                        name = name[1..]
                        if (name.endsWith("set")) { name = name[..name.size - 3] }
                    }
                    flowEmit(findings, source.propertyLocation(pkg, setterId), "G_VAR_01_prefer_immutable_prop", [name])
                }
            }
            let inherited = flowMemberCount(types, flowTypeDef(types, definition.superClass))
            for (i in 0..definition.members.len) {
                let memberId = types.DeclarationIdAt(definition.members, i)
                let member = types.ReadMember(memberId)
                let loc = source.memberLocation(pkg, memberId)
                if (loc.IsInvalidPos() || loc.GetAbsPath().isEmpty() ||
                    flowAttr((member.attrBits, member.attrHigh), Attribute.READONLY)) { continue }
                let index = inherited + UInt64(i)
                if ((memberWrites.get("${id}/${index}")?.size ?? 0) <= 1 && !source.writtenByAsm(loc) &&
                    !source.derivedMacro(loc)) {
                    flowEmit(findings, loc, "G_VAR_01_prefer_immutable_member", [flowString(types, member.name)])
                }
            }
        }

        let importedGlobals = HashSet<GlobalId>()
        for (id in pkg.srcCodeImportedVars) { importedGlobals.add(id) }
        let genericChanged = HashSet<String>()
        for (id in pkg.globals) {
            let global = types.ReadGlobal(id)
            if (global.owner != ARENA_INVALID_ID && (writes.get("global/${id}") ?? 0) > 0) {
                let generic = types.ReadDefinition(global.owner).genericDecl
                if (generic != ARENA_INVALID_ID) { genericChanged.add(globalKey(types, global, generic)) }
            }
        }
        for (id in pkg.globals) {
            if (importedGlobals.contains(id)) { continue }
            let global = types.ReadGlobal(id)
            if (global.initializerKind == 0 ||
                flowAttr((global.attrBits, global.attrHigh), Attribute.IMPORTED)) { continue }
            let key = "global/${id}"
            if (flowAttr((global.attrBits, global.attrHigh), Attribute.READONLY) ||
                flowAttr((global.attrBits, global.attrHigh), Attribute.PUBLIC) ||
                changed.contains(key) || (writes.get(key) ?? 0) > 0) { continue }
            if (global.owner != ARENA_INVALID_ID) {
                let parent = types.ReadDefinition(global.owner)
                if (flowAttr((parent.attrBits, parent.attrHigh), Attribute.PUBLIC) ||
                    flowAttr((parent.attrBits, parent.attrHigh), Attribute.GENERIC_INSTANTIATED) ||
                    genericChanged.contains(globalKey(types, global, global.owner))) { continue }
            }
            let location = source.globalLocation(pkg, id)
            if (source.writtenByAsm(location)) { continue }
            flowEmit(findings, location, "G_VAR_01_prefer_immutable_var",
                [flowString(types, global.sourceName)])
        }
    }
}

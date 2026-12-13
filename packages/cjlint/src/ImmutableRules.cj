package cjlint

import cjcj::chir.*
import cjcj::ast.{Node, Walker, VisitAction, ASTKind, PropDecl}
import cjcj::ast.Attribute as AstAttribute
import cjcj::basic.Position as FlowPosition
import cjcj::chir.Position as ChirPosition
import std.collection.*
import std.fs.File as InputFile

class FlowSourceInfo {
    let unsafeRanges = ArrayList<(FlowPosition, FlowPosition)>()
    let properties = ArrayList<(String, PropDecl)>()
    func collect(root: Node, path: String): Unit {
        Walker(root, visitPre: { node: Node =>
            if (let Some(property) <- (node as PropDecl)) { properties.add((path, property)) }
            if (node.astKind == ASTKind.BLOCK && node.TestAttr(AstAttribute.UNSAFE)) {
                unsafeRanges.add((node.begin, node.end)); return VisitAction.SKIP_CHILDREN
            }
            return VisitAction.WALK_CHILDREN
        }).Walk()
    }
    func propertyLocation(setter: Function): DebugLocation {
        // This frontend leaves CHIR propLocation unset. Bind the actual mangled
        // setter to its retained typed AST property; no synthetic AST or range.
        for ((path, property) in properties) {
            for (accessor in property.setters) {
                if (accessor.mangledName == setter.GetIdentifierWithoutPrefix()) {
                    return DebugLocation(path, UInt32(property.begin.fileID),
                        ChirPosition(UInt32(property.begin.line), UInt32(property.begin.column)),
                        ChirPosition(UInt32(property.end.line), UInt32(property.end.column)))
                }
            }
        }
        let location = setter.GetPropLocation()
        return if (location.IsInvalidPos()) { setter.GetDebugLocation() } else { location }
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
                if (!bindings || address.root.body.FunctionId() != id) { write(pkg, body, expr, address) }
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
                    changed.add(FlowAddress(address.root, []).key())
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
            let root = FlowAddress(address.root, [])
            locals[root.key()] = (location, flowDebugName(body, expr))
        })
    }

    func globalKey(types: ChirTypeReader, global: GlobalSlot, owner: DefId): String {
        "${owner}/" + flowString(types, global.sourceName)
    }

    func run(pkg: ChirArenaPackage, declarations: Package, bodies: ArrayList<ChirFuncArena>): Unit {
        let types = pkg.typeArena
        for (body in bodies) {
            scan(pkg, body, HashSet<FuncId>())
            if (!flowGeneric(types, types.ReadFunction(body.FunctionId()))) { collectLocals(body) }
        }
        for ((key, (location, name)) in locals) {
            if ((writes.get(key) ?? 0) <= 1 && !changed.contains(key) && !source.derivedMacro(location)) {
                flowEmit(findings, location, "G_VAR_01_prefer_immutable_var", [name])
            }
        }

        let defs = HashMap<String, DefId>()
        for (id in pkg.definitions) { defs[flowString(types, types.ReadDefinition(id).name)] = id }
        for (definition in declarations.GetCurPkgCustomTypeDef()) {
            if (definition.TestAttr(Attribute.PUBLIC) || definition.TestAttr(Attribute.GENERIC_INSTANTIATED)) { continue }
            let id = defs.get(definition.GetIdentifier()) ?? continue
            if (!genericSetterUsed.contains(id)) {
                for (method in definition.GetMethods()) {
                    let setter = (method as Function) ?? continue
                    if (setter.GetFuncKind() != FuncKind.SETTER) { continue }
                    let setterId = pkg.FindFunctionId(setter) ?? continue
                    if (calledSetters.contains(setterId)) { continue }
                    var name = setter.GetSrcCodeIdentifier()
                    if (name.startsWith("$")) {
                        name = name[1..]
                        if (name.endsWith("set")) { name = name[..name.size - 3] }
                    }
                    flowEmit(findings, source.propertyLocation(setter), "G_VAR_01_prefer_immutable_prop", [name])
                }
            }
            let members = definition.GetAllInstanceVars()
            for (index in (members.size - definition.GetDirectInstanceVars().size)..members.size) {
                let member = members[index]
                if (member.loc.IsInvalidPos() || member.loc.GetAbsPath().isEmpty() || member.TestAttr(Attribute.READONLY)) { continue }
                if ((memberWrites.get("${id}/${index}")?.size ?? 0) <= 1 && !source.derivedMacro(member.loc)) {
                    flowEmit(findings, member.loc, "G_VAR_01_prefer_immutable_member", [member.name])
                }
            }
        }

        let globalIds = HashMap<String, GlobalId>()
        let genericChanged = HashSet<String>()
        for (id in pkg.globals) {
            let global = types.ReadGlobal(id)
            globalIds[flowString(types, global.name)] = id
            if (global.owner != ARENA_INVALID_ID && (writes.get("global/${id}") ?? 0) > 0) {
                let generic = types.ReadDefinition(global.owner).genericDecl
                if (generic != ARENA_INVALID_ID) { genericChanged.add(globalKey(types, global, generic)) }
            }
        }
        for (variable in declarations.GetGlobalVarsWithInit(includeSrcCodeImported: false)) {
            let id = globalIds.get(variable.GetIdentifier()) ?? continue
            let global = types.ReadGlobal(id)
            let key = "global/${id}"
            if (variable.TestAttr(Attribute.READONLY) || variable.TestAttr(Attribute.PUBLIC) ||
                changed.contains(key) || (writes.get(key) ?? 0) > 0) { continue }
            if (let Some(parent) <- variable.GetParentCustomTypeDef()) {
                if (parent.TestAttr(Attribute.PUBLIC) || parent.TestAttr(Attribute.GENERIC_INSTANTIATED) ||
                    genericChanged.contains(globalKey(types, global, global.owner))) { continue }
            }
            flowEmit(findings, variable.GetDebugLocation(), "G_VAR_01_prefer_immutable_var", [variable.GetSrcCodeIdentifier()])
        }
    }
}

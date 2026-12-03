package cjlint

import cjcj::chir.*
import std.collection.*

func fileOperation(body: ChirBodyReader, expr: ExprId): Option<(String, Bool, DebugLocation)> {
    let callee = flowCallee(body, expr)
    if (callee == ARENA_INVALID_ID) { return None }
    let types = body.Types()
    let function = types.ReadFunction(callee)
    let name = flowString(types, function.sourceName)
    let packageName = flowString(types, function.packageName)
    let create = (name == "init" && packageName == "std.fs" && function.owner != ARENA_INVALID_ID &&
        flowString(types, types.ReadDefinition(function.owner).sourceName) == "File") ||
        (name == "creat" && (packageName == "std.posix" || packageName == "std.os.posix"))
    let remove = name == "remove" && (packageName == "std.fs" || packageName == "std.os.posix" || packageName == "std.posix")
    if (!create && !remove) { return None }
    let args = flowArgs(body, expr)
    let index = if (name == "init") { 1 } else { 0 }
    if (index >= args.size) { return None }
    let value = args[index]
    let path = flowLiteral(body, value) ?? return None
    let lower = path.toAsciiLower()
    if (!lower.contains("tmp") && !lower.contains("temp")) { return None }
    let location = flowValueLocation(body, value)
    return (path, create, if (location.IsValid()) { location } else { flowLocation(body, expr) })
}

func temporaryFilesAtExit(body: ChirBodyReader, initial: HashSet<String>,
    action: (String, DebugLocation, DebugLocation) -> Unit, locations: HashMap<String, DebugLocation>): Unit {
    let operations = HashMap<ExprId, (String, Bool)>()
    walkFlow(body, body.RootGroup(), { expr =>
        if (let Some((path, create, location)) <- fileOperation(body, expr)) {
            operations[expr] = (path, create)
            if (create && !locations.contains(path)) { locations[path] = location }
        }
    }, nested: false)
    flowMay<String>(body, flowEntry(body), initial, { state, expr =>
        if (let Some((path, create)) <- operations.get(expr)) {
            if (create) { state.add(path) } else { state.remove(path) }
        }
    }, { state, expr =>
        if (flowKind(body, expr) == ExprKind.EXIT) {
            for (path in state) {
                if (let Some(location) <- locations.get(path)) { action(path, location, flowLocation(body, expr)) }
            }
        }
    })
}

func checkTemporaryFiles(findings: ArrayList<Finding>, pkg: ChirArenaPackage, declarations: Package,
    bodies: ArrayList<ChirFuncArena>): Unit {
    let defaults = HashMap<FuncId, HashSet<String>>()
    let positions = HashMap<FuncId, HashMap<String, DebugLocation>>()
    let ends = HashMap<FuncId, DebugLocation>()
    for (function in declarations.GetGlobalFunctionsRef()) {
        let id = pkg.FindFunctionId(function) ?? continue
        let location = function.GetDebugLocation()
        if (location.IsValid() && !location.GetEndPos().IsZero()) { ends[id] = location }
    }
    let helperKind = UInt8(FuncKindIndex(FuncKind.DEFAULT_PARAMETER_FUNC))
    for (function in declarations.GetGlobalFunctionsRef()) {
        if (function.GetFuncKind() != FuncKind.DEFAULT_PARAMETER_FUNC) { continue }
        let host = function.GetParamDftValHostFunc().flatMap({ fn => pkg.FindFunctionId(fn) }) ?? continue
        let body = pkg.FindFunctionId(function).flatMap({ id => pkg.GetBody(id) }) ?? continue
        if (body.RootGroup() == ARENA_INVALID_ID || flowEntry(body) == ARENA_INVALID_ID) { continue }
        if (!defaults.contains(host)) {
            defaults[host] = HashSet<String>()
            positions[host] = HashMap<String, DebugLocation>()
        }
        temporaryFilesAtExit(body, HashSet<String>(), { path, _, _ =>
            defaults[host].add(path)
            ()
        }, positions[host])
    }
    for (body in bodies) {
        let id = body.FunctionId()
        let function = pkg.typeArena.ReadFunction(id)
        if (function.kind == helperKind || flowGenerated(pkg.typeArena, function) || flowGeneric(pkg.typeArena, function)) { continue }
        temporaryFilesAtExit(body, defaults.get(id) ?? HashSet<String>(), { path, location, exit =>
            let begin = if (exit.GetBeginPos().IsZero()) {
                if (let Some(location) <- ends.get(id)) { location.GetEndPos() } else { exit.GetBeginPos() }
            } else { exit.GetBeginPos() }
            if (begin.IsZero()) { flowEmit(findings, location, "G_FIO_01_compile_add_return", [path]) }
            else { flowEmit(findings, location, "G_FIO_01", [path, begin.line.toString(), begin.column.toString()]) }
        }, positions.get(id) ?? HashMap<String, DebugLocation>())
    }
}

// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.fs.*
import std.env.*
import cjpm.util.tr
import cjpm.config.*

/*
 * Connects the directive protocol (build_script_protocol.cj) to the build: scripts run after dependency
 * resolution with producers first, so `DEP_*` metadata exists before a dependent's script starts, and
 * before packages are scanned. The collected directives are then added to the cjc command lines.
 */

const DIRECTIVE_HOOK = "pre-build"

// Directives of all packages of the current build. Keys are canonical module paths.
class BuildScriptRegistry {
    let outputs = HashMap<String, BuildScriptOutput>()
    private let dependencies = HashMap<String, ArrayList<String>>()
    // Producers come before their dependents.
    private let order = ArrayList<String>()

    func resetGraph(): Unit {
        dependencies.clear()
        order.clear()
    }

    // Must be called for the dependencies of a module before the module itself.
    func addModule(modulePath: String, directDependencies: ArrayList<String>): Unit {
        dependencies[modulePath] = directDependencies
        order.add(modulePath)
    }

    // The module itself followed by its transitive dependencies, dependents before producers as static
    // linking requires.
    func linkClosure(modulePath: String): ArrayList<String> {
        let reachable = HashSet<String>()
        let pending = ArrayList<String>([modulePath])
        while (let Some(current) <- pending.get(pending.size - 1)) {
            pending.remove(at: pending.size - 1)
            if (reachable.add(current)) {
                pending.add(all: dependencies.get(current) ?? ArrayList<String>())
            }
        }
        let closure = ArrayList<String>([modulePath])
        for (i in order.size - 1..=0 : -1 where reachable.contains(order[i]) && order[i] != modulePath) {
            closure.add(order[i])
        }
        return closure
    }

    func depMetadata(modulePath: String): ArrayList<(String, String, String)> {
        let result = ArrayList<(String, String, String)>()
        for (dependency in dependencies.get(modulePath) ?? ArrayList<String>()) {
            if (let Some(output) <- outputs.get(dependency) && !output.links.isEmpty()) {
                for ((key, value) in output.metadata) {
                    result.add((output.links, key, value))
                }
            }
        }
        return result
    }

    // Options of the package itself when it is compiled.
    func compileArgs(modulePath: String): ArrayList<String> {
        let args = cfgArgs(modulePath)
        if (let Some(output) <- outputs.get(modulePath)) {
            args.add(all: output.cjcArgs)
        }
        return args
    }

    func cfgArgs(modulePath: String): ArrayList<String> {
        let args = ArrayList<String>()
        if (let Some(output) <- outputs.get(modulePath)) {
            for ((key, value) in output.cjcCfgs) {
                args.add(all: ["--cfg", "${key}=${value}"])
            }
        }
        return args
    }

    // Native link options of the package and everything it depends on.
    func linkArgs(modulePath: String, target: String): ArrayList<String> {
        let args = ArrayList<String>()
        for (module in linkClosure(modulePath)) {
            if (let Some(output) <- outputs.get(module)) {
                args.add(all: linkArgsOf(output, target))
            }
        }
        return args
    }

    func allLinkArgs(target: String): ArrayList<String> {
        let args = ArrayList<String>()
        for (i in order.size - 1..=0 : -1) {
            if (let Some(output) <- outputs.get(order[i])) {
                args.add(all: linkArgsOf(output, target))
            }
        }
        return args
    }

    func linkInputStamps(modulePath: String): ArrayList<String> {
        let stamps = ArrayList<String>()
        for (module in linkClosure(modulePath)) {
            let output = outputs.get(module) ?? continue
            for ((_, dir) in output.linkSearches) {
                for ((_, name) in output.linkLibs) {
                    for (file in ["lib${name}.a", "lib${name}.so", "lib${name}.dylib", "${name}.lib"]) {
                        let path = Path(dir).join(file).toString()
                        if (fileExists(path)) {
                            stamps.add("cjpm-native-lib:${path}:${stampFile(path)}")
                        }
                    }
                }
            }
        }
        return stamps
    }
}

func linkArgsOf(output: BuildScriptOutput, target: String): ArrayList<String> {
    let args = ArrayList<String>()
    for ((kind, path) in output.linkSearches) {
        if (kind == "framework") {
            args.add(all: ["--link-option", "-F${path}"])
        } else {
            args.add(all: ["-L", path])
        }
    }
    let system = BuildScriptTarget(target)
    for ((kind, name) in output.linkLibs) {
        match (kind) {
            case "framework" => args.add(all: ["--link-option", "-framework", "--link-option", name])
            // GNU-style linkers prefer the shared library unless the archive is named explicitly.
            case "static" where system.isUnix && system.os != "macos" && system.os != "ios" =>
                args.add(all: ["-l", ":lib${name}.a"])
            case _ => args.add(all: ["-l", name])
        }
    }
    for (arg in output.linkArgs) {
        args.add(all: ["--link-option", arg])
    }
    return args
}

// Replaced while `[build-dependencies]` are built for the host, so both builds keep their own directives.
var buildScriptRegistry = BuildScriptRegistry()

// Set by commands which accept an explicit optimization level.
var buildScriptCliOptLevel: ?String = None

// Native libraries are built for the target and must not reach host tools of a cross build.
private func usesNativeLibs(compileTask: CompileTask): Bool {
    return crossCompileTarget.isEmpty() || compileTask.isCrossCompile
}

// Options contributed by build scripts to one cjc invocation.
func buildScriptTaskArgs(compileTask: CompileTask): ArrayList<String> {
    let args = ArrayList<String>()
    let modulePath = getCanonicalPath(compileTask.modulePath)
    if (compileTask.prevStageObj.isNone()) {
        args.add(all: buildScriptRegistry.compileArgs(modulePath))
    }
    let isLinked = match (compileTask.outputType) {
        case Exe | Dynamic => true
        case _ => false
    }
    if (isLinked && usesNativeLibs(compileTask)) {
        args.add(all: buildScriptRegistry.linkArgs(modulePath, compileTask.target))
    }
    return args
}

// Everything that has to recompile the package when it changes.
func buildScriptCacheOptions(compileTask: CompileTask): ArrayList<String> {
    let options = buildScriptTaskArgs(compileTask)
    let modulePath = getCanonicalPath(compileTask.modulePath)
    if (let Some(output) <- buildScriptRegistry.outputs.get(modulePath)) {
        options.add("cjpm-build-script:${output.runStamp}")
        for ((name, value) in output.cjcEnvs) {
            options.add("cjpm-build-script-env:${name}=${value}")
        }
    }
    if (compileTask.outputType != Obj) {
        options.add(all: buildScriptRegistry.linkInputStamps(modulePath))
    }
    let compiler = compileTool()
    if (compiler != COMPILE_TOOL) {
        options.add("cjpm-cjc:${compiler}:${stampFile(compiler)}")
    }
    return options
}

// `path` is the module directory or any source directory below it.
func addBuildScriptCjcEnv(envBuilder: EnvironmentBuilder, path: String): Unit {
    let fullPath = getCanonicalPath(path)
    var owner = ""
    for ((modulePath, _) in buildScriptRegistry.outputs) {
        // A nested module has the longer path.
        if ((fullPath == modulePath || fullPath.startsWith(modulePath + PATH_SPLIT_CHAR)) &&
            modulePath.size > owner.size) {
            owner = modulePath
        }
    }
    if (let Some(output) <- buildScriptRegistry.outputs.get(owner)) {
        envBuilder.replace("OUT_DIR", output.outDir)
        for ((name, value) in output.cjcEnvs) {
            envBuilder.replace(name, value)
        }
    }
}

// `--cfg` options as an option string for the dependency scan, which evaluates `@When` on imports.
func buildScriptCfgOptions(modulePath: String): String {
    let options = StringBuilder()
    if (let Some(output) <- buildScriptRegistry.outputs.get(getCanonicalPath(modulePath))) {
        for ((key, value) in output.cjcCfgs) {
            options.append(" --cfg=\"${key}=${value}\"")
        }
    }
    return options.toString()
}

// OUT_DIR belongs to the target directory. Commands without one (update, tree, clean) use the script cache.
func setBuildScriptOutDir(scriptConfig: ScriptConfig, targetDir: String): Unit {
    if (scriptConfig.isEmpty() || targetDir.isEmpty()) {
        return
    }
    scriptConfig.targetDir = getPath(getCanonicalPath(DIR_CURRENT), targetDir)
    scriptConfig.scriptOutDir = Path(scriptConfig.targetDir)
        .join(BUILD_SCRIPT_OUT_ROOT)
        .join(if (scriptConfig.isDebug) { "debug" } else { "release" })
        .join(Path(scriptConfig.scriptTargetDir).fileName)
        .join("out")
        .toString()
    scriptConfig.watchExcludes.add(getCanonicalPath(targetDir))
}

private let archiverPath: String = findArchiver()

private func findArchiver(): String {
    if (let Some(ar) <- getVariable("AR") && !ar.isEmpty()) {
        return ar
    }
    for (tool in ["ar", "llvm-ar"]) {
        try {
            let (found, output, _) = execWithOutput(WHICH, ArrayList<String>([tool]))
            let path = output.trimAscii().split("\n")[0].trimAscii()
            if (found && !path.isEmpty()) {
                return path
            }
        } catch (_: Exception) {
            continue
        }
    }
    return ""
}

func makeBuildScriptContext(scriptConfig: ScriptConfig): BuildScriptContext {
    if (scriptConfig.scriptOutDir.isEmpty()) {
        scriptConfig.scriptOutDir = Path(scriptConfig.scriptTargetDir).join("out").toString()
    }
    // OUT_DIR is documented to exist and to be absolute.
    createDirectory(scriptConfig.scriptOutDir)
    let inputs = BuildScriptInputs()
    inputs.outDir = getCanonicalPath(scriptConfig.scriptOutDir)
    inputs.targetDir = getCanonicalPath(scriptConfig.targetDir)
    inputs.host = targetConfigName
    inputs.target = if (scriptConfig.isCrossCompile) { crossCompileTarget } else { targetConfigName }
    inputs.numJobs = maxParallelSize.toString()
    inputs.optLevel = buildScriptOptLevel(buildScriptCliOptLevel, scriptConfig.compileOption, scriptConfig.isDebug)
    inputs.isDebug = scriptConfig.isDebug
    inputs.manifestDir = scriptConfig.modulePath
    inputs.links = scriptConfig.links
    inputs.pkgName = scriptConfig.packageName
    inputs.pkgVersion = scriptConfig.packageVersion
    inputs.cjc = state.cjcPath
    inputs.ar = archiverPath
    inputs.sdkRoot = getVariable("CANGJIE_HOME") ?? ""
    inputs.depMetadata.add(all: buildScriptRegistry.depMetadata(scriptConfig.modulePath))

    let context = BuildScriptContext(
        moduleName: scriptConfig.moduleName,
        manifestDir: scriptConfig.modulePath,
        scriptPath: scriptConfig.scriptPath,
        scriptExe: scriptConfig.scriptExe,
        links: scriptConfig.links,
        outDir: inputs.outDir,
        env: inputs.toEnv()
    )
    context.isVerbose = scriptConfig.isVerbose
    context.watchExcludes.add(all: scriptConfig.watchExcludes)
    return context
}

// Hooks of a directive script run only if its source names them, because a script written for the
// protocol usually ignores its arguments and would otherwise run again on every command.
func skipsHook(scriptConfig: ScriptConfig, hook: String): Bool {
    return scriptConfig.usesDirectives && (hook == DIRECTIVE_HOOK || !scriptConfig.scriptText.contains(hook))
}

func runDirectiveScript(scriptConfig: ScriptConfig): Bool {
    if (!prepareScriptExe(scriptConfig, "build")) {
        return false
    }
    let output = executeBuildScript(makeBuildScriptContext(scriptConfig)) { env =>
        execScript(scriptConfig, DIRECTIVE_HOOK, env)
    } ?? return false
    buildScriptRegistry.outputs[scriptConfig.modulePath] = output
    return true
}

// Older scripts run on every build; directives they happen to print are still honoured.
func registerHookDirectives(scriptConfig: ScriptConfig, context: BuildScriptContext, hook: String, text: String): Bool {
    let output = parseBuildScriptOutput(text)
    if (output.isEmpty()) {
        return true
    }
    for (message in output.warnings) {
        eprintln(tr("Warning: ${scriptConfig.moduleName}: ${message}", "警告：${scriptConfig.moduleName}：${message}"))
    }
    if (!reportBuildScriptErrors(scriptConfig.moduleName, output)) {
        return false
    }
    if (hook.startsWith("pre-")) {
        finishOutput(context, output)
        // There is no record, so the content of the directives identifies the run.
        output.runStamp = String.join(output.directives.toArray(), delimiter: "\n")
        buildScriptRegistry.outputs[scriptConfig.modulePath] = output
    }
    return true
}

extend DepModel {
    func runBuildScripts(): Bool {
        if (globalConfig.isSkipScript || globalConfig.resolveType == RESOLVE_CHECK) {
            return true
        }
        let modules = depAnalysisEngine.finalDepMap
        buildScriptRegistry.resetGraph()
        let names = producersFirst(ArrayList<String>(modules.keys())) { name =>
            directDependencies(modules[name].tomlInfo).filter { dep => modules.contains(dep) } |> collectArrayList
        }
        let linksOwners = HashMap<String, String>()
        for (name in names) {
            let tomlInfo = modules[name].tomlInfo
            if (tomlInfo.pkg.links.isEmpty()) {
                continue
            }
            if (let Some(owner) <- linksOwners.add(tomlInfo.pkg.links, name)) {
                eprintln(tr("Error: modules `${owner}` and `${name}` both declare `links = \"${tomlInfo.pkg.links}\"`",
                    "错误：模块 `${owner}` 与 `${name}` 都声明了 `links = \"${tomlInfo.pkg.links}\"`"))
                return false
            }
        }
        for (name in names) {
            let module = modules[name]
            let modulePath = getCanonicalPath(module.sourcePath)
            let dependencies = ArrayList<String>()
            for (dep in directDependencies(module.tomlInfo) where modules.contains(dep)) {
                dependencies.add(getCanonicalPath(modules[dep].sourcePath))
            }
            buildScriptRegistry.addModule(modulePath, dependencies)

            let scriptConfig = makeScriptConfigByToml(globalConfig.scriptDir, module.sourcePath, module.tomlInfo,
                globalConfig.isDebug, globalConfig.isVerbose, globalConfig.isCross) ?? return false
            if (scriptConfig.isEmpty() || !scriptConfig.usesDirectives) {
                continue
            }
            setBuildScriptOutDir(scriptConfig, globalConfig.targetDir)
            if (!createDirectory(globalConfig.scriptDir) || !runDirectiveScript(scriptConfig)) {
                return false
            }
            addNativeRuntimePaths(modulePath)
        }
        return true
    }

    // Shared libraries produced by the script have to be found by `cjpm run` and `cjpm test`.
    private func addNativeRuntimePaths(modulePath: String): Unit {
        let output = buildScriptRegistry.outputs.get(modulePath) ?? return ()
        for ((kind, path) in output.linkSearches where kind != "framework" && path.startsWith(output.outDir)) {
            globalConfig.ldPath.add(path)
        }
    }

    private func directDependencies(tomlInfo: TomlInfo): HashSet<String> {
        let names = HashSet<String>(tomlInfo.dependencies.keys())
        if (globalConfig.isTest) {
            names.add(all: tomlInfo.testDependencies.keys())
        }
        let target = if (globalConfig.isCross) { crossCompileTarget } else { targetConfigName }
        if (let Some(config) <- tomlInfo.targetConfigMap.get(target)) {
            names.add(all: config.commonTargetInfo.dependencies.keys())
            let profileInfo = if (globalConfig.isDebug) { config.debugTargetInfo } else { config.releaseTargetInfo }
            names.add(all: profileInfo.dependencies.keys())
        }
        return names
    }
}

// Depth-first order in which every module follows its dependencies. Cycles through test dependencies are cut.
func producersFirst(names: ArrayList<String>, dependenciesOf: (String) -> ArrayList<String>): ArrayList<String> {
    let result = ArrayList<String>()
    let visited = HashSet<String>()
    func visit(name: String): Unit {
        if (!visited.add(name)) {
            return
        }
        for (dependency in dependenciesOf(name)) {
            visit(dependency)
        }
        result.add(name)
    }
    for (name in names) {
        visit(name)
    }
    return result
}

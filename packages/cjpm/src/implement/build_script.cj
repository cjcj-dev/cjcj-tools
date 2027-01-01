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
import cjpm.util.Result

public func runScript(scriptConfig: ScriptConfig, step: BuildScriptStep, command: String): Bool {
    if (scriptConfig.isEmpty()) {
        return true
    }

    let hook = "${step}-${command}"
    if (skipsHook(scriptConfig, hook)) {
        // `cjpm update` refreshes the locked script dependencies by building the script.
        return step != Pre || command != "update" || prepareScriptExe(scriptConfig, command)
    }

    if (step == Pre && !prepareScriptExe(scriptConfig, command)) {
        return false
    }

    return runScriptExe(scriptConfig, hook)
}

// Compile the script for the host unless this process already did.
func prepareScriptExe(scriptConfig: ScriptConfig, command: String): Bool {
    // A backup left by another process is disk state, not proof that this
    // process has resolved its metadata or registered source restoration.
    let interrupted = scriptConfig.isRelocated && !RELOCATED_SCRIPT_MAP.contains(scriptConfig.scriptPath)
    if (interrupted) {
        try {
            rename(scriptConfig.scriptPath + ".bak", to: scriptConfig.scriptPath, overwrite: false)
            scriptConfig.isRelocated = false
        } catch (e: Exception) {
            eprintln(tr("${e.message}\nError: failed to restore interrupted build script ${scriptConfig.scriptPath}",
                "${e.message}\n错误：无法恢复被中断的构建脚本 ${scriptConfig.scriptPath}"))
            return false
        }
    }
    if (!scriptConfig.isRelocated &&
        !withHostCompiler({ =>
            buildScriptExe(scriptConfig, updateLocks: command == "update", forceRebuild: interrupted)
        })) {
        return false
    }
    return true
}

// The script file of a package; an empty path means that the manifest disables it.
func findBuildScript(tomlInfo: TomlInfo, modulePath: String): String {
    if (tomlInfo.pkg.isBuildScriptDisabled) {
        return ""
    }
    if (tomlInfo.pkg.buildScript.isEmpty()) {
        return Path(modulePath).join(BUILD_SCRIPT_NAME).toString()
    }
    // Not canonicalized: the path has to stay the same while the script is renamed to `.bak`.
    return resolveAgainst(modulePath, tomlInfo.pkg.buildScript)
}

// Reading `DEP_*` needs the protocol as well: the variables exist only after the scripts of the dependencies ran.
private func usesProtocol(scriptText: String): Bool {
    return scriptText.contains("cjpm::") || scriptText.contains("\"cjpm:") || scriptText.contains("\"DEP_")
}

public func makeScriptConfigByToml(rootPath: String, modulePath: String, tomlInfo: TomlInfo, debug: Bool,
    verbose: Bool, cross: Bool): Option<ScriptConfig> {
    var scriptConfig: ScriptConfig = ScriptConfig()
    let scriptFile = findBuildScript(tomlInfo, modulePath)
    if (scriptFile.isEmpty()) {
        return scriptConfig
    }
    if (!fileExists(scriptFile)) {
        if (fileExists(scriptFile + ".bak")) {
            scriptConfig.isRelocated = true
        } else if (!tomlInfo.pkg.buildScript.isEmpty()) {
            eprintln(tr("Error: the build script ${scriptFile} set by 'build' does not exist",
                "错误：'build' 指定的构建脚本 ${scriptFile} 不存在"))
            return None
        } else {
            return scriptConfig
        }
    }

    let (flag, errlog) = tomlInfo.isCompatible()
    if (!flag) {
        eprintln(tr("Error: ${errlog} at ${Path(modulePath).join(CONFIG_FILE_NAME).toString()}",
            "错误：${Path(modulePath).join(CONFIG_FILE_NAME).toString()}：${errlog}"))
        return Option.None
    }
    var moduleName: String = WORKSPACE_NAME
    if (!tomlInfo.pkg.organization.isEmpty() && !tomlInfo.pkg.name.contains("::")) {
        tomlInfo.pkg.name = tomlInfo.pkg.organization + "::" + tomlInfo.pkg.name
    }

    if (tomlInfo.isPkgConfig) {
        if (tomlInfo.pkg.name.contains("::")) {
            if (!organizationCheck(tomlInfo.pkg.organization, Path(modulePath).join(CONFIG_FILE_NAME).toString()) &&
                !nameCheck(tomlInfo.pkg.name.removePrefix(tomlInfo.pkg.organization + "::"),
                    Path(modulePath).join(CONFIG_FILE_NAME).toString())) {
                return Option.None
            }
            moduleName = tomlInfo.pkg.name.split("::")[1]
        } else {
            if (!nameCheck(tomlInfo.pkg.name, Path(modulePath).join(CONFIG_FILE_NAME).toString())) {
                return Option.None
            }
            moduleName = tomlInfo.pkg.name
        }
    }

    // targetDirectory is prepared here
    scriptConfig.isVerbose = verbose
    scriptConfig.moduleName = moduleName
    scriptConfig.modulePath = getCanonicalPath(modulePath)
    var srcDir = tomlInfo.pkg.srcDir.value
    scriptConfig.moduleSrcPath = getPath(scriptConfig.modulePath, replaceEnvVars(srcDir))
    scriptConfig.scriptPath = findBuildScript(tomlInfo, scriptConfig.modulePath)
    if (tomlInfo.isPkgConfig) {
        scriptConfig.packageName = tomlInfo.pkg.name
        scriptConfig.packageVersion = tomlInfo.pkg.version
        scriptConfig.links = tomlInfo.pkg.links
        scriptConfig.compileOption = tomlInfo.pkg.compileOption
        try {
            let source = if (scriptConfig.isRelocated) { scriptConfig.scriptPath + ".bak" } else { scriptConfig.scriptPath }
            scriptConfig.scriptText = String.fromUtf8(File.readFrom(source))
        } catch (e: Exception) {
            eprintln(tr("Error: failed to read ${scriptConfig.scriptPath}: ${e.message}",
                "错误：读取 ${scriptConfig.scriptPath} 失败：${e.message}"))
            return None
        }
        // A manifest using the new fields opts in even if the directives are printed by a dependency.
        scriptConfig.usesDirectives = !tomlInfo.pkg.links.isEmpty() || !tomlInfo.pkg.buildScript.isEmpty() ||
            tomlInfo.pkg.hasBuildDependencies || usesProtocol(scriptConfig.scriptText)
    }

    var targetPath: Path = Path(getCanonicalPath(rootPath)).join(BUILD_SCRIPT_DIR)
    var targetName: String = targetConfigName
    if (cross) {
        targetPath = targetPath.join(crossCompileTarget)
        targetName = crossCompileTarget
        scriptConfig.isCrossCompile = true
    }
    if (debug) {
        targetPath = targetPath.join("debug")
        scriptConfig.isDebug = true
    } else {
        targetPath = targetPath.join("release")
    }
    scriptConfig.scriptDep = tomlInfo.getBuildDependencies(modulePath, targetName, debug) ?? return Option.None
    if (!tomlInfo.isPkgConfig) {
        scriptConfig.scriptTargetDir = targetPath.join(moduleName).toString()
    } else {
        scriptConfig.scriptTargetDir = targetPath.join(swapOrgName(tomlInfo.pkg.name)).toString()
    }

    scriptConfig.scriptExe = Path(scriptConfig.scriptTargetDir).join("bin").join(BUILD_SCRIPT_OUTPUT).toString()
    scriptConfig.scriptHash = Path(scriptConfig.scriptTargetDir).join("bin").join(BUILD_SCRIPT_CACHE).toString()
    scriptConfig.scriptLog = Path(scriptConfig.scriptTargetDir).join("bin").join(BUILD_SCRIPT_LOG).toString()

    return scriptConfig
}

public func makeScriptConfig(modulePath: String, debug: Bool, verbose: Bool, cross: Bool,
    cmdTargetDir!: String = ""): Option<ScriptConfig> {
    let absoluteModulePath: String = getCanonicalPath(modulePath)
    if (!safeCheck(absoluteModulePath, modulePath)) {
        return Option.None
    }

    if (!fileExists(Path(modulePath).join(BUILD_SCRIPT_NAME)) &&
        !fileExists(Path(modulePath).join(BUILD_SCRIPT_NAME).toString() + ".bak")) {
        return ScriptConfig()
    }

    let tomlInfo: TomlInfo = loadModuleFile(modulePath) ?? return Option.None
    let configScriptFileDir = getScriptDirValue(tomlInfo)
    var scriptPath: String = getScriptDirectory(DIR_CURRENT, modulePath, configScriptFileDir, true) ??
        return ScriptConfig()

    let scriptConfig = makeScriptConfigByToml(scriptPath, modulePath, tomlInfo, debug, verbose, cross) ?? return None
    // These hooks run outside a build, so nothing else resolves the target directory for them.
    let manifestTargetDir = if (tomlInfo.isPkgConfig) { tomlInfo.pkg.targetDir } else { tomlInfo.workspace.targetDir }
    let targetDir = if (!cmdTargetDir.isEmpty()) {
        cmdTargetDir
    } else if (!manifestTargetDir.isEmpty()) {
        replaceEnvVars(manifestTargetDir)
    } else {
        TARGET
    }
    scriptConfig.targetDir = getPath(getCanonicalPath(DIR_CURRENT), targetDir)
    return scriptConfig
}

// Run the compiled script once and append its output to the script log.
func execScript(scriptConfig: ScriptConfig, commandArg: String,
    scriptEnv: ArrayList<(String, String)>): (Bool, String, String) {
    var cmd = ""
    var exePath = ""
    let envBuilder: EnvironmentBuilder
    if (RUN_SCRIPT_CMD_MAP.contains(scriptConfig.scriptExe)) {
        (cmd, exePath, envBuilder) = RUN_SCRIPT_CMD_MAP[scriptConfig.scriptExe]
        if (scriptConfig.isVerbose) {
            println("${cmd} ${commandArg}")
        }
    } else {
        exePath = scriptConfig.scriptExe
        envBuilder = getEnvBuilder(scriptConfig.scriptLdPath)
        let originalEnv = getVariables()
        if (scriptConfig.isVerbose) {
            cmd = tr("Run build script: ${getCmdStr(envBuilder.asCliStrings(originalEnv), exePath, ArrayList<String>())}",
                "运行构建脚本：${getCmdStr(envBuilder.asCliStrings(originalEnv), exePath, ArrayList<String>())}")
            println("${cmd} ${commandArg}")
        }
        RUN_SCRIPT_CMD_MAP.add(scriptConfig.scriptExe, (cmd, exePath, envBuilder))
    }
    for ((name, value) in scriptEnv) {
        envBuilder.replace(name, value)
    }
    let (flag, outInfo, errInfo) = execWithOutput(exePath, ArrayList<String>([commandArg]), envBuilder: envBuilder,
        workingDirectory: Path(scriptConfig.modulePath))
    let output: String = errInfo + outInfo
    try {
        File.appendTo(scriptConfig.scriptLog, output.toArray())
    } catch (_: Exception) {
        eprintln(tr("Error: failed to generate log file ${scriptConfig.scriptLog}",
            "错误：生成日志文件 ${scriptConfig.scriptLog} 失败"))
        return (false, outInfo, errInfo)
    }
    return (flag, outInfo, errInfo)
}

func runScriptExe(scriptConfig: ScriptConfig, commandArg: String): Bool {
    let context = makeBuildScriptContext(scriptConfig)
    let (flag, outInfo, errInfo) = execScript(scriptConfig, commandArg, context.env)
    if (!registerHookDirectives(scriptConfig, context, commandArg, outInfo)) {
        return false
    }
    if (!flag) {
        eprintln(errInfo)
        eprintln(tr("Error: failed to run build script in path ${scriptConfig.modulePath} by operation " +
            "'${commandArg}', output is redirected into ${scriptConfig.scriptLog}",
            "错误：在路径 ${scriptConfig.modulePath} 中执行构建脚本的 '${commandArg}' 操作失败，输出已重定向到 ${scriptConfig.scriptLog}"))
        return false
    }

    return true
}

public func runMultiScriptPost(globalConfig: GlobalConfig): Bool {
    globalConfig.scriptList.reverse()
    for (scriptConfig in globalConfig.scriptList) {
        if (!runScript(scriptConfig, Post, globalConfig.resolveType)) {
            return false
        }
    }
    return true
}

// Merge script metadata at normal resolution or the successful command's final write.
let resolvedScriptDeps = HashMap<String, HashMap<String, DepInfo>>()

func getDepPath(modulePath: String, depName: String, depInfo: DepInfo): Option<String> {
    if (let Some(depPath) <- depInfo.path) {
        return getPath(modulePath, depPath)
    }
    if (depInfo.isCenterRepoDep() && let Some(version) <- depInfo.version) {
        return "${modulePath}${SCRIPT_DEPENDENCIES_MARK}${depName}-${version}"
    }
    if (let Some((path, commit, _)) <- downloadGitDep(depName, depInfo)) {
        depInfo.commitId = commit
        return resolveScriptModulePath(depName, path)
    }
    eprintln(tr("Error: failed to retrieve git dependency ${depName}", "错误：获取 git 依赖 ${depName} 失败"))
    return None
}

private func resolveScriptModulePath(depName: String, path: String): Option<String> {
    let manifest = loadModuleFile(path) ?? return None
    if (!manifest.isWorkSpaceConfig) {
        return getCanonicalPath(path)
    }
    let member = searchModuleFromWorkspace(manifest, depName, path)
    if (member.isEmpty()) {
        eprintln(tr("Error: the member module '${depName}' does not exist in the workspace of '${path}'",
            "错误：'${path}' 工作空间中不存在成员模块 '${depName}'"))
        return None
    }
    return member
}

func getScriptDeps(scriptConfig: ScriptConfig, updateLocks: Bool): ?HashMap<String, DepInfo> {
    let deps = scriptConfig.scriptDep
    if (deps.isEmpty()) { return deps }
    let (loadFlag, lockFile) = loadLockFile(scriptConfig.modulePath)
    if (!loadFlag) {
        return None
    }
    if (updateLocks) { return deps }

    // Only borrow a compatible commit. The nested resolver checks registry ranges and checksums.
    for ((name, declared) in deps where declared.isGitDep() && !declared.isPathDep()) {
        let locked = lockFile.scripts.get(name) ?? continue
        if (locked.isGitDep() && !locked.isPathDep()) {
            let (_, error) = locked.isAlternative(declared)
            if (error.isEmpty()) { declared.commitId = declared.commitId ?? locked.commitId }
        }
    }
    return deps
}

func writeScriptLock(rootPath: String, scriptDeps: HashMap<String, DepInfo>): Bool {
    if (scriptDeps.isEmpty()) {
        resolvedScriptDeps[getCanonicalPath(rootPath)] = HashMap<String, DepInfo>()
        return true
    }

    let deps = resolvedScriptDeps[getCanonicalPath(rootPath)]
    for ((name, dep) in scriptDeps) {
        if (dep.isGitDep()) {
            let resolved = deps[name]
            dep.version = resolved.version
            dep.dependencies = resolved.dependencies
            dep.source = gitLockSource(dep)
            deps[name] = dep
        }
    }
    deps.removeIf {_, v => v.path.isSome()}

    return true
}

// Persist every script producer at the same module path getScriptDeps reads.
// Never commit from the nested script build. Pre-serialize all entries before
// changing any lock, preserving each module's own ordinary dependencies.
func writeResolvedLocks(rootPath: String, rootLock: ModuleLock): Bool {
    let locks = HashMap<String, ModuleLock>()
    locks[getCanonicalPath(rootPath)] = rootLock
    return writeResolvedLocks(locks)
}

// Commands such as run --skip-build and clean can produce scripts without
// ordinary resolution. All successful top-level commands share this outlet.
public func finishCommandLocks(): Bool {
    if (resolvedScriptDeps.isEmpty()) { return true }
    return writeResolvedLocks(HashMap<String, ModuleLock>())
}

func writeResolvedLocks(locks: HashMap<String, ModuleLock>): Bool {
    for ((modulePath, scripts) in resolvedScriptDeps) {
        let lock = if (locks.contains(modulePath)) {
            locks[modulePath]
        } else {
            let (ok, existing) = loadLockFile(modulePath)
            if (!ok) { return false }
            existing
        }
        lock.scripts = scripts
        locks[modulePath] = lock
    }
    try {
        for ((_, lock) in locks) {
            let _ = lock.serialize()
        }
    } catch (e: Exception) {
        eprintln(tr("Error: ${e.message}", "错误：${e.message}"))
        return false
    }
    for ((modulePath, lock) in locks) {
        if (!creatLockFile(modulePath, lock)) { return false }
    }
    resolvedScriptDeps.clear()
    return true
}

func buildScriptExe(scriptConfig: ScriptConfig, updateLocks!: Bool = false, forceRebuild!: Bool = false): Bool {
    let crossCompileBackup: String = crossCompileTarget
    crossCompileTarget = ""

    let buildConfig = BuildConfig()
    buildConfig.isRebuild = updateLocks || forceRebuild
    let scriptDeps = getScriptDeps(scriptConfig, updateLocks) ?? return false
    if (!scriptDeps.isEmpty()) {
        var depPathList: ArrayList<String> = ArrayList<String>()
        for ((depName, depInfo) in scriptDeps) {
            let depPath: String = getDepPath(scriptConfig.modulePath, depName, depInfo) ?? return false
            depPathList.add(depPath)
        }

        buildConfig.isVerbose = scriptConfig.isVerbose
        // Explicit update can replace the same registry name/version while an
        // archive preserves source timestamps. Rebuild its dependency graph,
        // not just the script executable, before consuming the refreshed code.
        buildConfig.isIncremental = !updateLocks
        buildConfig.isDebug = scriptConfig.isDebug
        buildConfig.targetDir = Path(scriptConfig.scriptTargetDir).join("libs").toString()

        buildConfig.globalConfig.isVerbose = buildConfig.isVerbose
        buildConfig.globalConfig.isIncremental = buildConfig.isIncremental
        buildConfig.globalConfig.rootPath = scriptConfig.modulePath
        buildConfig.globalConfig.resolveType = RESOLVE_BUILD
        buildConfig.globalConfig.updateScriptLocks = updateLocks

        let tomlInfo: TomlInfo = TomlInfo()
        tomlInfo.isWorkSpaceConfig = true
        tomlInfo.isPkgConfig = false
        tomlInfo.workspace.members.add(all: depPathList)

        let commonInfoCache: CommonInfo = COMMON_INFO
        COMMON_INFO = CommonInfo()
        let targetRegistry = buildScriptRegistry
        buildScriptRegistry = BuildScriptRegistry()
        let isBuilt = doBuild(tomlInfo, buildConfig, isScriptDep: true)
        scriptConfig.hostLinkArgs = buildScriptRegistry.allLinkArgs(targetConfigName)
        buildScriptRegistry = targetRegistry
        if (!isBuilt) {
            return false
        }
        COMMON_INFO = commonInfoCache
        scriptConfig.scriptLdPath.add(all: buildConfig.globalConfig.ldPath)
    }

    crossCompileTarget = crossCompileBackup

    if (!makeScriptExe(scriptConfig, buildConfig)) {
        return false
    }

    // change name of build.cj
    if (checkParentDir(scriptConfig.moduleSrcPath, scriptConfig.scriptPath) && !relocateScript(scriptConfig)) {
        return false
    }

    return writeScriptLock(scriptConfig.modulePath, scriptDeps)
}

func relocateScript(scriptConfig: ScriptConfig): Bool {
    try {
        rename(scriptConfig.scriptPath, to: scriptConfig.scriptPath + ".bak",
            overwrite: true)
        RELOCATED_SCRIPT_MAP.add(scriptConfig.scriptPath)
        scriptConfig.isRelocated = true
    } catch (e: Exception) {
        eprintln(e.message)
        eprintln(tr("Error: failed to backup build.cj", "错误：备份 build.cj 失败"))
        return false
    }

    return true
}

// `cjc` scans whole directories, but files next to the script, such as a replaced `build.cj`, are not part of it.
private func scanScriptDependency(script: Path): Result<RequiresPackages, ScanDependencyError> {
    let hasOtherSources = Directory.readFrom(script.parent).iterator()
        .any { info => info.isRegular() && info.path.extensionName == "cj" && info.path.fileName != script.fileName }
    if (!hasOtherSources) {
        return scanDependency(script.parent)
    }
    let isolated = Directory.createTemp(getTempDirectory())
    try {
        copy(script, to: isolated.join(script.fileName))
        return scanDependency(isolated)
    } finally {
        removeIfExists(isolated, recursive: true)
    }
}

func getScriptDepLink(scriptPath: String, buildConfig: BuildConfig): Option<ArrayList<String>> {
    let res = scanScriptDependency(Path(scriptPath))
        .inspectErr { e => eprintln(e) }
        .ok ?? return None

    var allPackageSet: HashSet<String> = HashSet<String>(buildConfig.packageList.all)
    var requires: HashSet<String> = HashSet<String>()
    for (fullName in res.dependencies where !fullName.isStdlibPackage) {
        for (importInfo in fullName.importsList) {
            if (!importInfo.fileImported.endsWith(PATH_SPLIT_CHAR + Path(scriptPath).fileName)) {
                continue
            }
            if (allPackageSet.contains(fullName.orPkgName)) {
                requires.add(fullName.orPkgName)
            } else if (allPackageSet.contains(fullName.packageName)) {
                requires.add(fullName.packageName)
            } else {
                eprintln(tr("Error: dependency ${fullName.packageName} is not compiled",
                    "错误：依赖 ${fullName.packageName} 未编译"))
                return Option.None
            }
        }
    }

    let target = if (buildConfig.isCrossCompile) { crossCompileTarget } else { targetConfigName }
    let compileTask: CompileTask = CompileTask(
        id: TaskId.BuildScriptCompile,
        fullName: "build-script",
        targetDir: buildConfig.globalConfig.targetDir,
        isCrossCompile: buildConfig.isCrossCompile,
        target: target,
        outputType: Exe,
        isDebug: buildConfig.isDebug,
        isCov: buildConfig.isCov,
        mockSupported: buildConfig.mockSupported,
    )
    buildConfig.requiresMap.add(compileTask.fullName, requires)
    return getDepLinkCommand(compileTask, buildConfig)
}

func getEnvBuilder(ldPath: HashSet<String>): EnvironmentBuilder {
    let envBuilder = EnvironmentBuilder()
    envBuilder.prepend(LD_PATH, ldPath)
    envBuilder.prepend(LD_PATH, getExtraRuntimePaths())
    return envBuilder
}

func getCompileArgs(scriptConfig: ScriptConfig, buildConfig: BuildConfig): Option<(EnvironmentBuilder, ArrayList<String>)> {
    // Separate arguments, because every path may contain spaces.
    let cmdArgs = ArrayList<String>([scriptConfig.scriptPath])
    for (p in buildConfig.globalConfig.cjPathList where directoryExists(p)) {
        cmdArgs.add(all: ["--import-path", p])
    }
    cmdArgs.add(all: ["-o", scriptConfig.scriptExe])
    let target = if (scriptConfig.isCrossCompile) { crossCompileTarget } else { targetConfigName }
    cmdArgs.add(all: ["--cfg", "target=${target}"])
    cmdArgs.add(all: getScriptDepLink(scriptConfig.scriptPath, buildConfig) ?? return Option.None)
    let envBuilder = getEnvBuilder(scriptConfig.scriptLdPath)
    let originalEnv = getVariables()
    cmdArgs.add(all: scriptConfig.hostLinkArgs)
    if (scriptConfig.isVerbose) {
        println(tr("Compiling build script of `${scriptConfig.moduleName}`: ${getCmdStr(envBuilder.asCliStrings(originalEnv), compileTool(), cmdArgs)}",
            "正在编译 `${scriptConfig.moduleName}` 的构建脚本：${getCmdStr(envBuilder.asCliStrings(originalEnv), compileTool(), cmdArgs)}"))
    }

    return (envBuilder, cmdArgs)
}

func getScriptIncremental(scriptConfig: ScriptConfig): String {
    var res: String = ""
    if (!directoryExists(scriptConfig.scriptTargetDir) || !fileExists(scriptConfig.scriptExe)) {
        return ""
    }
    try {
        if (fileExists(scriptConfig.scriptPath)) {
            res += String.fromUtf8(File.readFrom(scriptConfig.scriptPath))
        } else if (fileExists(scriptConfig.scriptPath + ".bak")) {
            res += String.fromUtf8(File.readFrom(scriptConfig.scriptPath + ".bak"))
        }
        res += FileInfo(scriptConfig.scriptExe).lastModificationTime.toUnixTimeStamp().toSeconds().toString()
    } catch (e: Exception) {
        eprintln(e.message)
        eprintln(tr("Warning: file error in ${scriptConfig.scriptTargetDir}, cannot generate hash code, rebuild build.cj",
            "警告：${scriptConfig.scriptTargetDir} 中的文件出错，无法生成哈希值，将重新构建 build.cj"))
        return ""
    }
    return res.hashCode().toString()
}

func isRebuild(scriptConfig: ScriptConfig, buildConfig: BuildConfig): Bool {
    if (buildConfig.isRebuild) {
        return true
    }

    if (!fileExists(scriptConfig.scriptHash)) {
        return true
    }

    let preHash = String.fromUtf8(File.readFrom(scriptConfig.scriptHash))
    let curHash: String = getScriptIncremental(scriptConfig)

    return preHash != curHash
}

func makeScriptExe(scriptConfig: ScriptConfig, buildConfig: BuildConfig): Bool {
    if (!isRebuild(scriptConfig, buildConfig)) {
        return true
    }

    if (!createDirectory(Path(scriptConfig.scriptTargetDir).join("bin").toString())) {
        return false
    }

    let (envBuilder, args) = getCompileArgs(scriptConfig, buildConfig) ?? return false
    let (compilerTool, compilerArgs) = cjcCompileCommand(args)
    let (flag, outInfo, errInfo) = execWithOutput(compilerTool, compilerArgs,
        envBuilder: envBuilder)

    if (!outInfo.isEmpty()) {
        println(outInfo)
    }
    if (!flag) {
        eprintln(errInfo)
        eprintln(tr("Error: failed to build script ${scriptConfig.scriptPath}",
            "错误：构建脚本 ${scriptConfig.scriptPath} 编译失败"))
        return false
    }

    try {
        File.writeTo(scriptConfig.scriptHash, getScriptIncremental(scriptConfig).toArray())
    } catch (e: Exception) {
        eprintln(e.message)
        eprintln(tr("Error: failed to generate ${BUILD_SCRIPT_CACHE}", "错误：生成 ${BUILD_SCRIPT_CACHE} 失败"))
        return false
    }

    return true
}

// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.time.*
import std.sort.*
import std.convert.*
import std.env.*
import std.fs.*

import stdx.encoding.json.*
import stdx.serialization.serialization.*

import cjpm.config.*
import cjpm.util.*

let MAX_CJC_JOBS: Int64 = 999999999

// Command build implement.
public func doBuild(tomlInfo: TomlInfo, buildConfig: BuildConfig, isScriptDep!: Bool = false,
    rootTomlDocument!: ?ModuleTomlDocument = None): Bool {
    if (!isScriptDep && !configurePluginTarget(tomlInfo, buildConfig)) { return false }
    // check top-level build-related configuration
    if (!checkBuildConfiguration(tomlInfo, buildConfig)) {
        return false
    }

    let curResolveData: ModuleResolve = generateResolveData(buildConfig, tomlInfo, isScriptDep,
        rootTomlDocument: rootTomlDocument) ?? return false

    return buildResolvedPackages(buildConfig, curResolveData, isScriptDep)
}

func buildResolvedPackages(buildConfig: BuildConfig, curResolveData: ModuleResolve, isScriptDep: Bool): Bool {
    // record '.cjpm-history' file at originTargetPath
    let resolveString = curResolveData.serialize().toJson().toJsonString()
    let historyFile = Path(buildConfig.originTargetPath).join(HISTORY_FILE_NAME).toString()
    if (!createDirectory(buildConfig.originTargetPath) || !createAndWriteFile(historyFile, resolveString)) {
        return false
    }

    (buildConfig.globalConfig.targetDir, buildConfig.globalConfig.nativeDir) = setFinalTargetDirectory(
        buildConfig.globalConfig, buildConfig.isCrossCompile, buildConfig.isDebug, buildConfig.mockSupported)
    prepareBuild(buildConfig, curResolveData)
    keepPkgVisibilityPkgCheck(buildConfig)
    appendNativeData(buildConfig, curResolveData)

    if (buildConfig.globalConfig.isAnalysisCompilePerformance) {
        let performanceDir = Path(buildConfig.globalConfig.targetDir).join(COMPILE_PERFORMANCE_DIR).toString()
        if (!deleteDirectory(performanceDir) || !createDirectory(performanceDir)) {
            return false
        }
        buildConfig.globalConfig.compilePerformanceTargetDir = performanceDir
    }

    let (ldPath, cLibLinkMap, crossCLibLinkMap, cjPathList) = configureModuleResolveData(
        buildConfig.globalConfig.targetDir, buildConfig.globalConfig.nativeDir, curResolveData,
        macroDep: buildConfig.pkgRequireByMacro)
    buildConfig.globalConfig.cLibLinkMap = cLibLinkMap.clone()
    buildConfig.globalConfig.crossCLibLinkMap = crossCLibLinkMap.clone()
    buildConfig.globalConfig.ldPath.add(all: ldPath)
    buildConfig.globalConfig.cjPathList.add(all: cjPathList)

    // Create the bin directory.
    let binDirectory = Path(buildConfig.globalConfig.targetDir).join(BIN).toString()
    if (!createDirectory(binDirectory)) {
        return false
    }

    if (!hasRealOption(buildConfig.customizedOption, curResolveData.resolves)) {
        return false
    }

    if (!startBuild(buildConfig, curResolveData) || !writePluginManifests(buildConfig, curResolveData.resolves)) {
        return false
    }

    if (!buildConfig.globalConfig.isTest && buildConfig.globalConfig.isVerbose &&
        curResolveData.resolves.iterator().any { pkg => pkg.outputType == Exe && !pkg.isPluginRoot() }) {
        println(tr("   Finished `build` profile compilation", "   `build` 配置编译完成"))
        println(tr("   Executable files at `${Path(buildConfig.globalConfig.targetDir).join(BIN)}`",
            "   可执行文件位于 `${Path(buildConfig.globalConfig.targetDir).join(BIN)}`"))
    }

    if (buildConfig.globalConfig.isSkipScript) {
        return true
    }

    if (!runMultiScriptPost(buildConfig.globalConfig)) {
        return false
    }

    return isScriptDep || runScript(buildConfig.scriptConfig, Post, "build")
}

// Check top-level build-related configuration
func checkBuildConfiguration(tomlInfo: TomlInfo, buildConfig: BuildConfig): Bool {
    // check cjc-jobs
    if (let Some(cjcJobs) <- tomlInfo.profile.build.cjcJobs) {
        if ((cjcJobs <= 0) || (cjcJobs > MAX_CJC_JOBS)) {
            eprintln(tr("Error: field 'profile.build.cjc-jobs' requires a positive integer argument in (0, ${MAX_CJC_JOBS}] " +
                "in '${Path(buildConfig.globalConfig.modulePath).join(CONFIG_FILE_NAME).toString()}'",
                "错误：'${Path(buildConfig.globalConfig.modulePath).join(CONFIG_FILE_NAME).toString()}' 中的 'profile.build.cjc-jobs' 字段需要 (0, ${MAX_CJC_JOBS}] 范围内的正整数"))
            return false
        }
        buildConfig.cjcJobs = CjcParallelConfig.Specific(cjcJobs)
    }

    return true
}

// Both build entry points own the sampler for the duration of this invocation.
private func buildWithPerformance(tomlInfo: TomlInfo, buildConfig: BuildConfig,
    rootTomlDocument!: ?ModuleTomlDocument = None): Bool {
    if (!tomlInfo.profile.build.analysisCompilePerformance) {
        return doBuild(tomlInfo, buildConfig, rootTomlDocument: rootTomlDocument)
    }

    buildConfig.globalConfig.compilePerformanceTargetDir = ""
    let cjpmCommand = String.join(getCommandLine(), delimiter: " ")
    COMMAND_CACHE.add(CommandInfo("cjpm", cjpmCommand))
    SHOW_CACHE.add(PkgInfo("cjpm", "B", DateTime.now().toUnixTimeStamp().toMilliseconds()))
    let sampler = addMemoryProcess()
    try {
        return doBuild(tomlInfo, buildConfig, rootTomlDocument: rootTomlDocument)
    } finally {
        sampler.cancel()
        sampler.get()
        let path = buildConfig.globalConfig.compilePerformanceTargetDir
        if (!path.isEmpty()) {
            let endTime = DateTime.now().toUnixTimeStamp().toMilliseconds()
            SHOW_CACHE.add(PkgInfo("cjpm", "E", endTime))
            CJPM_COMPILE_INFO.add(endTime.toString(), getCoreCompilerMemInfo())
            addCompileCost(path)
        }
    }
}

// Command build implement.
public func doBuild(buildConfig: BuildConfig): Bool {
    let tomlInfo: TomlInfo = loadModuleFile(buildConfig.globalConfig.rootPath) ?? return false
    return buildWithPerformance(tomlInfo, buildConfig)
}

// Build command entry point. Parse once; dependency resolution creates its own mutable config from the document.
public func doTopLevelBuild(buildConfig: BuildConfig): Bool {
    if (!buildConfig.exportCompileCommands.isEmpty()) {
        buildConfig.exportCompileCommands = getPath(canonicalize(".").toString(), buildConfig.exportCompileCommands)
        // A failed current build must not leave the previous graph usable.
        if (exists(buildConfig.exportCompileCommands)) { remove(buildConfig.exportCompileCommands) }
    }
    let document = loadModuleDocument(buildConfig.globalConfig.rootPath) ?? return false
    let tomlInfo = document.toTomlInfo() ?? return false
    state.setExperimental(tomlInfo.profile.isExperimental)
    let buildRes = buildWithPerformance(tomlInfo, buildConfig, rootTomlDocument: document)
    if (buildRes && !buildConfig.exportCompileCommands.isEmpty()) {
        let keys = buildConfig.compileCommands.keys().toArray()
        sort(keys)
        let records = keys.map { key => buildConfig.compileCommands[key] }
        let destination = buildConfig.exportCompileCommands
        if (!createAndWriteFile(destination + ".tmp", "[" + String.join(records, delimiter: ",") + "]")) { return false }
        rename(destination + ".tmp", to: destination, overwrite: true)
    }
    return buildRes
}

public func getGlobalFolderPath(): Path {
    let path = GLOBAL_CJPM_CONFIG_DIR

    if (!directoryExists(path.toString())) {
        try {
            Directory.create(path)
        } catch (e: Exception) {
            eprintln(tr("Error: can't create global cjpm config folder(${path}).",
                "错误：无法创建 cjpm 全局配置目录（${path}）。"))
        }
    }
    canonicalize(path)
}

func hasRealOption(cmdOption: HashSet<String>, resolves: ArrayList<ResolveItem>): Bool {
    if (cmdOption.isEmpty()) {
        return true
    }

    let optionSet = HashSet<String>()
    for (res in resolves) {
        optionSet.add(all: res.customizedOption.keys())
    }

    for (v in cmdOption) {
        if (!optionSet.contains(v)) {
            eprintln(tr("Error: can not find the customized key '${v}' in all cjpm.toml",
                "错误：在所有 cjpm.toml 中都找不到自定义键 '${v}'"))
            return false
        }
    }
    return true
}

func prepareTargetDirectory(buildConfig: BuildConfig, tomlInfo: TomlInfo): Bool {
    if (!replaceEnvforTargetDir(tomlInfo, Path(buildConfig.globalConfig.rootPath).join(CONFIG_FILE_NAME).toString())) {
        return false
    }
    var configFileDir: String
    if (tomlInfo.isPkgConfig) {
        configFileDir = tomlInfo.pkg.targetDir
        buildConfig.curModuleName = tomlInfo.pkg.name
    } else {
        configFileDir = tomlInfo.workspace.targetDir
    }

    buildConfig.globalConfig.targetDir = getOriginTargetDirectory(buildConfig.globalConfig.targetDir,
        buildConfig.globalConfig.rootPath, buildConfig.targetDir, configFileDir, true) ??
        return false
    buildConfig.globalConfig.originDir = buildConfig.globalConfig.targetDir
    buildConfig.originTargetPath = if (buildConfig.isCrossCompile && isWasmCrossCompile()) {
        Path(buildConfig.globalConfig.targetDir).join(crossCompileTarget).toString()
    } else { buildConfig.globalConfig.targetDir }

    true
}

// Resolve dependencies and generate .cjpm-history file.
func generateResolveData(buildConfig: BuildConfig, tomlInfo: TomlInfo, isScriptDep: Bool,
    rootTomlDocument!: ?ModuleTomlDocument = None): Option<ModuleResolve> {
    if (!prepareTargetDirectory(buildConfig, tomlInfo)) { return None }
    if (!replaceEnvforScriptDir(tomlInfo, Path(buildConfig.globalConfig.rootPath))) {
            return Option<ModuleResolve>.None
    }

    if (!buildConfig.globalConfig.isSkipScript && !isScriptDep) {
        let configScriptFileDir = getScriptDirValue(tomlInfo)
        buildConfig.globalConfig.scriptDir = getScriptDirectory(buildConfig.globalConfig.scriptDir,
            buildConfig.globalConfig.rootPath, configScriptFileDir, true) ??
            return Option<ModuleResolve>.None
        let scriptConfig: ScriptConfig = makeScriptConfigByToml(buildConfig.globalConfig.scriptDir,
            buildConfig.globalConfig.rootPath, tomlInfo, buildConfig.isDebug, buildConfig.isVerbose,
            buildConfig.isCrossCompile) ?? return Option.None
        buildScriptCliOptLevel = buildConfig.cliOptLevel
        setBuildScriptOutDir(scriptConfig, buildConfig.globalConfig.targetDir)
        if (buildConfig.globalConfig.isInstall) {
            if (!runScript(scriptConfig, Pre, "install")) {
                return Option<ModuleResolve>.None
            }
        }
        if (!runScript(scriptConfig, Pre, "build")) {
            return Option<ModuleResolve>.None
        }
        buildConfig.scriptConfig = scriptConfig
    }

    if (!checkForWorkspace(buildConfig.globalConfig.rootPath, tomlInfo, buildConfig.memberModule,
        isDebug: buildConfig.isDebug, isTest: buildConfig.globalConfig.isTest, checkWorkspaceDir: !isScriptDep)) {
        return Option<ModuleResolve>.None
    }
    if (buildConfig.isInstall && !COMMON_INFO.inWorkspace && tomlInfo.pkg.outputType != Exe) {
        eprintln(tr("Error: output-type in " +
            "${Path(buildConfig.globalConfig.rootPath).join(CONFIG_FILE_NAME).toString()} " +
            "must be '${Exe}' for cjpm install",
            "错误：执行 cjpm install 时，${Path(buildConfig.globalConfig.rootPath).join(CONFIG_FILE_NAME).toString()} 中的 output-type 必须为 '${Exe}'"))
        return Option<ModuleResolve>.None
    }

    return getResolveData(buildConfig, tomlInfo, isScriptDep, rootTomlDocument: rootTomlDocument)
}

func configureCompilePipelineParallel(buildConfig: BuildConfig, tomlInfo: TomlInfo): Unit {
    let target = if (buildConfig.isCrossCompile) { crossCompileTarget } else { targetConfigName }
    let rootCompileOption = if (tomlInfo.isPkgConfig) {
        tomlInfo.pkg.compileOption
    } else {
        tomlInfo.workspace.compileOption
    }
    buildConfig.isCompilePipelineParallel = tomlInfo.profile.build.compilePipelineParallel &&
        supportCompilePipelineParallel(target) && !resolveLtoCombineBuildMode(buildConfig).usesLto &&
        !hasLtoCompileOption(rootCompileOption) &&
        !hasLtoCompileOption(buildConfig.globalConfig.overrideCompileOption) &&
        !hasLtoCompileOption(buildConfig.globalConfig.nativeOverrideOption)
}

func getResolveData(buildConfig: BuildConfig, tomlInfo: TomlInfo, isScriptDep: Bool,
    rootTomlDocument!: ?ModuleTomlDocument = None): Option<ModuleResolve> {
    buildConfig.globalConfig.customizedOption = buildConfig.customizedOption
    buildConfig.globalConfig.isForScript = isScriptDep
    let (dm, flag, _) = resolve(buildConfig.globalConfig, isScriptDep: isScriptDep,
        rootTomlDocument: rootTomlDocument)
    if (!flag) {
        return Option<ModuleResolve>.None
    }
    return prepareResolvedPackages(buildConfig, tomlInfo, dm, isScriptDep)
}

func prepareResolvedPackages(buildConfig: BuildConfig, tomlInfo: TomlInfo, dm: DepModel,
    isScriptDep: Bool): ?ModuleResolve {
    buildConfig.jsonInformation = dm.jsonMap
    buildConfig.globalConfig.scriptList = dm.globalConfig.scriptList
    buildConfig.globalConfig.overrideCompileOption = combineOptionString(
        dm.globalConfig.overrideCompileOption, buildConfig.cliOverrideCompileOption)
    buildConfig.globalConfig.nativeOverrideOption = combineOptionString(
        dm.globalConfig.nativeOverrideOption, buildConfig.cliOverrideCompileOption)

    if (!configureLtoAndCombineBuild(buildConfig, tomlInfo)) {
        return Option<ModuleResolve>.None
    }

    if (tomlInfo.profile.build.analysisCompilePerformance) {
        buildConfig.globalConfig.isAnalysisCompilePerformance = true
    }

    if (tomlInfo.profile.build.incremental) {
        buildConfig.isIncremental = true
    }

    configureCompilePipelineParallel(buildConfig, tomlInfo)

    let ltoCombineMode = resolveLtoCombineBuildMode(buildConfig)
    let resolves = ArrayList<ResolveItem>()
    let superPkgList = ArrayList<SuperPackageConfig>()
    for (k in dm.readyPkgs) {
        var pkg = dm.packageDepMap[k]
        if (pkg.outputType == CompilerPlugin) {
            if (pkg.isMacroPackage) {
                pkg.pluginTarget = None
                pkg.outputType = Dynamic
            } else {
                let target = buildConfig.pluginTarget ?? (pkg.pluginTarget ?? throw NoneValueException("Missing plugin target"))
                pkg.pluginTarget = target
                pkg.outputType = if (!pkg.isPluginRoot()) { Static } else if (target == "wasm") { Exe } else { Dynamic }
            }
        }
        if (let Some(v) <- pkg.superPkgCfg) {
            superPkgList.add(v)
        }
        if (ltoCombineMode.usesProjectCombine) {
            // Project lto-combine: root must not be imported; output types set in lto_combine_state.cj.
            if (!validateProjectCombineRootDependency(buildConfig, k, pkg.requires)) {
                return Option<ModuleResolve>.None
            }
            applyProjectCombinePackageOutputType(buildConfig, k, pkg)
        } else if (ltoCombineMode.usesModuleLtoCombine) {
            applyModuleLtoCombinePackageOutputType(buildConfig, k, pkg)
        }
        resolves.add(dm.packageDepMap[k])
    }
    if (!isScriptDep && !resolveCompilerPlugins(buildConfig, tomlInfo, resolves)) { return None }
    buildConfig.binDepMap = dm.binDepMap
    buildConfig.crossBinDepMap = dm.crossBinDepMap
    buildConfig.targetMacroMods = dm.targetMacroMods
    buildConfig.targetMacroPkgs = dm.targetMacroPkgs
    buildConfig.superPkgMap = dm.superPkgMap
    buildConfig.superPkgSubMap = dm.superPkgSubMap
    return ModuleResolve(
        resolves: resolves,
        binDeps: dm.binDepMap,
        crossBinDeps: dm.crossBinDepMap
    )
}

func profileDirectory(root: Path, isDebug: Bool, isMock: Bool): String {
    let dir = if (isMock) { root.join(MOCK) } else { root }
    dir.join(if (isDebug) { DEBUG } else { RELEASE }).toString()
}

func setFinalTargetDirectory(globalConfig: GlobalConfig, isCrossCompile: Bool, isDebug: Bool, isMock: Bool): (String,
    String) {
    let root = Path(globalConfig.targetDir)
    let nativeDir = profileDirectory(root, isDebug, isMock)
    let targetDir = if (isCrossCompile) {
        profileDirectory(root.join(crossCompileTarget), isDebug, isMock)
    } else { nativeDir }

    // Set CANGJIE_PATH variable.
    if (nativeDir != targetDir) {
        globalConfig.cjPathList.add(nativeDir)
    }
    globalConfig.cjPathList.add(targetDir)

    return (targetDir, nativeDir)
}

// Preserve the first provider of each package, including source packages.
func addBinaryDependencies(requires: HashMap<String, HashSet<String>>, bins: HashMap<String, BinDeps>): Unit {
    for ((_, deps) in bins) {
        for ((name, info) in deps.packageRequires) {
            requires.addIfAbsent(name, info.requires)
        }
    }
}

// Record package information in buildConfig.
func prepareBuild(buildConfig: BuildConfig, curResolveData: ModuleResolve): Unit {
    for (r in curResolveData.resolves) {
        buildConfig.requiresMap[r.fullName] = r.requires
        buildConfig.resolveItemMap[r.fullName] = r
    }

    buildConfig.packageList = PackageList(curResolveData.resolves)

    // Host macros must see host dependencies before cross-target libraries are added.
    addBinaryDependencies(buildConfig.requiresMap, curResolveData.binDeps)
    for (fullName in buildConfig.packageList.macros) {
        buildConfig.pkgRequireByMacro.add(all: getDepSet(fullName, buildConfig))
    }

    addBinaryDependencies(buildConfig.requiresMap, curResolveData.crossBinDeps)

    for ((_, jsonData) in buildConfig.jsonInformation) {
        jsonData.add(all: buildConfig.getOptionCacheData())
        if (resolveLtoCombineBuildMode(buildConfig).usesLto) {
            jsonData.add(buildConfig.ltoValue)
        }
    }

    let packages = HashSet<String>(buildConfig.packageList.all)
    for (pkgName in packages) {
        var ancestor = pkgName
        while (let Some(dot) <- ancestor.lastIndexOf(".")) {
            ancestor = ancestor[..dot]
            if (buildConfig.requiredForTests || packages.contains(ancestor)) {
                buildConfig.hasSubPkgs.add(ancestor)
            }
        }
    }

    return
}

@When[(os != "iOS") && (os != "macOS") && (env != "ohos") && (env != "android")]
func supportCompilePipelineParallel(target: String): Bool {
    !target.startsWith("wasm") && !target.contains("-ios") &&
        !target.contains("-darwin") && !target.contains("-macos") &&
        !target.contains("-ohos") && !target.contains("-android")
}

@When[(os == "iOS") || (os == "macOS") || (env == "ohos") || (env == "android")]
func supportCompilePipelineParallel(_: String): Bool { false }

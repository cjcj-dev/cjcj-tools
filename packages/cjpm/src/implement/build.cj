// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.time.*
import std.sort.*
import std.sync.*
import std.convert.*
import std.env.*
import std.fs.*

import stdx.encoding.json.*
import stdx.serialization.serialization.*

import cjpm.config.*
import cjpm.util.*

public let FIXED_SUBPACKAGE = HashSet<String>()
private let FIXED_SUBPACKAGE_MUTEX = Mutex()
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
    if (cmdOption.size == 0) {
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
                let target = buildConfig.pluginTarget ?? pkg.pluginTarget.getOrThrow()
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

// Record package information in buildConfig.
func prepareBuild(buildConfig: BuildConfig, curResolveData: ModuleResolve): Unit {
    for (r in curResolveData.resolves) {
        buildConfig.requiresMap[r.fullName] = r.requires
        buildConfig.resolveItemMap[r.fullName] = r
    }

    buildConfig.packageList = PackageList(curResolveData.resolves)

    for ((_, deps) in curResolveData.binDeps) {
        for ((fullName, info) in deps.packageRequires) {
            if (!buildConfig.requiresMap.contains(fullName)) {
                buildConfig.requiresMap[fullName] = info.requires
            }
        }
    }

    for (fullName in buildConfig.packageList.macros) {
        buildConfig.pkgRequireByMacro.add(all: getDepSet(fullName, buildConfig))
    }

    for ((_, deps) in curResolveData.crossBinDeps) {
        for ((fullName, info) in deps.packageRequires) {
            if (!buildConfig.requiresMap.contains(fullName)) {
                buildConfig.requiresMap[fullName] = info.requires
            }
        }
    }

    for ((_, jsonData) in buildConfig.jsonInformation) {
        jsonData.add(all: buildConfig.getOptionCacheData())
        if (resolveLtoCombineBuildMode(buildConfig).usesLto) {
            jsonData.add(buildConfig.ltoValue)
        }
    }

    for (pkgName in buildConfig.packageList.all) {
        if (buildConfig.packageList.isExe(pkgName)) {
            continue
        }
        let parentPkg: String = getParentPkgName(pkgName)
        if (buildConfig.packageList.all.contains(parentPkg) || buildConfig.requiredForTests) {
            buildConfig.hasSubPkgs.add(parentPkg)
        }
    }

    return
}

func parseLauncherPrefix(raw: String): Array<String> {
    let parts = ArrayList<String>()
    for (entry in raw.trimAscii().split(";", removeEmpty: true)) {
        if (!entry.trimAscii().isEmpty()) {
            parts.add(entry)
        }
    }
    return parts.toArray()
}

// Resolve the argv prefix only at compile call sites. Spaces within a list entry
// are literal, so a Windows executable path can be passed without shell quoting.
func cjcCompileCommand(args: ArrayList<String>): (String, ArrayList<String>) {
    let wrapper = parseLauncherPrefix(getVariable("CJPM_CJC_WRAPPER") ?? "")
    let prefix = if (wrapper.isEmpty()) {
        parseLauncherPrefix(getVariable("CANGJIE_COMPILER_LAUNCHER") ?? "")
    } else {
        wrapper
    }
    if (prefix.isEmpty()) {
        return (compileTool(), args)
    }

    let wrappedArgs = ArrayList<String>()
    for (i in 1..prefix.size) {
        wrappedArgs.add(prefix[i])
    }
    wrappedArgs.add(state.cjcPath)
    wrappedArgs.add(all: args)
    return (prefix[0], wrappedArgs)
}

// Call cjc to compile.
func startBuild(buildConfig: BuildConfig, res: ModuleResolve): Bool {
    var flag: Bool = true
    try {
        flag = parallelBuild(res, buildConfig)
    } catch (e: Exception) {
        eprintln(e.toString())
        return false
    }

    if (!flag) {
        return false
    }

    return buildCodeCheck(buildConfig)
}

func addCompileCost(compilePerformanceTargetDir : String): Unit {
    sortCompileCost(compilePerformanceTargetDir)
    var SHOW_CACHEPath = Path(compilePerformanceTargetDir).join("time_cost.json").toString()
    var COMMAND_CACHEPath = Path(compilePerformanceTargetDir).join("package_command.json").toString()
    var CJPM_COMPILE_INFOPath = Path(compilePerformanceTargetDir).join("memory_cost.json").toString()
    createAndWriteFile(SHOW_CACHEPath, SHOW_CACHE.serialize().toJson().toJsonString())
    createAndWriteFile(COMMAND_CACHEPath, COMMAND_CACHE.serialize().toJson().toJsonString())
    createAndWriteFile(CJPM_COMPILE_INFOPath,CJPM_COMPILE_INFO.serialize().toJson().toJsonString())
}

func sortCompileCost(compilePerformancePath : String): Unit {
    var startMap = HashMap<String, Int64>()
    var endMap = HashMap<String, Int64>()
    var allPkgs = ArrayList<String>()
    for (k in SHOW_CACHE) {
        if (k.ph == "B") {
            allPkgs.add(k.name)
            startMap[k.name] = k.ts
        } else {
            endMap[k.name] = k.ts
        }
    }
    let pkgSize = allPkgs.size
    var threadTime = Array<Int64>(pkgSize, repeat: 0)
    var threadQueue = HashMap<String, Int64>()
    for (name in allPkgs) {
        for (i in 0..threadTime.size) {
            if (startMap[name] >= threadTime[i]) {
                threadQueue[name] = i
                threadTime[i] = endMap[name]
                break
            }
        }
    }

    for (cache in SHOW_CACHE) {
        cache.tid = threadQueue[cache.name]
    }

    var timeCache = HashMap<String, String>()
    for (k in allPkgs) {
        timeCache[k] = ((endMap[k] - startMap[k]) * Duration.millisecond).toString()
    }
    var timeCachePath = Path(compilePerformancePath).join("time-cache.json").toString()
    createAndWriteFile(timeCachePath, timeCache.serialize().toJson().toJsonString())

    return
}

func constructCjcInvocation(compileTask: CompileTask, buildConfig: BuildConfig): ArrayList<String> {
    let res: ArrayList<String> = ArrayList<String>()

    if (let Some(obj) <- compileTask.prevStageObj) {
        res.add(obj)
    } else {
        res.add(all: ["-p", compileTask.packagePath])
    }

    res.add(all: appendImportPaths(compileTask, buildConfig))
    res.add(all: appendCommandOptions(compileTask))
    if (compileTask.prevStageObj.isNone()) {
        if (let Some(pkg) <- buildConfig.resolveItemMap.get(compileTask.fullName)) {
            res.add(all: pkg.pluginArgs)
        }
    }
    if (compileTask.outputType != Obj) {
        res.add(all: getDepLinkCommand(compileTask, buildConfig))
    }

    res.add(all: appendCompilerOptions(compileTask))
    res.add(all: buildScriptTaskArgs(compileTask))
    return res
}

func isOptimizationOption(option: String): Bool {
    option == "-O" || option == "-O0" || option == "-O1" || option == "-O2" ||
    option == "-O3" || option == "-Os" || option == "-Oz"
}

// Shared by the actual invocation and its incremental input. Dependency paths
// are constructed separately after their producing tasks have completed.
func appendCompilerOptions(compileTask: CompileTask): ArrayList<String> {
    let compileArgs = ArrayList<String>()
    for (option in compileTask.customizedOption) {
        compileArgs.add(all: extractOptionByString(option))
    }
    compileArgs.add(all: extractOptionByString(compileTask.compileOption))
    compileArgs.add(all: extractOptionByString(compileTask.overrideOption))
    let res = ArrayList<String>()
    if (let Some(level) <- compileTask.optLevel) {
        for (arg in compileArgs) {
            if (!isOptimizationOption(arg)) {
                res.add(arg)
            }
        }
        res.add("-O${level}")
    } else {
        res.add(all: compileArgs)
    }
    res.add(all: appendLinkOption(compileTask))
    res.add(all: getTypeCommand(compileTask))
    appendWasmJsAssetArgs(res, compileTask.wasmJsAssets)
    return res
}

// These compiler options can consume a separate string that itself looks like a flag.
private let CJC_STRING_OPTIONS = HashSet<String>([
    "--diagnostic-format", "--backend", "--cfg", "--trimpath", "--mock", "-o", "--output", "--output-dir", "--output-javagen-dir", "--objc-interop-output-dir",
    "--runtime-abi", "--lto-staticlib-format", "--lto-keep-pkg-visibility", "--deserialize-chir-and-dump", "--chir-wfc",
    "--sanitizer-coverage-level", "--render-chir", "--int-overflow", "--opt-options", "--llc-options", "--link-option", "--link-options", "-L",
    "--library-path", "-l", "--library", "-B", "--toolchain", "--target", "--wasm-wit", "--wasm-world",
    "--wasm-adapter", "--wasm-js-asset", "--target-cpu", "--target-features", "--sysroot", "--output-type", "--compile-target",
    "--opt-pass-options", "--module-name", "-p", "--package", "--import-path", "--plugin", "--plugin-option", "--common-part-cjo",
    "--common-part-chir", "--save-temps", "--warn-off", "-Woff", "--warn-on", "-Won", "--error-count-limit",
    "-j", "--jobs", "--apc-split-num", "--sanitize", "--obf-sym-input-mapping", "--obf-sym-output-mapping",
    "--obf-apply-mapping-file", "--obf-sym-prefix", "--obf-config", "--obf-level", "--obf-seed", "--print-bchir",
    "--stack-trace-format", "--pgo-use", "--pgo-instr-use", "--runtime-config", "--lang"
])

func hasLtoCompileOption(option: String): Bool {
    let tokens = splitOptionTokens(option, shellComments: true)
    var i = 0
    while (i < tokens.size) {
        let token = tokens[i]
        if (token == "--lto=thin" || token == "--lto=full") {
            return true
        }
        if (token == "--lto" && i + 1 < tokens.size && (tokens[i + 1] == "thin" || tokens[i + 1] == "full")) {
            return true
        }
        i += if (CJC_STRING_OPTIONS.contains(token)) { 2 } else { 1 }
    }
    return false
}

func splitLinkOptionTokens(raw: String): ArrayList<String> {
    splitOptionTokens(raw) |> filter { token => !token.isEmpty() } |> collectArrayList
}

private func splitOptionTokens(raw: String, shellComments!: Bool = false): ArrayList<String> {
    let tokens = ArrayList<String>()
    let current = ArrayList<Rune>()
    var quoteChar: ?Rune = None
    var escaped = false
    var tokenStarted = false
    var inComment = false
    for (r in raw.runes()) {
        if (inComment) {
            inComment = r != r'\n'
            continue
        }
        if (escaped) {
            if (r == r'"' || r == r'\\') {
                current.add(r)
            } else {
                current.add(r'\\')
                current.add(r)
            }
            escaped = false
            continue
        }
        match (quoteChar) {
            case Some(q) =>
                if (q == r'"' && r == r'\\') {
                    escaped = true
                } else if (r == q) {
                    quoteChar = None
                } else {
                    current.add(r)
                }
            case None =>
                if (r == r' ' || r == r'\t' || r == r'\r' || r == r'\n') {
                    if (tokenStarted) {
                        tokens.add(String(current.toArray()))
                        current.clear()
                        tokenStarted = false
                    }
                } else if (shellComments && r == r'#' && !tokenStarted) {
                    inComment = true
                } else if (r == r'"' || r == r'\'') {
                    quoteChar = Some(r)
                    tokenStarted = true
                } else {
                    current.add(r)
                    tokenStarted = true
                }
        }
    }
    if (escaped) {
        current.add(r'\\')
    }
    if (tokenStarted) {
        tokens.add(String(current.toArray()))
    }
    return tokens
}

func isExternalLinkInputPath(token: String): Bool {
    if (token.isEmpty() || token.startsWith("-")) {
        return false
    }
    let lower = token.toAsciiLower()
    lower.endsWith(".o") || lower.endsWith(".a") || lower.endsWith(".obj") || lower.endsWith(".lib")
}

func isDarwinLoaderPlaceholder(token: String): Bool {
    token == "@executable_path" || token.startsWith("@executable_path/") ||
    token == "@loader_path" || token.startsWith("@loader_path/") ||
    token == "@rpath" || token.startsWith("@rpath/")
}

func resolveLinkInputPath(token: String, rootPath: String, modulePath: String, baseDir!: ?String = None): Path {
    let raw = Path(token)
    if (raw.isAbsolute()) {
        return raw
    }
    if (let Some(parentDir) <- baseDir && !parentDir.isEmpty()) {
        let fromParent = Path(parentDir).join(token)
        if (exists(fromParent)) {
            return fromParent
        }
    }
    let fromRoot = Path(rootPath).join(token)
    if (exists(fromRoot)) {
        return fromRoot
    }
    if (!modulePath.isEmpty()) {
        let fromModule = Path(modulePath).join(token)
        if (exists(fromModule)) {
            return fromModule
        }
    }
    return fromRoot
}

func fingerprintLinkInputFile(path: Path): String {
    try {
        let file = FileInfo(canonicalize(path))
        if (!file.isRegular()) {
            return "missing"
        }
        if (let Some(hash) <- hashArtifactFile(file.path)) {
            return "${file.size}:${hash}"
        }
        return "missing"
    } catch (_: Exception) {
        return "missing"
    }
}

private func resolvePrebuiltBinLibFiles(info: RequiresPackagesInfo, compileTask: CompileTask): ArrayList<Path> {
    let files = ArrayList<Path>()
    let processedLibName = swapOrgName(info.libName)
    let dir = Path(info.libPath)
    let isLto = compileTask.combineFlags.isLto
    let iosCombineBitcodeOnly = isIosLtoCombineLinkTask(compileTask)
    let ltoFile = dir.join(makeLtoName(processedLibName))
    if (fileExists(ltoFile) && (iosCombineBitcodeOnly || isLto)) {
        files.add(ltoFile)
        return files
    }
    if (iosCombineBitcodeOnly) {
        return files
    }
    let candidates = [
        dir.join(makeCangjieStaticlibName(processedLibName)),
        dir.join("lib${processedLibName}.so"),
        dir.join("lib${processedLibName}.dll"),
        dir.join("lib${processedLibName}.dylib")
    ]
    var found = false
    for (candidate in candidates) {
        if (fileExists(candidate)) {
            files.add(candidate)
            found = true
        }
    }
    if (!found && fileExists(ltoFile)) {
        files.add(ltoFile)
    }
    return files
}

private func resolveCLibFiles(dir: String, libName: String): ArrayList<Path> {
    let files = ArrayList<Path>()
    let base = Path(dir)
    if (libName.startsWith(":")) {
        let explicit = base.join(libName.removePrefix(":"))
        if (fileExists(explicit)) {
            files.add(explicit)
        }
        return files
    }
    let candidates = [
        base.join("lib${libName}.a"),
        base.join("lib${libName}.so"),
        base.join("lib${libName}.dylib"),
        base.join("lib${libName}.dll"),
        base.join("${libName}.lib"),
        base.join("${libName}.a"),
        base.join("${libName}.so"),
        base.join("${libName}.dylib"),
        base.join("${libName}.dll")
    ]
    for (candidate in candidates) {
        if (fileExists(candidate)) {
            files.add(candidate)
        }
    }
    return files
}

func externalDependencyCacheOptions(compileTask: CompileTask, buildConfig: BuildConfig): ArrayList<String> {
    let out = ArrayList<String>()
    let linkStrategy = resolveCompileTaskLinkStrategy(compileTask)
    let linksDeps = compileTask.outputType != Obj && match (linkStrategy) {
        case NoLink => false
        case _ => true
    }

    let depNames = getDepSet(compileTask, buildConfig)
    if (match (linkStrategy) { case ModuleCombineLink => true case _ => false }) {
        for (forcedLib in compileTask.subPkgSet) {
            depNames.add(all: getDepSet(forcedLib, buildConfig))
        }
    }

    let binDepMap = selectBinDepMap(compileTask, buildConfig)
    let resolvedBins = HashMap<String, RequiresPackagesInfo>()
    for ((_, eachModuleDepMap) in binDepMap) {
        for (depName in eachModuleDepMap.packageRequiresSort) {
            if (depNames.contains(depName) && !resolvedBins.contains(depName)) {
                resolvedBins[depName] = eachModuleDepMap.packageRequires[depName]
            }
        }
    }
    let binNames = ArrayList<String>(resolvedBins.keys())
    sort(binNames, by: cmpStr, stable: true)
    for (depName in binNames) {
        let info = resolvedBins[depName]
        let cjoPath = Path(info.libPath).join("${swapOrgName(depName)}.cjo")
        if (fileExists(cjoPath)) {
            out.add("cjpm-bindep-cjo:${depName.size}:${depName}:${fingerprintLinkInputFile(cjoPath)}")
        }
        if (info.isMacroPackage || linksDeps) {
            for (libFile in resolvePrebuiltBinLibFiles(info, compileTask)) {
                let libStr = libFile.toString()
                out.add("cjpm-bindep-lib:${libStr.size}:${libStr}:${fingerprintLinkInputFile(libFile)}")
            }
        }
    }

    if (linksDeps && !isIosModuleLtoCombineRootCompileTask(compileTask)) {
        let cLibNameList = ArrayList<String>([compileTask.rootPkgName])
        for (depName in buildConfig.packageList.all) {
            if (depNames.contains(depName)) {
                cLibNameList.add(getRootPkgName(depName))
            }
        }
        let cLibArgs = getCLibLinkStr(getCLibLinkMap(compileTask, buildConfig), cLibNameList)
        let searchDirs = ArrayList<String>()
        let seenFiles = HashSet<String>()
        let cLibEntries = ArrayList<String>()
        var currentDir: ?String = None
        var i: Int64 = 0
        while (i < cLibArgs.size) {
            let token = cLibArgs[i]
            if (token == "-L" && i + 1 < cLibArgs.size) {
                let dir = cLibArgs[i + 1]
                currentDir = Some(dir)
                if (!searchDirs.contains(dir)) {
                    searchDirs.add(dir)
                }
                i += 2
                continue
            }
            if (token.startsWith("-l") && token.size > 2) {
                let libName = token.removePrefix("-l")
                let dirsToCheck = ArrayList<String>()
                if (let Some(dir) <- currentDir) {
                    dirsToCheck.add(dir)
                }
                for (dir in searchDirs where !dirsToCheck.contains(dir)) {
                    dirsToCheck.add(dir)
                }
                for (dir in dirsToCheck) {
                    for (libFile in resolveCLibFiles(dir, libName)) {
                        let libStr = libFile.toString()
                        if (seenFiles.add(libStr)) {
                            cLibEntries.add("cjpm-ffi-lib:${libStr.size}:${libStr}:${fingerprintLinkInputFile(libFile)}")
                        }
                    }
                }
            }
            i += 1
        }
        sort(cLibEntries, by: cmpStr, stable: true)
        out.add(all: cLibEntries)
    }

    return out
}

func collectLinkInputCacheOptions(tokens: ArrayList<String>, rootPath: String, modulePath: String,
    out: ArrayList<String>, visitedRsp: HashSet<String>, rspDir!: ?String = None): Unit {
    var index = 0
    while (index < tokens.size) {
        let token = tokens[index]
        index += 1
        if (token == "-rpath" || token == "-install_name") {
            if (index < tokens.size) {
                index += 1
            }
            continue
        }
        if (token == "--dynamic-list" || token == "--version-script" || token == "-exported_symbols_list") {
            if (index < tokens.size) {
                let scriptPath = tokens[index]
                index += 1
                let resolved = resolveLinkInputPath(scriptPath, rootPath, modulePath)
                out.add("cjpm-link-script:${scriptPath.size}:${scriptPath}:${fingerprintLinkInputFile(resolved)}")
            }
            continue
        }
        if (token.startsWith("--dynamic-list=") && token.size > 15) {
            let scriptPath = token[15..]
            let resolved = resolveLinkInputPath(scriptPath, rootPath, modulePath)
            out.add("cjpm-link-script:${scriptPath.size}:${scriptPath}:${fingerprintLinkInputFile(resolved)}")
            continue
        }
        if (token.startsWith("--version-script=") && token.size > 17) {
            let scriptPath = token[17..]
            let resolved = resolveLinkInputPath(scriptPath, rootPath, modulePath)
            out.add("cjpm-link-script:${scriptPath.size}:${scriptPath}:${fingerprintLinkInputFile(resolved)}")
            continue
        }
        if (token.startsWith("-exported_symbols_list=") && token.size > 23) {
            let scriptPath = token[23..]
            let resolved = resolveLinkInputPath(scriptPath, rootPath, modulePath)
            out.add("cjpm-link-script:${scriptPath.size}:${scriptPath}:${fingerprintLinkInputFile(resolved)}")
            continue
        }
        if (token.startsWith("@") && token.size > 1 && !isDarwinLoaderPlaceholder(token)) {
            let rspPath = token[1..]
            let resolved = resolveLinkInputPath(rspPath, rootPath, modulePath, baseDir: rspDir)
            let stamp = fingerprintLinkInputFile(resolved)
            let key = try { canonicalize(resolved).toString() } catch (_: Exception) { resolved.toString() }
            if (visitedRsp.contains(key)) {
                continue
            }
            visitedRsp.add(key)
            out.add("cjpm-link-rsp:${rspPath.size}:${rspPath}:${stamp}")
            if (stamp != "missing") {
                try {
                    let content = String.fromUtf8(File.readFrom(resolved))
                    let parentDir = resolved.parent.toString()
                    collectLinkInputCacheOptions(splitLinkOptionTokens(content), rootPath, modulePath, out, visitedRsp,
                        rspDir: if (parentDir.isEmpty()) { rspDir } else { Some(parentDir) })
                } catch (_: Exception) {}
            }
            continue
        }
        if (isExternalLinkInputPath(token)) {
            let resolved = resolveLinkInputPath(token, rootPath, modulePath)
            out.add("cjpm-link-input:${token.size}:${token}:${fingerprintLinkInputFile(resolved)}")
        }
    }
}

func linkInputCacheOptions(linkOption: String, rootPath: String, modulePath: String): ArrayList<String> {
    let out = ArrayList<String>()
    if (linkOption.isEmpty()) {
        return out
    }
    let visitedRsp = HashSet<String>()
    collectLinkInputCacheOptions(splitLinkOptionTokens(linkOption), rootPath, modulePath, out, visitedRsp)
    return out
}

func appendWasmJsAssetArgs(args: ArrayList<String>, assets: ArrayList<String>): Unit {
    for (asset in assets) {
        args.add("--wasm-js-asset")
        args.add(asset)
    }
}

func wasmAssetCacheOptions(modulePath: String, assets: ArrayList<String>): ArrayList<String> {
    let res = ArrayList<String>()
    for (asset in assets) {
        let path = Path(modulePath).join(asset)
        let contentHash = hashArtifactFile(path)?.toString() ?? "missing"
        res.add("cjpm-wasm-js-asset:${modulePath.size}:${modulePath}${asset.size}:${asset}:${contentHash}")
    }
    res
}

func wasmDependencyAssetCacheOptions(dependencies: Iterable<String>,
    packages: HashMap<String, ResolveItem>): ArrayList<String> {
    let options = ArrayList<String>()
    for (name in dependencies) {
        if (let Some(pkg) <- packages.get(name) && !pkg.isMacroPackage) {
            options.add(all: wasmAssetCacheOptions(pkg.modulePath, pkg.wasmJsAssets))
        }
    }
    options
}

func appendImportPaths(compileTask: CompileTask, buildConfig: BuildConfig): ArrayList<String> {
    let res = ArrayList<String>()

    // When user wants to use multiplatform dependency without writing a multiplatform project
    // we must give user access to all desirable source set scopes
    let features = if (compileTask.isMultiplatform) {
        compileTask.featureMapping.addFeature(compileTask.sourceSetFeatures).collect()
    } else { compileTask.allEnabledFeatures }

    let importPaths = if (isWasmTarget(compileTask.target)) {
        wasmGuestImportPaths(compileTask.targetDir, buildConfig.globalConfig.nativeDir,
            buildConfig.resolveItemMap.values(), buildConfig.binDepMap, buildConfig.crossBinDepMap)
    } else if (!buildConfig.isCrossCompile || !isWasmCrossCompile()) {
        buildConfig.globalConfig.cjPathList
    } else {
        let paths = ArrayList<String>([compileTask.targetDir])
        paths.add(all: getPackageRequires(buildConfig.binDepMap))
        paths
    }
    for (p in importPaths) {
        if (directoryExists(p)) {
            res.add("--import-path=${p}")
        }
    }

    let dependencies = getDepSet(compileTask, buildConfig)
    let bestFitFeatures = buildConfig.packageList.bestFitFeatures(features)
    let CJMPPathSet = HashSet<String>()
    for (depName in dependencies) {
        if (let Some(suffix) <- bestFitFeatures.get(depName)) {
            let depRootName: String = getRootPkgName(depName)
            let libPath = Path(compileTask.targetDir).join(swapOrgName(depRootName)).join(suffix).toString()
            CJMPPathSet.add(libPath)
        }
    }
    res.add(all: CJMPPathSet |> map { p => "--import-path=${p}"} |> collectArray)
    return res
}

// Options whose value names a file. Its content is a build input as well as its path.
let COMPILER_INPUT_OPTIONS: Array<String> = ["--wasm-wit=", "--wasm-adapter=", "--pgo-use="]

func isWasmComponentOption(flag: String): Bool {
    flag == "--wasm-wit" || flag == "--wasm-world" || flag == "--wasm-adapter" ||
        flag.startsWith("--wasm-wit=") || flag.startsWith("--wasm-world=") || flag.startsWith("--wasm-adapter=")
}

private func isSeparatedValueOption(flag: String, names: Array<String>): Bool {
    for (name in names) {
        if (flag == name) { return true }
    }
    false
}

func compilerFlagsForTarget(flags: Collection<String>, target: String, secondaryGuest!: Bool = false): ArrayList<String> {
    let isWasm = isWasmTarget(target)
    let isComponent = isWasmComponentTarget(target)
    let isWasip3 = isWasmWasip3Target(target)
    let items = flags.iterator() |> collectArray
    let filtered = ArrayList<String>()
    var i: Int64 = 0
    while (i < items.size) {
        let flag = items[i]
        if (flag == "--wasm-async" && !isWasip3) { i += 1; continue }
        if ((flag == "--wasm-jspi" || flag == "--wasm-stack-switching" ||
            flag == "--wasm-wide-arithmetic" || flag == "--wasm-fp16") && !isWasm) { i += 1; continue }
        if (isWasmComponentOption(flag) && !isComponent) {
            i += if (isSeparatedValueOption(flag, ["--wasm-wit", "--wasm-world", "--wasm-adapter"]) && i + 1 < items.size) { 2 } else { 1 }
            continue
        }
        if ((flag == "--pgo-gen" || flag.startsWith("--pgo-gen=")) && isWasm) {
            i += if (flag == "--pgo-gen" && i + 1 < items.size && !items[i + 1].startsWith("-")) { 2 } else { 1 }
            continue
        }
        if (secondaryGuest) {
            if (flag == "--freestanding" || flag.startsWith("--runtime-abi=") ||
                flag.startsWith("--target-features=") || flag.startsWith("--pgo-use=")) {
                i += 1; continue
            }
            if (isSeparatedValueOption(flag, ["--runtime-abi", "--target-features", "--pgo-use"])) {
                i += if (i + 1 < items.size) { 2 } else { 1 }
                continue
            }
        }
        filtered.add(flag)
        i += 1
    }
    filtered
}

func compilerInputCacheOptions(options: Collection<String>): ArrayList<String> {
    let res = ArrayList<String>()
    for (option in options) {
        for (prefix in COMPILER_INPUT_OPTIONS where option.startsWith(prefix)) {
            let path = Path(option[prefix.size..])
            if (let Some(hash) <- if (directoryExists(path.toString())) { hashWasmArtifactTree(path) } else { hashArtifactFile(path) }) {
                res.add("${option}:${hash}")
            }
        }
    }
    res
}

func appendCommandOptions(compileTask: CompileTask): ArrayList<String> {
    let res = ArrayList<String>()
    if (state.isExperimental ||
        ((compileTask.outputType == Obj || compileTask.prevStageObj.isSome()) && state.objOutputRequiresExperimental)) {
        res.add("--experimental")
    }
    if (compileTask.isCrossCompile) {
        res.add("--target=${compileTask.target}")
    }
    if (compileTask.wasmThreads && isWasmTarget(compileTask.target) && !isWasmComponentTarget(compileTask.target)) {
        res.add("--wasm-threads")
    }
    let effectiveFlags = compilerFlagsForTarget(compileTask.compilerFlags, compileTask.target)
    var flagIdx: Int64 = 0
    while (flagIdx < effectiveFlags.size) {
        let flag = effectiveFlags[flagIdx]
        // Only an executable or dynamic library is wrapped in a component.
        if (isWasmComponentOption(flag) && compileTask.outputType != Exe && compileTask.outputType != Dynamic) {
            flagIdx += if (isSeparatedValueOption(flag, ["--wasm-wit", "--wasm-world", "--wasm-adapter"]) &&
                flagIdx + 1 < effectiveFlags.size) { 2 } else { 1 }
            continue
        }
        res.add(flag)
        flagIdx += 1
    }
    if (compileTask.isDebug) {
        res.add("-g")
    }
    if (compileTask.isCov) {
        res.add("--coverage")
    }
    if (compileTask.mockSupported) {
        res.add("--mock=on")
    }
    if (compileTask.outputType != Chir && !compileTask.hasSubPkgs && !compileTask.requiredForTests) {
        res.add("--no-sub-pkg")
    }
    res.add("--output-dir=${compileTask.targetPath}")
    res
}

func appendLinkOption(compileTask: CompileTask): ArrayList<String> {
    if (compileTask.linkOption.isEmpty()) {
        return ArrayList<String>()
    }
    if (compileTask.outputType == Obj || (compileTask.outputType == Static && !compileTask.requiredForTests)) {
        return ArrayList<String>()
    }
    return ArrayList<String>(["--link-options", compileTask.linkOption])
}

func getDepLinkCommand(compileTask: CompileTask, buildConfig: BuildConfig): ArrayList<String> {
    let res = ArrayList<String>()

    // Link strategy is resolved in lto_combine_mode.cj (see CompileTaskLinkStrategy).
    match (resolveCompileTaskLinkStrategy(compileTask)) {
        case ModuleCombineLink =>
            res.add(all: getBuildArgs(compileTask, buildConfig))
            res.add(all: getForcedLibArgs(compileTask, buildConfig))
        case ProjectCombineLink =>
            res.add(all: getLtoCombineBuildArgs(compileTask, buildConfig))
        case StandardLink =>
            res.add(all: getBuildArgs(compileTask, buildConfig))
        case NoLink => ()
    }

    return res
}

func getOutput(compileTask: CompileTask): Option<String> {
    match (compileTask.outputType) {
        case Static =>
            if (compileTask.combineFlags.isLto && !isIosLtoCombineLinkTask(compileTask)) {
                makeLtoName(compileTask.filename)
            } else {
                makeCangjieStaticlibName(compileTask.filename)
            }
        case Dynamic => makeTargetDylibName(compileTask.filename, compileTask.target)
        case Exe => makeTargetExeName(compileTask.filename, compileTask.target)
        case Obj => compileTask.objectFileName
        case _ => None
    }
}

func getTypeCommand(compileTask: CompileTask): ArrayList<String> {
    let res = ArrayList<String>()
    if (compileTask.shouldProfileCompilation) {
        res.add("--profile-compile-time")
        res.add("--profile-compile-memory")
    }

    if (compileTask.exportForTests) {
        res.add("--export-for-test")
    }

    for ((chirpath, commonCjo) in compileTask.prevStageArtifacts) {
        res.add("--common-part-chir=${chirpath}")
        res.add("--common-part-cjo=${commonCjo}")
    }

    if (compileTask.isMacro) {
        assertion { compileTask.outputType == Exe || compileTask.outputType == Dynamic }
        // There's an edgecase, when package with `macro package` header 
        // Does reexport of other macro package but is being compiled as executable
        if (compileTask.outputType == Dynamic) {
            res.add("--compile-macro")
            return res
        } 
    }


    appendLtoCompileArgs(res, compileTask)

    res.add("--output-type=${compileTask.outputType.asCompilerArg}")

    if (let Some(v) <- compileTask.compileTargetOutput) {
        res.add("--compile-target=${v.asCompilerArg}")
    }

    if (let Some(output) <- getOutput(compileTask)) {
        res.add("-o=${output}")
    }

    res.add(all: compileTask.supressed)
    return res
}

// A host macro stays on the host even during a cross build. An empty selected table
// is authoritative: libraries for the other platform cannot be used as a fallback.
func selectBinDepMap(isCrossCompile: Bool, host: HashMap<String, BinDeps>,
    target: HashMap<String, BinDeps>): HashMap<String, BinDeps> {
    if (isCrossCompile) { target } else { host }
}

func selectBinDepMap(compileTask: CompileTask, buildConfig: BuildConfig): HashMap<String, BinDeps> {
    selectBinDepMap(compileTask.isCrossCompile, buildConfig.binDepMap, buildConfig.crossBinDepMap)
}

func getBuildArgs(compileTask: CompileTask, buildConfig: BuildConfig): ArrayList<String> {
    let res = ArrayList<String>()
    // Record dependent root packages
    let cLibNameList = ArrayList<String>([compileTask.rootPkgName])

    // Record dependent package names
    let linkSort: HashSet<String> = getDepSet(compileTask, buildConfig)

    let allOptions = ArrayList<String>()
    let libPathSet = HashSet<String>()
    let stdDeps = StdDeps()

    let isLinkTask = match (compileTask.id) {
        case Link(_, _, _, _, _, _) => true
        case _ => false
    }

    let addStdDeps = { depName =>
        if (!isLinkTask) {
            return
        }
        if (let Some(resolveItem) <- buildConfig.resolveItemMap.get(depName)) {
            stdDeps.add(all: resolveItem.stdRequires)
        } else {
            eprintln(tr("Error: cannot find ResolveItem of ${depName}", "错误：找不到 ${depName} 的 ResolveItem"))
        }
    }

    addStdDeps(compileTask.fullName)
    for (index in (buildConfig.packageList.all.size - 1)..=0 : -1) {
        let depName = buildConfig.packageList.all[index]
        if (!linkSort.contains(depName)) {
            continue
        }

        let depRootName: String = getRootPkgName(depName)
        cLibNameList.add(depRootName, at: 0)
        if (buildConfig.packageList.isMacro(depName) || buildConfig.packageList.isTest(depName)) {
            continue
        }
        addStdDeps(depName)
        let libPath: String = if (let Some(suffix) <- buildConfig.packageList.productSuffixes.get(depName)) {
            Path(compileTask.targetDir).join(swapOrgName(depRootName)).join(suffix).toString()
        } else {
            Path(compileTask.targetDir).join(swapOrgName(depRootName)).toString()
        }

        let linkArray: ArrayList<String> = linkPackage(depName, libPath, compileTask)
        if (linkArray.size <= 1) {
            allOptions.add(all: linkArray)
            continue
        }
        if (libPathSet.contains(libPath)) {
            allOptions.add(linkArray[linkArray.size - 1])
        } else {
            allOptions.add(all: linkArray)
            libPathSet.add(libPath)
        }
    }

    let (libPathOptions, binStdDeps) = getLinkOptionForBindep(selectBinDepMap(compileTask, buildConfig),
        linkSort, compileTask)
    allOptions.add(all: libPathOptions)
    res.add(all: wrapLinkAsNeeded(allOptions, compileTask.target))
    if (!isIosModuleLtoCombineRootCompileTask(compileTask)) {
        res.add(all: getMinimizedCLibLinkStr(getCLibLinkMap(compileTask, buildConfig), cLibNameList))
    }

    if (isLinkTask) {
        stdDeps.add(all: binStdDeps)
        res.add(all: topoSort(stdDeps).iterator().map { std: String => "-lcangjie-std-${std.removePrefix("std.")}" } |> collectArray)
    }

    res
}

func getForcedLibArgs(compileTask: CompileTask, buildConfig: BuildConfig): ArrayList<String> {
    let res = ArrayList<String>()
    let cLibNameList = ArrayList<String>([compileTask.rootPkgName]) // Record dependent root packages
    let linkSort: HashSet<String> = getDepSet(compileTask, buildConfig) // Record dependent package names

    let allOptions = ArrayList<String>()
    let libPathSet = HashSet<String>()
    let binDepSet = HashSet<String>()
    let forcedLibSet: HashSet<String> = HashSet<String>(compileTask.subPkgSet)
    for (forcedLib in compileTask.subPkgSet) {
        forcedLibSet.add(all: getDepSet(forcedLib, buildConfig))
    }
    for (depName in forcedLibSet where !linkSort.contains(depName)) {
        if (buildConfig.superPkgMap.contains(compileTask.fullName) &&
            buildConfig.superPkgMap.contains(depName.split(".")[0]) &&
            compileTask.fullName != depName.split(".")[0]) {
            // combined libs have been connected already
            // sub-packages of combined libs will not be forced-linked
            continue
        }

        let depRootName: String = getRootPkgName(depName)
        if (buildConfig.packageList.isMacro(depName) || buildConfig.packageList.isTest(depName)) {
            continue
        }
        let libPath = Path(compileTask.targetDir).join(depRootName).toString()
        let linkArray: ArrayList<String> = forcedLinkPackage(depName, libPath, compileTask)
        if (linkArray.size <= 1 || libPathSet.add(libPath)) {
            allOptions.add(all: linkArray)
        } else {
            allOptions.add(linkArray[linkArray.size - 1])
        }
        binDepSet.add(all: getDepSet(depName, buildConfig))
    }

    // If a binary artifact is depended by the main package directly or indirectly, it will be collected by `getBuildArgs`.
    // But if it's also depended by a child package which is not depended by the main package directly or indirectly,
    // it will be added into `binDepSet`.
    // So we should remove it from `binDepSet` because we only need link it once.
    binDepSet.remove(all: linkSort)
    if (isIosModuleLtoCombineRootCompileTask(compileTask)) {
        allOptions.add(all: appendOptionForBindep(selectBinDepMap(compileTask, buildConfig), binDepSet, compileTask),
            at: 0)
        addForcedLibArgs(res, allOptions, compileTask.target)
        return res
    }
    allOptions.add(all: getForcedBinDep(compileTask, buildConfig, binDepSet))
    appendForcedCLibLinkOptions(allOptions, compileTask, buildConfig, cLibNameList)
    addForcedLibArgs(res, allOptions, compileTask.target)
    if (let Some(stdLinks) <- addStdLibsLink(compileTask.target)) {
        res.add(all: stdLinks)
    } else {
        println(tr("Warning: cannot find std dynamic libraries for target '${compileTask.target}' " +
            "from $CANGJIE_HOME/runtime/lib while compiling combined package ${compileTask.fullName}, " +
            "output may be invalid if sub packages import std libraries",
            "警告：编译合并包 ${compileTask.fullName} 时，在 $CANGJIE_HOME/runtime/lib 中找不到目标平台 '${compileTask.target}' 的 std 动态库；如果子包导入了 std 库，输出可能无效"))
    }

    return res
}

func getForcedBinDep(compileTask: CompileTask, buildConfig: BuildConfig, binDepSet: HashSet<String>): ArrayList<String> {
    let compileTarget = getCompileTarget()

    if (compileTarget.contains("darwin") || compileTarget.contains("apple")) {
        return getForcedBinDepForMac(compileTask, buildConfig, binDepSet)
    } else {
        return getForcedBinDepForLinuxOrWin(compileTask, buildConfig, binDepSet)
    }
}

func getForcedBinDepForLinuxOrWin(compileTask: CompileTask, buildConfig: BuildConfig,
    binDepSet: HashSet<String>): ArrayList<String> {
    return appendOptionForBindep(selectBinDepMap(compileTask, buildConfig), binDepSet, compileTask)
}

func getForcedBinDepForMac(compileTask: CompileTask, buildConfig: BuildConfig, binDepSet: HashSet<String>): ArrayList<String> {
    return getForcedBinDepPath(selectBinDepMap(compileTask, buildConfig), binDepSet, compileTask)
}

func getForcedBinDepPath(binDepMap: HashMap<String, BinDeps>, binDepSet: HashSet<String>,
    compileTask: CompileTask): ArrayList<String> {
    let libPathSet = ArrayList<String>()
    for ((_, eachModuleDepMap) in binDepMap) {
        for (index in (eachModuleDepMap.packageRequiresSort.size - 1)..=0 : -1) {
            let depName = eachModuleDepMap.packageRequiresSort[index]
            if (!binDepSet.contains(depName)) {
                continue
            }
            let info = eachModuleDepMap.packageRequires[depName]
            if (info.isMacroPackage) {
                continue
            }
            let linkArray: ArrayList<String> = forcedLinkPackage(info.libName, info.libPath, compileTask)
            libPathSet.add(all: linkArray)
        }
    }
    return libPathSet
}

func addForcedLibArgs(res: ArrayList<String>, allOptions: ArrayList<String>, compileTarget: String): Unit {
    if (compileTarget.contains("darwin") || compileTarget.contains("apple")) {
        var pathSet = HashSet<String>()
        var linkArr = ArrayList<String>()
        var index = 0
        var optionsNameSet = HashSet<String>()
        while (index < allOptions.size) {
            if (allOptions[index] != "-L") {
                res.add("--link-options=-force_load ${allOptions[index]}")
                index += 1
                continue
            }
            if (!pathSet.contains(allOptions[index + 1])) {
                linkArr.add(allOptions[index])
                linkArr.add(allOptions[index + 1])
                pathSet.add(allOptions[index + 1])
            }
            if (!optionsNameSet.contains(allOptions[index + 2])) {
                linkArr.add(allOptions[index + 2])
                optionsNameSet.add(allOptions[index + 2])
            }
            index += 3
        }
        res.add(all: linkArr)
    } else {
        if (!allOptions.isEmpty()) {
            res.add("--link-options=--whole-archive")
            res.add(all: allOptions)
            res.add("--link-options=--no-whole-archive")
        }
    }
}

// find dependent package names of a package if we need to know if it's combined
public func getDepSet(compileTask: CompileTask, buildConfig: BuildConfig): HashSet<String> {
    let superPkgMap: ?HashMap<String, SuperPackageConfig> =
        if (compileTask.combineFlags.isCombined) { buildConfig.superPkgMap } else { None }
    getDepSet(compileTask.fullName, buildConfig.requiresMap, buildConfig.superPkgSubMap,
        isForMacroRequire: buildConfig.packageList.isMacro(compileTask.fullName), superPkgMap: superPkgMap)
}

// find dependet package names of a package when we don't need to know if it's combined
public func getDepSet(fullName: String, buildConfig: BuildConfig): HashSet<String> {
    getDepSet(fullName, buildConfig.requiresMap, buildConfig.superPkgSubMap, isForMacroRequire: buildConfig.packageList.isMacro(fullName))
}

public func getDepSet(fullName: String, requiresMap: HashMap<String, HashSet<String>>,
    superPkgSubMap: HashMap<String, String>, isForMacroRequire!: Bool = false, superPkgMap!: ?HashMap<String, SuperPackageConfig> = None): HashSet<String> {
    var linkPkgs = HashSet<String>()
    var queue = ArrayList<String>()
    queue.add(fullName)
    let currentRoot = fullName.split(".")[0]
    while (queue.size != 0) {
        var cur = queue[0]
        queue.remove(at: 0)
        if (!requiresMap.contains(cur)) {
            continue
        }
        for (k in requiresMap[cur]) {
            var finalPkg = k

            // for bin-dependencies, if lib of sub pkg does not exist,
            // but lib of its root exists, use root lib instead
            if (!isForMacroRequire && superPkgSubMap.contains(k)) {
                printSuperPkgWarn(k)
                finalPkg = superPkgSubMap[k]
            }

            // for sub packages in other combined module,
            // if current module is combined, use root lib instead
            let finalRoot = k.split(".")[0]
            if (let Some(superPkgMap) <- superPkgMap && superPkgMap.contains(finalRoot) && (finalRoot != currentRoot)) {
                linkPkgs.add(finalRoot)
                continue
            }

            if (!linkPkgs.contains(finalPkg)) {
                linkPkgs.add(finalPkg)
                queue.add(finalPkg)
            }
        }
    }
    return linkPkgs
}

public func printSuperPkgWarn(subPkgName: String): Unit {
    let shouldWarn = synchronized(FIXED_SUBPACKAGE_MUTEX) {
        FIXED_SUBPACKAGE.add(subPkgName)
    }
    if (shouldWarn) {
        eprintln(tr("Warning: binary package '${subPkgName}' may be combined by " +
            "'lib${subPkgName.split(".")[0]}${DYLIB_POSTFIX}', cjpm will use combined package instead",
            "警告：二进制包 '${subPkgName}' 可能已合并到 'lib${subPkgName.split(".")[0]}${DYLIB_POSTFIX}'，cjpm 将改用合并后的包"))
    }
}

func addStdLibsLink(compileTarget: String): ?ArrayList<String> {
    let isTargetLinux = compileTarget.contains("linux")
    let cjHome = getVariable("CANGJIE_HOME") ?? return None
    let runtimePath = Path(cjHome).join("runtime").join("lib").toString()
    if (directoryExists(runtimePath)) {
        let (platform, framework) = getTargetKeywords(compileTarget)

        // get directory of std dylib
        let runtimeDirList = getDirectoryList(runtimePath)
        var runtimeLibPath = ""
        for (dirInfo in runtimeDirList) {
            if (checkRuntimeLibDir(dirInfo.name, platform, framework)) {
                runtimeLibPath = dirInfo.path.toString()
                break
            }
        }
        if (runtimeLibPath.isEmpty()) {
            return None
        }

        // get dylibs
        let libSet = HashSet<String>()
        for (fileInfo in getFileList(runtimeLibPath)) {
            libSet.add(fileInfo.name)
        }

        // add links
        if (!libSet.isEmpty()) {
            let res = ArrayList<String>()
            if (isTargetLinux) {
                res.add("--link-options=--as-needed")
            }
            for (lib in libSet) {
                res.add("-l:${lib}")
            }
            if (isTargetLinux) {
                res.add("--link-options=--no-as-needed")
            }
            return res
        }
    }
    return None
}

func getTargetKeywords(compileTarget: String): (String, String) {
    var platform = "unknown"
    var framework = "unknown"

    // check platform
    if (compileTarget.contains("darwin")) {
        platform = "darwin"
    } else if (compileTarget.contains("ohos")) {
        platform = "ohos"
    } else if (compileTarget.contains("linux")) {
        platform = "linux"
    } else if (compileTarget.contains("windows") || compileTarget.contains("w64")) {
        platform = "windows"
    }

    // check framework
    if (compileTarget.contains("aarch64") || compileTarget.contains("arm64")) {
        framework = "aarch64"
    } else if (compileTarget.contains("x86")) {
        framework = "x86"
    }

    return (platform, framework)
}

func checkRuntimeLibDir(dirName: String, platform: String, framework: String): Bool {
    if (dirName.contains("ohos") && (platform == "linux")) {
        return false
    }
    return dirName.contains(platform) && dirName.contains(framework)
}

func topoSort(stdDeps: StdDeps): ArrayList<String> {
    let adjacencyMap = HashMap<String, ArrayList<String>>()
    let inDegreeMap = HashMap<String, Int>()
    let handled = HashSet<String>()
    for (depMap in stdDeps) {
        for ((currentNode, depNodes) in depMap where !handled.contains(currentNode)) {
            handled.add(currentNode)
            depNodes.iterator().forEach { depNode =>
                inDegreeMap.addIfAbsent(depNode, 0)
                adjacencyMap.addIfAbsent(depNode, ArrayList<String>())
                adjacencyMap[depNode].add(currentNode)
            }
            inDegreeMap.addIfAbsent(currentNode, 0)
            inDegreeMap[currentNode] += depNodes.size
        }
    }

    let queue = ArrayDeque<String>()
    for ((node, inDegree) in inDegreeMap where inDegree == 0) {
        queue.addLast(node)
    }

    let topoResult = ArrayList<String>()
    while (let Some(current) <- queue.removeFirst()) {
        topoResult.add(current)
        let successors = adjacencyMap.get(current) ?? ArrayList<String>()
        for (successor in successors) {
            inDegreeMap[successor] -= 1
            if (inDegreeMap[successor] == 0) {
                queue.addLast(successor)
            }
        }
    }

    if (topoResult.size != inDegreeMap.size) {
        eprintln(tr("Error: cyclic dependency detected when sorting standard libraries",
            "错误：对标准库排序时检测到循环依赖"))
    }
    topoResult.reverse()
    topoResult
}

@When[(os != "iOS") && (os != "macOS") && (env != "ohos") && (env != "android")]
func supportCompilePipelineParallel(target: String): Bool {
    !target.startsWith("wasm") && !target.contains("-ios") &&
        !target.contains("-darwin") && !target.contains("-macos") &&
        !target.contains("-ohos") && !target.contains("-android")
}

@When[(os == "iOS") || (os == "macOS") || (env == "ohos") || (env == "android")]
func supportCompilePipelineParallel(_: String): Bool { false }

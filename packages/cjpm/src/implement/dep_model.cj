// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.collection.concurrent.*
import std.sort.*
import std.sync.*
import std.fs.*
import stdx.encoding.json.*
import stdx.serialization.serialization.*
import cjpm.config.*
import cjpm.util.*

// left - whether the build check is successful
// right - whether mocks are used
type BuildCheckResult = (Bool, Bool)

let FAILED_BUILD_CHECK_RESULT = (false, false)

class DepModel {
    // Dep model config
    public var globalConfig: GlobalConfig = GlobalConfig()

    // Engine for dep-analysis
    public let depAnalysisEngine = DepAnalysisEngine()

    // All module dependency information for the current project.
    public let resolvedModuleMap: ResolveMap = ResolveMap()
    public let verifiedModuleMap: VerifiedMap = VerifiedMap()
    public let propagatedFeatures: HashMap<String, HashSet<Feature>> = HashMap<String, HashSet<Feature>>()
    // Replace map
    public var replaceMap: HashMap<String, DepInfo> = HashMap<String, DepInfo>()
    // Locked dep map
    public var lockedMap: HashMap<String, DepInfo> = HashMap<String, DepInfo>()
    // All package dependency information for the current project.
    public var packageDepMap: HashMap<String, ResolveItem> = HashMap<String, ResolveItem>()
    // All binary dependency information for the all module.
    public var binDepMap: HashMap<String, BinDeps> = HashMap<String, BinDeps>()
    public var binaryPkgList: HashMap<String, RequiresPackagesInfo> = HashMap<String, RequiresPackagesInfo>()
    // All binary dependency information for target platform of cross compile.
    public var crossBinDepMap: HashMap<String, BinDeps> = HashMap<String, BinDeps>()
    public var indegrees: HashMap<String, Int64> = HashMap<String, Int64>()
    public var outdegrees: HashMap<String, Int64> = HashMap<String, Int64>()
    public var edges: HashMap<String, ArrayList<String>> = HashMap<String, ArrayList<String>>()
    public var reverseEdges: HashMap<String, ArrayList<String>> = HashMap<String, ArrayList<String>>()
    public var visit: HashSet<String> = HashSet<String>()
    // Record package name for all modules
    public var sourceCodePkgList: ArrayList<String> = ArrayList<String>()
    // Record all module.json information.
    public var jsonMap: HashMap<String, ArrayList<String>> = HashMap<String, ArrayList<String>>()
    let packageMtx: Mutex = Mutex()
    let errPrintMtx: Mutex = Mutex()
    // Collect zero indegree packages
    var readyPkgs: ArrayList<String> = ArrayList<String>()
    public var targetMacroPkgs: HashSet<String> = HashSet<String>() // used by cross compile
    public var targetMacroMods: HashSet<String> = HashSet<String>() // used by cross compile

    // Super package record
    public var superPkgMap: HashMap<String, SuperPackageConfig> = HashMap<String, SuperPackageConfig>()
    public var isCrossBin = false
    // Sub package map to super package
    public var superPkgSubMap: HashMap<String, String> = HashMap<String, String>()

    // combined entry signal, populated during collection, consumed by applySuperPkgCombineState.
    // Non-workspace: whether the root module explicitly configured combined.
    // Workspace: canonical paths of currentMembers that explicitly configured combined.
    public var rootConfiguredCombined: Bool = false
    public let combinedConfiguredMembers: HashSet<String> = HashSet<String>()
    // Binary dependencies record
    public var binDepCacheMap: ConcurrentHashMap<String, RequiresPackages> =
        ConcurrentHashMap<String, RequiresPackages>()
    // Package dependencies record (pkg without test)
    public var pkgBuildDepCacheMap: ConcurrentHashMap<String, RequiresPackages> =
        ConcurrentHashMap<String, RequiresPackages>()
    // Package dependencies record (pkg with test)
    public var pkgTestDepCacheMap: ConcurrentHashMap<String, RequiresPackages> =
        ConcurrentHashMap<String, RequiresPackages>()

    public init(globalConfig: GlobalConfig) {
        this.globalConfig = globalConfig
    }

    public func getLen(): Int64 {
        return this.packageDepMap.size
    }

    public func forEach(fn: (String, HashMap<String, Int64>,
        HashMap<String, Int64>,HashMap<String, ArrayList<String>>) -> Unit): Unit {
        for ((name, _) in this.packageDepMap) {
            fn(name, this.indegrees, this.outdegrees, this.edges)
        }
        return
    }

    public func forEachDependency(name: String, fn: (String) -> Unit): Unit {
        if (this.packageDepMap.contains(name)) {
            this.packageDepMap[name].forEachDependency(fn)
        }
        return
    }

    public func resolve(path: String, locked: HashMap<String, DepInfo>, isScriptDep: Bool,
        rootTomlDocument!: ?ModuleTomlDocument = None): BuildCheckResult {
        // initialize dep-analysis engine
        this.depAnalysisEngine.isTest = this.globalConfig.isTest
        this.depAnalysisEngine.isDebug = this.globalConfig.isDebug
        this.depAnalysisEngine.rootModulePath = this.globalConfig.modulePath

        // move repo-deps from cjpm.lock into engine
        this.depAnalysisEngine.recordLock(locked)
        this.lockedMap = locked

        this.globalConfig.scriptList = ArrayList<ScriptConfig>()

        if (!COMMON_INFO.inWorkspace) {
            this.globalConfig.modulePath = this.globalConfig.rootPath
            if (this.depCheck(path, "", "", None, rootTomlDocument: rootTomlDocument) == FAILED_BUILD_CHECK_RESULT) {
                return FAILED_BUILD_CHECK_RESULT
            }
        } else {
            this.replaceMap = COMMON_INFO.replaceDeps
        }

        if (!COMMON_INFO.memberModule.isEmpty()) {
            COMMON_INFO.currentMembers = ArrayList<String>([COMMON_INFO.memberModule])
        } else if (this.globalConfig.resolveType == RESOLVE_TEST) {
            COMMON_INFO.currentMembers = COMMON_INFO.testMembers
        } else if (this.globalConfig.resolveType == RESOLVE_BUILD) {
            COMMON_INFO.currentMembers = COMMON_INFO.buildMembers
        } else {
            COMMON_INFO.currentMembers = COMMON_INFO.members
        }

        var mockUsed: Bool = false
        var checkFlag: Bool = true
        for (member in COMMON_INFO.currentMembers) {
            // repo-dep from script-dependencies
            if (isScriptDep && member.contains(SCRIPT_DEPENDENCIES_MARK)) {
                let repoDepArr = member.split(SCRIPT_DEPENDENCIES_MARK)
                let nameVersionArr = repoDepArr[1].split("-")
                let depInfo = DepInfo()
                depInfo.importedModuleName = BUILD_SCRIPT_NAME
                depInfo.importedPath = repoDepArr[0]
                depInfo.version = nameVersionArr[1]
                this.depAnalysisEngine.repoDepList.add((nameVersionArr[0], depInfo))
                continue
            }

            this.globalConfig.modulePath = member
            let (checkStatus, mockFlag) = this.depCheck(member, "", "", None)
            checkFlag = checkFlag && checkStatus
            mockUsed = mockUsed || mockFlag
        }
        if (!checkFlag) {
            return (checkFlag, mockUsed)
        }

        // get all dependencies from central repository
        this.depAnalysisEngine.replaceMap = this.replaceMap
        if (!this.depAnalysisEngine.analyseRepoDeps()) {
            return FAILED_BUILD_CHECK_RESULT
        }

        // deal with replaced module
        let replacedRequire = HashMap<String, DepInfo>()
        for (name in this.depAnalysisEngine.replacedModuleSet) {
            replacedRequire.add(name, this.replaceMap[name])
        }
        let (flag, _) = this.processDependencyModule(replacedRequire, this.globalConfig.rootPath, this.globalConfig.rootName, true)
        if (!flag) {
            return FAILED_BUILD_CHECK_RESULT
        }

        // deal with all dependencies from central repository
        for ((_, finalDep) in this.depAnalysisEngine.finalDepMap) {
            if (finalDep.sourceInfo.isCenterRepoDep() && !this.repoDepCheck(finalDep)) {
                return FAILED_BUILD_CHECK_RESULT
            }
        }

        this.globalConfig.verifiedEnabledFeatures = verifyCliEnabledFeatures(this.globalConfig.enabledFeatures, this.resolvedModuleMap)
            .inspectErr { errs => for (err in errs) { eprintln(tr("Error: ${err}", "错误：${err}")) } }
            .ok ?? return FAILED_BUILD_CHECK_RESULT

        loadDepIncrementalCache()

        for (name in this.depAnalysisEngine.finalDepMap.keys()) {
            verifyMultiplatformPost(this.depAnalysisEngine.finalDepMap[name].sourcePath, name, resolvedModuleMap)
                .inspect { v => verifiedModuleMap[name] = v }
                .inspectErr { errs =>
                    for (err in errs) { eprintln(err) }
                }.ok ?? return FAILED_BUILD_CHECK_RESULT
        }

        propagateFeatures()

        for (name in this.depAnalysisEngine.finalDepMap.keys()) {
            this.globalConfig.modulePath = this.depAnalysisEngine.finalDepMap[name].rootModulePath
            let (checkStatus, mockFlag) = this.moduleCheck(
                this.depAnalysisEngine.finalDepMap[name].sourcePath,
                this.depAnalysisEngine.finalDepMap[name].tomlInfo
            )
            checkFlag = checkFlag && checkStatus
            mockUsed = mockUsed || mockFlag
            if (!checkFlag) {
                return (checkFlag, mockUsed)
            }
        }

        if (COMMON_INFO.inWorkspace) {
            this.globalConfig.overrideCompileOption = COMMON_INFO.overrideCompileOption
            this.globalConfig.nativeOverrideOption = COMMON_INFO.nativeOverrideCompileOption
            this.globalConfig.rootName = WORKSPACE_NAME
        } else {
            this.globalConfig.overrideCompileOption =
                this.depAnalysisEngine.finalDepMap[this.globalConfig.rootName].tomlInfo.pkg.overrideCompileOption
        }

        // check env vars in override compile option
        let overrideEnvFlag = checkEnvVars(this.globalConfig.overrideCompileOption, this.globalConfig.rootPath) &&
            checkEnvVars(this.globalConfig.nativeOverrideOption, this.globalConfig.rootPath)
        if (overrideEnvFlag) {
            this.globalConfig.overrideCompileOption = replaceEnvVars(this.globalConfig.overrideCompileOption)
            this.globalConfig.nativeOverrideOption = replaceEnvVars(this.globalConfig.nativeOverrideOption)
        } else {
            return (overrideEnvFlag, mockUsed)
        }

        if (this.globalConfig.resolveType == RESOLVE_BUILD) {
            updateDepIncrementalCache()
        }

        return (this.replaceRealPkg(), mockUsed)
    }

    func verifyToml(tomlInfo: TomlInfo, path: String, curModulePath: String): Bool {
        tomlInfo.collectTargetOptions(this.globalConfig.isDebug)
        var targetName: String = targetConfigName
        if (!crossCompileTarget.isEmpty()) {
            targetName = crossCompileTarget
            let nativeOverrideOption = tomlInfo.replaceNativeConfig(targetConfigName, this.globalConfig.isDebug)
            if (this.globalConfig.rootName == tomlInfo.pkg.name) {
                this.globalConfig.nativeOverrideOption = nativeOverrideOption
            }
        } else if (tomlInfo.pkg.outputType == CompilerPlugin) {
            let effPluginTarget = this.globalConfig.pluginTarget ?? tomlInfo.pkg.pluginTarget
            if (effPluginTarget == "wasm") {
                let _ = tomlInfo.replaceNativeConfig(targetConfigName, this.globalConfig.isDebug)
                targetName = if (tomlInfo.targetConfigMap.contains(WASM_WASIP2_TARGET)) {
                    WASM_WASIP2_TARGET
                } else { WASM_WASI_TARGET }
            }
        }
        if (!tomlInfo.replaceTargetConfig(curModulePath, targetName, this.globalConfig.isDebug, this.globalConfig.isTest)) {
            return false
        }
        if (COMMON_INFO.inWorkspace && COMMON_INFO.currentMembers.contains(getCanonicalPath(path)) &&
            !tomlInfo.replaceCommonInfo(this.globalConfig.rootPath, targetName)) {
            return false
        }

        if (this.globalConfig.isTest && !combineDevDependencies(tomlInfo)) {
            return false
        }

        if (!verifyModuleConfigPre(tomlInfo, curModulePath, this.globalConfig.rootPath, this.globalConfig.isPureBuild,
            isTest: this.globalConfig.isTest, resolveMap: resolvedModuleMap)) {
            return false
        }

        return true
    }

    func depCheck(path: String, preName: String, prePath: String, requires: ?DepInfo,
        rootTomlDocument!: ?ModuleTomlDocument = None): BuildCheckResult {
        // Check the path exists.
        if (!directoryExists(path)) {
            eprintln(tr("Error: the path '${path}' does not exist", "错误：路径 '${path}' 不存在"))
            return FAILED_BUILD_CHECK_RESULT
        }

        let (tomlInfo, curModulePath) = this.getTomlAndPath(path, preName, requires,
            rootTomlDocument: rootTomlDocument) ??
            return FAILED_BUILD_CHECK_RESULT
        let organizationPrefix = tomlInfo.pkg.organization + "::"
        if (!tomlInfo.pkg.organization.isEmpty() && !tomlInfo.pkg.name.startsWith(organizationPrefix)) {
            tomlInfo.pkg.name = organizationPrefix + tomlInfo.pkg.name
        }
        if (!this.verifyToml(tomlInfo, path, curModulePath)) {
            return FAILED_BUILD_CHECK_RESULT
        }
        if (!COMMON_INFO.inWorkspace && (this.globalConfig.rootName == tomlInfo.pkg.name)) {
            this.replaceMap = tomlInfo.replaceDeps

            // check central-repository replacement
            for ((name, replaceModule) in this.replaceMap) {
                if (let Some(version) <- replaceModule.version) {
                    let versionReq = RequireVersion(name, version)
                    if (!versionReq.isSingleVersion()) {
                        eprintln(tr("Error: dependencies in 'replace' from central repository should be a single version, not a version range",
                            "错误：'replace' 中的中心仓依赖应为单个版本，不能是版本范围"))
                        return FAILED_BUILD_CHECK_RESULT
                    }
                }
            }

            if (!checkProjectCombineAtDepResolve(this.globalConfig, tomlInfo)) {
                return FAILED_BUILD_CHECK_RESULT
            }
        }

        if (!tomlInfo.profile.build.combined.isEmpty() && !this.globalConfig.isProjectCombine) {
            if (this.globalConfig.isForScript) {
                println(tr("Warning: module '${tomlInfo.pkg.name}' will not be compiled as " +
                    "combined module when depended by build.cj",
                    "警告：模块 '${tomlInfo.pkg.name}' 被 build.cj 依赖时不会编译为合并模块"))
            } else if (!COMMON_INFO.inWorkspace && (this.globalConfig.rootName == tomlInfo.pkg.name)) {
                this.rootConfiguredCombined = true
            } else if (COMMON_INFO.inWorkspace &&
                COMMON_INFO.currentMembers.contains(getCanonicalPath(tomlInfo.pkg.path))) {
                this.combinedConfiguredMembers.add(getCanonicalPath(tomlInfo.pkg.path))
            }
        }

        if (let Some(depInfo) <- requires) {
            if (let Some(outputType) <- depInfo.outputType) {
                tomlInfo.pkg.outputType = outputType
            }
            if (let Exe <- tomlInfo.pkg.outputType) {
                tomlInfo.pkg.outputType = Static
            }
            // verify that `requires` block that added this module is compatible with its medatada
            if (preName != tomlInfo.pkg.name) {
                eprintln(tr("Error: the require name '${preName}' is different to name '${tomlInfo.pkg.name}'",
                    "错误：依赖名 '${preName}' 与模块名 '${tomlInfo.pkg.name}' 不一致"))
                eprintln("  - ${Path(getCanonicalPath(prePath)).join(CONFIG_FILE_NAME).toString()}")
                eprintln("  - ${Path(curModulePath).join(CONFIG_FILE_NAME).toString()}")
                return FAILED_BUILD_CHECK_RESULT
            }
        } else {
            let curDepInfo = DepInfo(getCanonicalPath(curModulePath))
            curDepInfo.outputType = tomlInfo.pkg.outputType
            if (this.depAnalysisEngine.finalDepMap.contains(tomlInfo.pkg.name)) {
                let (isAlternative, errInfo) = this.depAnalysisEngine.finalDepMap[tomlInfo.pkg.name].sourceInfo.isAlternative(curDepInfo)
                if (!errInfo.isEmpty()) {
                    eprintln(tr("Error: modules with name '${tomlInfo.pkg.name}' in dependency tree are conflicted. " +
                        "If existing dependency was updated in cjpm.toml then do `cjpm update`",
                        "错误：依赖树中名为 '${tomlInfo.pkg.name}' 的模块存在冲突。如果在 cjpm.toml 中更新过已有依赖，请执行 `cjpm update`"))
                    eprintln(errInfo)
                    return FAILED_BUILD_CHECK_RESULT
                }
                if (!isAlternative) {
                    return (true, false)
                }
            }
            this.depAnalysisEngine.addDepInfo(tomlInfo.pkg.name, curDepInfo)
        }
        this.depAnalysisEngine.addDepPath(tomlInfo.pkg.name, curModulePath)
        this.depAnalysisEngine.addDepToml(tomlInfo.pkg.name, tomlInfo)
        this.depAnalysisEngine.addDepRoot(tomlInfo.pkg.name, this.globalConfig.modulePath)

        return this.processDependencyModule(tomlInfo.dependencies, curModulePath, tomlInfo.pkg.name, false)
    }

    // verify dependencies from central repository
    func repoDepCheck(finalDep: FinalDepModule): Bool {
        let finalVersion = finalDep.sourceInfo.version ?? return false
        if (let Some(locked) <- this.depAnalysisEngine.lockRepoDepMap.get(finalDep.name) &&
            locked.source.isNone() && locked.version != Some(finalVersion)) {
            eprintln(tr("Warning: locked version '${locked.version.getOrThrow()}' of module '${finalDep.name}' " +
                "caused conflictions during dependency-analysis, use version '${finalVersion}' instead",
                "警告：模块 '${finalDep.name}' 的锁定版本 '${locked.version.getOrThrow()}' 在依赖分析时产生冲突，改用版本 '${finalVersion}'"))
        }
        let tomlInfo = loadModuleFile(finalDep.sourcePath) ?? return false
        if (tomlInfo.isWorkSpaceConfig) { // always not
            eprintln(tr("Error: dependency '${finalDep.name}' from central repository cannot be a workspace",
                "错误：中心仓依赖 '${finalDep.name}' 不能是工作空间"))
            return false
        }
        if (!tomlInfo.pkg.organization.isEmpty()) {
            tomlInfo.pkg.name = tomlInfo.pkg.organization + "::" + tomlInfo.pkg.name
        }

        if ((let Some(outputType) <- finalDep.sourceInfo.outputType) && outputType.isValid) {
            tomlInfo.pkg.outputType = outputType
        }

        // verify tomlInfo
        if (!this.verifyToml(tomlInfo, finalDep.sourcePath, finalDep.sourcePath)) {
            return false
        }

        // repo deps are never entry modules; their combined configs are ignored.
        // only script-deps get a warning to match depCheck behavior.
        if (this.globalConfig.isForScript && !tomlInfo.profile.build.combined.isEmpty() &&
            !this.globalConfig.isProjectCombine) {
            println(tr("Warning: module '${tomlInfo.pkg.name}' will not be compiled as " +
                "combined module when depended by build.cj",
                "警告：模块 '${tomlInfo.pkg.name}' 被 build.cj 依赖时不会编译为合并模块"))
        }

        finalDep.tomlInfo = tomlInfo
        return true
    }

    func getTomlAndPath(path: String, preName: String, requires: ?DepInfo,
        rootTomlDocument!: ?ModuleTomlDocument = None): Option<(TomlInfo, String)> {
        var tomlInfo: TomlInfo
        match (rootTomlDocument) {
            case Some(document) =>
                // Create an independent mutable root config only when dependency resolution reaches the root module.
                if (requires.isNone() && getCanonicalPath(path) == document.canonicalModulePath) {
                    tomlInfo = document.toTomlInfo() ?? return Option.None
                } else {
                    tomlInfo = loadModuleFile(path) ?? return Option.None
                }
            case None => tomlInfo = loadModuleFile(path) ?? return Option.None
        }
        var curModulePath: String = path

        if (let Some(depInfo) <- requires) {
            if (tomlInfo.isWorkSpaceConfig) {
                let memPath = searchModuleFromWorkspace(tomlInfo, preName, curModulePath)
                if (memPath.isEmpty()) {
                    eprintln(tr("Error: the member module '${preName}' does not exist in the workspace of '${path}'",
                        "错误：'${path}' 工作空间中不存在成员模块 '${preName}'"))
                    return Option.None
                }
                tomlInfo = loadModuleFile(memPath) ?? return Option.None
                depInfo.pathInWorkspace = memPath
                curModulePath = memPath
            }
        } else {
            if (this.globalConfig.isInstall && tomlInfo.isPkgConfig && tomlInfo.pkg.outputType != Exe) {
                eprintln(tr("Error: output-type in ${Path(path).join(CONFIG_FILE_NAME).toString()} " +
                    "must be '${Exe}' for cjpm install",
                    "错误：执行 cjpm install 时，${Path(path).join(CONFIG_FILE_NAME).toString()} 中的 output-type 必须为 '${Exe}'"))
                return Option.None
            }
            if (tomlInfo.pkg.organization.isEmpty()) {
                this.globalConfig.rootName = tomlInfo.pkg.name
            } else {
                this.globalConfig.rootName = tomlInfo.pkg.organization + "::" + tomlInfo.pkg.name
            }
            COMMON_INFO.moduleVersionMap.add(this.globalConfig.rootName, tomlInfo.pkg.version)
        }
        return (tomlInfo, curModulePath)
    }

    // requires - DepInfo that added current module as a dependency
    func moduleCheck(path: String, tomlInfo: TomlInfo): BuildCheckResult {
        if (!this.globalConfig.isSkipScript && (path != this.globalConfig.modulePath) &&
            (this.globalConfig.resolveType != RESOLVE_CHECK)) {
            if (fileExists(Path(path).join(BUILD_SCRIPT_NAME)) && !directoryExists(this.globalConfig.scriptDir)){
                if (!createDirectory(this.globalConfig.scriptDir)) {
                    return FAILED_BUILD_CHECK_RESULT
                }
            }
            let scriptConfig: ScriptConfig = makeScriptConfigByToml(this.globalConfig.scriptDir, path, tomlInfo,
                this.globalConfig.isDebug, this.globalConfig.isVerbose, this.globalConfig.isCross) ?? return FAILED_BUILD_CHECK_RESULT
            if (!runScript(scriptConfig, Pre, this.globalConfig.resolveType)) {
                return FAILED_BUILD_CHECK_RESULT
            }
            this.globalConfig.scriptList.add(scriptConfig)
        } else if (COMMON_INFO.inWorkspace && !this.globalConfig.isSkipScript && (this.globalConfig.resolveType != RESOLVE_CHECK)) {
            if (fileExists(Path(path).join(BUILD_SCRIPT_NAME)) && !directoryExists(this.globalConfig.scriptDir)){
                if (!createDirectory(this.globalConfig.scriptDir)) {
                    return FAILED_BUILD_CHECK_RESULT
                }
            }
            let scriptConfig: ScriptConfig = makeScriptConfigByToml(this.globalConfig.scriptDir, path, tomlInfo,
                this.globalConfig.isDebug, this.globalConfig.isVerbose, this.globalConfig.isCross) ?? return FAILED_BUILD_CHECK_RESULT
            if (!runScript(scriptConfig, Pre, this.globalConfig.resolveType)) {
                return FAILED_BUILD_CHECK_RESULT
            }
            this.globalConfig.scriptList.add(scriptConfig)
        }

        if (!verifyModuleConfigPost(tomlInfo, path, isTest: this.globalConfig.isTest)) {
            return FAILED_BUILD_CHECK_RESULT
        }

        if (!this.buildCheckTargetBinDep(tomlInfo)) {
            return FAILED_BUILD_CHECK_RESULT
        }

        this.isCrossBin = true
        if (!crossCompileTarget.isEmpty() && !this.buildCheckCrossBinDep(tomlInfo)) {
            return FAILED_BUILD_CHECK_RESULT
        }
        this.isCrossBin = false

        if (!this.buildCheckTargetFfi(tomlInfo)) {
            return FAILED_BUILD_CHECK_RESULT
        }
        if (!crossCompileTarget.isEmpty() && !this.buildCheckCrossFFi(tomlInfo)) {
            return FAILED_BUILD_CHECK_RESULT
        }

        let cjmpModuleInfo = verifiedModuleMap[tomlInfo.pkg.name]
        var deducer = FeatureDeducer(enabled: !this.globalConfig.noFeatureDeduce)
        deducer = deducer
            .addFeature(cjmpModuleInfo.alwaysEnabledFeatures)
            .setFeatureMapping(cjmpModuleInfo.mapping)

        let (actualSource, features) = constructSource(path, tomlInfo.pkg.srcDir.value, cjmpModuleInfo.sourceSets, deducer, this.globalConfig.verifiedEnabledFeatures, this.propagatedFeatures[tomlInfo.pkg.name])
            .inspectErr { err => eprintln(tr("Error: ${err}", "错误：${err}")) }
            .ok ?? return FAILED_BUILD_CHECK_RESULT

        tomlInfo.pkg.actualSources = actualSource
        tomlInfo.pkg.validPkgMap = getAllPkgs(actualSource, tomlInfo.pkg.name)

        let (processSuccess, mockUsedInDependentPackages) = this.processAllPkgs(tomlInfo, features, deducer)
        if (!processSuccess) {
            return (false, mockUsedInDependentPackages)
        }

        if (!this.processPackageConfiguration(tomlInfo.pkg)) {
            return (false, mockUsedInDependentPackages)
        }

        if (!this.checkTargetMacros(tomlInfo.targetConfigMap, tomlInfo.pkg)) {
            return (false, mockUsedInDependentPackages)
        }

        jsonMap[tomlInfo.pkg.name] = this.collectJsonInformation(tomlInfo)
        return (true, mockUsedInDependentPackages)
    }

    func buildCheckTargetBinDep(tomlInfo: TomlInfo): Bool {
        return buildCheckBinDependencies(tomlInfo, targetConfigName, this.binDepMap)
    }

    func buildCheckCrossBinDep(tomlInfo: TomlInfo): Bool {
        return buildCheckBinDependencies(tomlInfo, crossCompileTarget, this.crossBinDepMap)
    }
    func buildCheckTargetFfi(tomlInfo: TomlInfo): Bool {
        return buildCheckFfi(tomlInfo, targetConfigName, tomlInfo.ffi.cLibs, this.globalConfig.isDebug)
    }
    func buildCheckCrossFFi(tomlInfo: TomlInfo): Bool {
        return buildCheckFfi(tomlInfo, crossCompileTarget, tomlInfo.crossFfi.cLibs, this.globalConfig.isDebug)
    }

    func buildCheckBinDependencies(tomlInfo: TomlInfo, targetName: String, deps: HashMap<String, BinDeps>): Bool {
        let pkgMap = HashMap<String, RequiresPackagesInfo>() // Record all information in packageMap.
        let defaultSize = 16 // default parallel value
        let actualSize = min(defaultSize, maxParallelSize)

        if (tomlInfo.targetConfigMap.contains(targetName)) {
            let tomlPath: String = Path(tomlInfo.pkg.path).join(CONFIG_FILE_NAME).toString()
            var targetConfig = tomlInfo.targetConfigMap[targetName]
            if (!processCurModuleBinDep(pkgMap, targetConfig, tomlPath, actualSize)) {
                return false
            }
        }

        if (COMMON_INFO.inWorkspace && COMMON_INFO.currentMembers.contains(getCanonicalPath(tomlInfo.pkg.path)) &&
            COMMON_INFO.targetConfigMap.contains(targetName) && !COMMON_INFO.collectCjoPlatName.contains(targetName)) {
            let tomlPath: String = Path(this.globalConfig.rootPath).join(CONFIG_FILE_NAME).toString()
            var targetConfig = COMMON_INFO.targetConfigMap[targetName]
            if (targetName == crossCompileTarget) {
                if (!processCurModuleBinDep(COMMON_INFO.crossPkgMap, targetConfig, tomlPath, actualSize)) {
                    return false
                }
            } else {
                if (!processCurModuleBinDep(COMMON_INFO.localPkgMap, targetConfig, tomlPath, actualSize)) {
                    return false
                }
            }
            COMMON_INFO.collectCjoPlatName.add(targetName)
        }

        if (COMMON_INFO.inWorkspace && COMMON_INFO.currentMembers.contains(getCanonicalPath(tomlInfo.pkg.path)) &&
            COMMON_INFO.targetConfigMap.contains(targetName)) {
            var commonMap: HashMap<String, RequiresPackagesInfo>
            if (targetName == crossCompileTarget) {
                commonMap = COMMON_INFO.crossPkgMap
            } else {
                commonMap = COMMON_INFO.localPkgMap
            }
            for ((fullName, v) in commonMap) {
                if (pkgMap.contains(fullName)) {
                    eprintln(tr("Warning: the package '${fullName}' is imported multiple times, " +
                        "the path '${pkgMap[fullName].libPath}' is chosen",
                        "警告：包 '${fullName}' 被多次导入，已选择路径 '${pkgMap[fullName].libPath}'"))
                } else {
                    pkgMap[fullName] = v
                }
            }
        }

        let binDeps = packageReruiresSort(pkgMap)
        if (binDeps.packageRequiresSort.size != pkgMap.size) {
            printBinaryCyclicDependency(pkgMap, binDeps.packageRequiresSort)
            return false
        }

        this.binaryPkgList.add(all: pkgMap)

        if (!binDeps.isEmpty()) {
            deps[tomlInfo.pkg.name] = binDeps
        }

        return true
    }

    func processCurModuleBinDep(pkgMap: HashMap<String, RequiresPackagesInfo>, targetConfig: TargetConfig,
        tomlPath: String, actualSize: Int64): Bool {
        // check debug/release target config
        if (this.globalConfig.isDebug) {
            if (!this.processPkgOption(pkgMap, targetConfig.debugTargetInfo.binDependencies.packageOption,
                actualSize, tomlPath)) {
                return false
            }
            if (!this.processPathOption(pkgMap, targetConfig.debugTargetInfo.binDependencies.pathOption,
                actualSize)) {
                return false
            }
        } else {
            if (!this.processPkgOption(pkgMap, targetConfig.releaseTargetInfo.binDependencies.packageOption,
                actualSize, tomlPath)) {
                return false
            }
            if (!this.processPathOption(pkgMap, targetConfig.releaseTargetInfo.binDependencies.pathOption,
                actualSize)) {
                return false
            }
        }
        // check common target config
        if (!this.processPkgOption(pkgMap, targetConfig.commonTargetInfo.binDependencies.packageOption,
            actualSize, tomlPath)) {
            return false
        }
        if (!this.processPathOption(pkgMap, targetConfig.commonTargetInfo.binDependencies.pathOption,
            actualSize)) {
            return false
        }
        return true
    }

    // process 'bin-dependencies.package-option' field in cjpm.toml.
    func processPkgOption(pkgMap: HashMap<String, RequiresPackagesInfo>, pkgOption: HashMap<String, String>,
        size: Int64, tomlPath: String): Bool {
        if (pkgOption.isEmpty()) {
            return true
        }

        let packageTasks = ArrayList<Future<?(String, RequiresPackagesInfo, ?(String, String))>>()
        let scanDepSem = Semaphore(size)
        let libNames = ArrayList<String>(pkgOption.keys())
        sort(libNames, by: cmpStr, stable: true)

        for (libName in libNames) {
            let cjoPath = pkgOption[libName]
            scanDepSem.acquire()
            try {
                packageTasks.add(
                    spawn {
                        =>
                        try {
                            return this.collectCjoInfo(cjoPath, false, libName, tomlPath)
                        } finally {
                            scanDepSem.release()
                        }
                    })
            } catch (e: Exception) {
                scanDepSem.release()
                let _ = mergeCjoScanTasks(packageTasks, pkgMap)
                throw e
            }
        }

        return mergeCjoScanTasks(packageTasks, pkgMap)
    }

    // process 'bin-dependencies.path-option' field in cjpm.toml.
    func processPathOption(pkgMap: HashMap<String, RequiresPackagesInfo>, pathOption: ArrayList<String>,
        size: Int64): Bool {
        if (pathOption.isEmpty()) {
            return true
        }

        let packageTasks = ArrayList<Future<?(String, RequiresPackagesInfo, ?(String, String))>>()
        let scanDepSem = Semaphore(size)

        let cjoPathSet = ArrayList<String>() // Get the path of all '.cjo' files in declared path order.
        for (path in pathOption) {
            let dirCjos = ArrayList<String>()
            for (fileInfo in getFileList(path)) {
                let absPath: String = fileInfo.path.toString()
                if (absPath.endsWith(".cjo") && !absPath.endsWith("_chir.cjo")) {
                    dirCjos.add(absPath)
                }
            }
            sort(dirCjos, by: cmpStr, stable: true)
            cjoPathSet.add(all: dirCjos)
        }

        for (cjoPath in cjoPathSet) {
            scanDepSem.acquire()
            try {
                packageTasks.add(
                    spawn {
                        =>
                        try {
                            return this.collectCjoInfo(cjoPath, true, "", "")
                        } finally {
                            scanDepSem.release()
                        }
                    })
            } catch (e: Exception) {
                scanDepSem.release()
                let _ = mergeCjoScanTasks(packageTasks, pkgMap)
                throw e
            }
        }

        return mergeCjoScanTasks(packageTasks, pkgMap)
    }

    func mergeCjoScanTasks(
        packageTasks: ArrayList<Future<?(String, RequiresPackagesInfo, ?(String, String))>>,
        pkgMap: HashMap<String, RequiresPackagesInfo>
    ): Bool {
        var taskFlag: Bool = true
        for (task in packageTasks) {
            let scanned = try {
                task.get()
            } catch (e: Exception) {
                eprintln(tr("Error: ${e.message}", "错误：${e.message}"))
                taskFlag = false
                continue
            } catch (e: Error) {
                eprintln(tr("Error: ${e.message}", "错误：${e.message}"))
                taskFlag = false
                continue
            }
            match (scanned) {
                case Some((packageName, pkgInfo, superSub)) =>
                    if (pkgMap.contains(packageName)) {
                        eprintln(tr("Warning: the package '${packageName}' is imported multiple times, " +
                            "the path '${pkgMap[packageName].libPath}' is chosen",
                            "警告：包 '${packageName}' 被多次导入，已选择路径 '${pkgMap[packageName].libPath}'"))
                    } else {
                        pkgMap[packageName] = pkgInfo
                        if (let Some((subPkg, superPkg)) <- superSub) {
                            this.superPkgSubMap.add(subPkg, superPkg)
                        }
                    }
                case None =>
                    taskFlag = false
            }
        }
        return taskFlag
    }

    func collectCjoInfo(cjoPath: String, isPathOption: Bool, libName: String,
        tomlPath: String): ?(String, RequiresPackagesInfo, ?(String, String)) {

        let cjoInfo = match (scanCjoInfo(cjoPath, this.globalConfig.isTest)) {
            case Some(data) => data
            case _ => return None
        }

        let (cangjiePath, libPath) = makePackagePath(cjoPath)
        let pkgInfo = RequiresPackagesInfo(cjoInfo.isMacroPackage, cangjiePath, libPath)
        var superSub: ?(String, String) = None
        if (isPathOption) {
            if (cjoInfo.isMacroPackage) {
                pkgInfo.libName = "-macro_${cjoInfo.packageName}"
            } else {
                pkgInfo.libName = cjoInfo.packageName
            }
            if (!isPackageExist(pkgInfo.libName, pkgInfo.libPath, false, "", pkgInfo.isMacroPackage) &&
                isSuperPackageExist(pkgInfo.libName, pkgInfo.libPath, this.isCrossBin)) {
                superSub = Some((pkgInfo.libName, pkgInfo.libName.split(".")[0]))
            }
            pkgInfo.isDyLib = isDyLibExist(pkgInfo.libName, pkgInfo.libPath, this.isCrossBin)
        } else {
            pkgInfo.libName = libName
            if (!isPackageExist(pkgInfo.libName, libPath, true, "'bin-dependencies' field at ${tomlPath}",
                pkgInfo.isMacroPackage)) {
                return None
            }
            pkgInfo.isDyLib = isDyLibExist(pkgInfo.libName, libPath, this.isCrossBin)
        }
        for (k in cjoInfo.dependencies where !k.isStdlibPackage) {
            pkgInfo.requires.add(k.packageName)
        }
        pkgInfo.stdRequires = cjoInfo.stdDependencies
        return Some((cjoInfo.packageName, pkgInfo, superSub))
    }

    // Get package information by the '.cjo' file.
    func scanCjoInfo(cjoPath: String, isTest: Bool): ?RequiresPackages {
        let fileInfo = try {
            FileInfo(cjoPath)
        } catch (e: Exception) {
            eprintln(tr("Error: failed to obtain package import information of '${cjoPath}': ${e.message}",
                "错误：获取 '${cjoPath}' 的包导入信息失败：${e.message}"))
            return None
        }
        let timeStamp = fileInfo.lastModificationTime.toUnixTimeStamp().toSeconds()
        let contentHash = match (hashArtifactFile(Path(cjoPath))) {
            case Some(h) => h
            case None =>
                eprintln(tr("Error: failed to obtain package import information of '${cjoPath}'",
                    "错误：获取 '${cjoPath}' 的包导入信息失败"))
                return None
        }
        let arguments = ArrayList<String>(["--scan-dependency", cjoPath])

        if (isTest) {
            arguments.add("--test")
        }

        let options = arguments.iterator()
            .map { it => "${it.size}:${it}" } |> collectString(delimiter: "")
        let fingerprint = "${fileInfo.size}:${contentHash}:${options}"
        if (let Some(cached) <- this.binDepCacheMap.get(cjoPath)) {
            if (!cached.sourceFingerprint.isEmpty() && fingerprint == cached.sourceFingerprint) {
                return cached
            }
        }

        var (scanFlag, outInfo, errInfo) = execWithOutput(COMPILE_TOOL, arguments)
        if (!scanFlag) {
            eprintln(errInfo)
            eprintln(tr("Error: failed to obtain package import information of '${cjoPath}'",
                "错误：获取 '${cjoPath}' 的包导入信息失败"))
            return None
        }

        var p = try {
            RequiresPackages.deserialize(DataModel.fromJson(JsonValue.fromStr(outInfo)))
        } catch (e: Exception) {
            eprintln(e.toString())
            eprintln(tr("Error: failed to parse package import information of '${cjoPath}'",
                "错误：解析 '${cjoPath}' 的包导入信息失败"))
            println(outInfo)
            return None
        }

        // CANGJIE_PATH check.
        let rootPkgName: String = swapOrgName(getRootPkgName(p.packageName))
        let (_, rootPath) = makePackagePath(cjoPath)
        if (!Path(rootPath).normalize().toString().endsWith(Path(rootPkgName).normalize().toString())) {
            eprintln(tr("Error: the file '${cjoPath}' must be placed in the '${rootPkgName}' folder",
                "错误：文件 '${cjoPath}' 必须放在 '${rootPkgName}' 目录中"))
            return None
        }

        p.timeStamp = timeStamp
        p.sourceFingerprint = fingerprint

        this.binDepCacheMap.add(cjoPath, p)

        return p
    }

    func scanPkgInfo(pkgSource: CJMPSource, timeStamp: Int64, isTest!: Bool = false, compileOptions!: String = ""): Result<RequiresPackages, Array<ScanDependencyError>> {
        if (pkgSource.allPaths.size > 1) {
            let paths = pkgSource.allPaths
            return paths.iterator().allResult { it =>
                scanDependency(it, isTest: isTest, compileOptions: compileOptions).mapErr { e => [ e ] }
            }.flatMap { scans: Array<RequiresPackages> =>
                let name = scans[0].packageName
                let isMacro = scans[0].isMacroPackage
                let errors = ArrayList<String>()
                let anyDifferent = scans |> any { it => it.packageName != name || it.isMacroPackage != isMacro  }
                if (anyDifferent) {
                    errors.add(tr("Multiplatform package contains different package headers.",
                        "多平台包包含不同的包头。"))
                    for ((i, scan) in scans.iterator().enumerate()) {
                        errors.add("  `${scan.packageName}` at `${paths[i]}`")
                    }
                }

                for ((i, source) in pkgSource._sources.iterator().enumerate()) {
                    let expectedFeatures = source.features
                    let expectedProduct = source.configuredProduct
                    let specifiedProduct = scans[i].product
                    let specifiedFeatures = scans[i].features
                    if (!(specifiedFeatures.contains(all: expectedFeatures)) ||
                        !(expectedFeatures.contains(all: specifiedFeatures))) {
                            let stringify = { it: Iterable<Feature> =>
                                if (let str <- (it |> collectString(delimiter: ", ")) && !str.isEmpty()) {
                                    str
                                } else { "<none>" }
                            }
                            errors.add(
                                "Feature header `${stringify(specifiedFeatures)}` of package `${name}` is different from expected `${stringify(expectedFeatures)}`"
                            )
                    }
                    if (expectedProduct != specifiedProduct) {
                        let errormesg = if (!expectedProduct) {
                            "Feature header of package `${name}` is missing `@NonProduct` annotation"
                        } else {
                            "Package `${name}` should be compiled as product, but feature header annotation `@NonProduct` is present in source code"
                        }
                        errors.add(errormesg)
                    }
                }

                if (errors.size != 0) {
                    return Err<RequiresPackages, Array<ScanDependencyError>>([MultiplatformMergeError(errors |> collectString(delimiter: '\n'))])
                } else {
                    let result = RequiresPackages()
                    result.packageName = name
                    result.accessLevel = scans[0].accessLevel
                    result.isMacroPackage = isMacro
                    result.mockUsed = scans |> any { it => it.mockUsed }
                    result.testUsed = scans |> any { it => it.testUsed }
                    result.dependencies = scans.iterator().flatMap { it => it.dependencies.iterator() }  |> collectArrayList
                    result.stdDependencies = scans.iterator().flatMap { it => it.stdDependencies.iterator() } |> collectArrayList
                    result.features = HashSet() // Isn't necessary further
                    result.timeStamp = (scans.map { it => it.timeStamp } |> max) ?? 0
                    return Ok<RequiresPackages, Array<ScanDependencyError>>(result)
                }
            }
        }
        let pkgPath = pkgSource.allPaths[0]
        let pkgPathString = pkgPath.toString()
        // Dependency edges and production test markers consume source contents,
        // not just the latest modification second in the package.
        let sourceHash = pkgSource.files()
            .filter { it => it.path.extensionName == "cj" && (isTest || !it.name.endsWith("_test.cj")) }
            .map { it =>
                let path = it.path.toString()
                let source = String.fromUtf8(File.readFrom(it.path))
                "${path.size}:${path}${source.size}:${source}"
            } |> unorderedHash
        let options = scanDependencyArguments(pkgPath, isTest, compileOptions).iterator()
            .map { it => "${it.size}:${it}" } |> collectString(delimiter: "")
        let fingerprint = "${sourceHash}:${options}"
        if (let Some(cached) <- if (isTest) {
            this.pkgTestDepCacheMap.get(pkgPathString)
        } else {
            this.pkgBuildDepCacheMap.get(pkgPathString)
        }) {
            if (fingerprint == cached.sourceFingerprint) {
                return Ok(cached)
            }
        }
        // update pkgDepCacheMap
        scanDependency(pkgPath, isTest: isTest, compileOptions: compileOptions).inspect { depRes =>
            var dep = depRes
            dep.timeStamp = timeStamp
            dep.sourceFingerprint = fingerprint
            if (isTest) {
                this.pkgTestDepCacheMap.add(pkgPathString, dep)
            } else {
                this.pkgBuildDepCacheMap.add(pkgPathString, dep)
            }
        }.mapErr { e => [ e ] }
    }

    private func propagateFeatures(): Unit {
        for (name in this.depAnalysisEngine.finalDepMap.keys()) {
            propagatedFeatures[name] = HashSet()
        }

        let target = getCompileTarget()
        let triple = Triple.fromString(target).getOrThrow { err =>
            CliFailError(tr("Error: invalid target '${target}': ${err}", "错误：无效的目标平台 '${target}'：${err}"))
        }
        var changed = true
        while (changed) {
            changed = false
            for (name in this.depAnalysisEngine.finalDepMap.keys()) {
                let alwaysEnabledFeatures = verifiedModuleMap[name].alwaysEnabledFeatures
                let mapping = verifiedModuleMap[name].mapping
                let features = FeatureDeducer(enabled: !this.globalConfig.noFeatureDeduce)
                    .addFeature(this.globalConfig.verifiedEnabledFeatures)
                    .addFeature(alwaysEnabledFeatures)
                    .addFeature(propagatedFeatures[name].toArray())
                    .deduceTargetFeatures(triple)
                    .setFeatureMapping(mapping)
                    .collect()

                propagatedFeatures[name].add(all: features)
                for (feature in features) {
                    if (
                        let Some(fname) <- feature.depName &&
                        let Some(featureSet) <- propagatedFeatures.get(fname) &&
                        featureSet.add(feature)
                    ) { changed = true }
                }
            }
        }
    }

    // read incremental cache of bin-dependencies and pkg-dependencies
    func loadDepIncrementalCache(): Unit {
        let depCachePath = Path(this.globalConfig.targetDir).join(DEP_INCREMENTAL_CACHE).toString()
        if (!fileExists(depCachePath)) {
            return
        }

        var buf = String.fromUtf8(File.readFrom(depCachePath))
        var dm = DataModel.fromJson(JsonValue.fromStr(buf))

        match (dm) {
            case data: DataModelStruct =>
                this.binDepCacheMap = ConcurrentHashMap(
                    HashMap<String, RequiresPackages>.deserialize(data.get("bin")))
                this.pkgBuildDepCacheMap = ConcurrentHashMap(
                    HashMap<String, RequiresPackages>.deserialize(data.get("pkg-build")))
                this.pkgTestDepCacheMap = ConcurrentHashMap(
                    HashMap<String, RequiresPackages>.deserialize(data.get("pkg-test")))

            case _ =>
                throw Exception("this data is not DataModelStruct")
        }
    }

    // update incremental cache of bin-dependencies and pkg-dependencies
    func updateDepIncrementalCache(): Unit {
        let binCachePath = Path(this.globalConfig.targetDir).join(DEP_INCREMENTAL_CACHE).toString()
        let dmCacheRoot = DataModelStruct()
            .add(field<HashMap<String, RequiresPackages>>(
                "bin", this.binDepCacheMap |> collectHashMap))
            .add(field<HashMap<String, RequiresPackages>>(
                "pkg-build", this.pkgBuildDepCacheMap |> collectHashMap))
            .add(field<HashMap<String, RequiresPackages>>(
                "pkg-test", this.pkgTestDepCacheMap |> collectHashMap))
        let cacheString = dmCacheRoot.toJson().toJsonString()
        createAndWriteFile(binCachePath, cacheString)
        return
    }

    func processPackageConfiguration(pkg: Package): Bool {
        var checkFlag = true
        for ((fullName, v) in pkg.packageConfiguration) {
            if (!this.packageDepMap.contains(fullName)) {
                eprintln(tr("Error: can not find the package '${fullName}' which is listed " +
                    "in 'package-configuration' field at ${getPath(pkg.path, CONFIG_FILE_NAME)}",
                    "错误：找不到 ${getPath(pkg.path, CONFIG_FILE_NAME)} 的 'package-configuration' 字段中列出的包 '${fullName}'"))
                checkFlag = false
                continue
            }

            if (!v.outputType.isValid || v.outputType == CompilerPlugin) {
                if (let str <- v.outputType.toString() && !str.isEmpty()) {
                    eprintln(tr("Error: the output-type '${str}' is invalid which is listed" +
                        " in 'package-configuration' field at ${getPath(pkg.path, CONFIG_FILE_NAME)}",
                        "错误：${getPath(pkg.path, CONFIG_FILE_NAME)} 的 'package-configuration' 字段中列出的 output-type '${str}' 无效"))
                    checkFlag = false
                }
            } else {
                this.packageDepMap[fullName].outputType = v.outputType
            }

            if (!v.compileOption.isEmpty()) {
                let item = this.packageDepMap[fullName]
                item.compileOption = combineOptionString(item.compileOption, v.compileOption)
                if (!crossCompileTarget.isEmpty() || !item.nativeCompileOption.isEmpty()) {
                    item.nativeCompileOption = combineOptionString(item.nativeCompileOption, v.compileOption)
                }
                if (item.hasTargetOptions) {
                    item.baseCompileOption = combineOptionString(item.baseCompileOption, v.compileOption)
                    for (name in item.targetCompileOptions.keys().toArray()) {
                        item.targetCompileOptions[name] = combineOptionString(
                            item.targetCompileOptions[name], v.compileOption)
                    }
                }
            }
        }

        return checkFlag
    }

    func checkTargetMacros(targetConfigMap: HashMap<String, TargetConfig>, pkg: Package): Bool {
        if (crossCompileTarget.isEmpty()) {
            return true
        }

        if (!targetConfigMap.contains(crossCompileTarget)) {
            return true
        }

        let allTargetMacros: String = targetConfigMap[crossCompileTarget].commonTargetInfo.allTargetMacros
        // Macro packages run on the host (lib-macro_*.so); a wasm macro library cannot be loaded by cjc.
        if (isWasmCrossCompile() && !allTargetMacros.isEmpty()) {
            eprintln(wasmUnsupportedFeatureMessage(
                "field 'target.${crossCompileTarget}.${COMPILE_TARGET_MACROS}' in ${getPath(pkg.path, CONFIG_FILE_NAME)}"))
            return false
        }
        if (!allTargetMacros.isEmpty()) {
            if (allTargetMacros != "all") {
                eprintln(tr("Error: the 'target.${crossCompileTarget}.${COMPILE_TARGET_MACROS}' field " +
                    "'${allTargetMacros}' in ${getPath(pkg.path, CONFIG_FILE_NAME)} is wrong, optional value is 'all'",
                    "错误：${getPath(pkg.path, CONFIG_FILE_NAME)} 中的 'target.${crossCompileTarget}.${COMPILE_TARGET_MACROS}' 字段 '${allTargetMacros}' 不正确，可选值为 'all'"))
                return false
            }
            this.targetMacroMods.add(pkg.name)
            return true
        }

        let someTargetMacros = targetConfigMap[crossCompileTarget].commonTargetInfo.someTargetMacros
        if (isWasmCrossCompile() && !someTargetMacros.isEmpty()) {
            eprintln(wasmUnsupportedFeatureMessage(
                "field 'target.${crossCompileTarget}.${COMPILE_TARGET_MACROS}' in ${getPath(pkg.path, CONFIG_FILE_NAME)}"))
            return false
        }
        if (!someTargetMacros.isEmpty()) {
            var checkFlag = true
            for (fullName in someTargetMacros) {
                if (!this.packageDepMap.contains(fullName)) {
                    eprintln(tr("Error: can not find the package '${fullName}' which is listed in " +
                        "'${COMPILE_TARGET_MACROS}' field at ${getPath(pkg.path, CONFIG_FILE_NAME)}",
                        "错误：找不到 ${getPath(pkg.path, CONFIG_FILE_NAME)} 的 '${COMPILE_TARGET_MACROS}' 字段中列出的包 '${fullName}'"))
                    checkFlag = false
                    continue
                }
                if (!this.packageDepMap[fullName].isMacroPackage) {
                    eprintln(tr("Error: the package '${fullName}' in " +
                        "'target.${crossCompileTarget}.${COMPILE_TARGET_MACROS}' field in " +
                        "${getPath(pkg.path, CONFIG_FILE_NAME)} is wrong, optional value must be a macro package name",
                        "错误：${getPath(pkg.path, CONFIG_FILE_NAME)} 的 'target.${crossCompileTarget}.${COMPILE_TARGET_MACROS}' 字段中的包 '${fullName}' 不正确，取值必须是宏包名"))
                    checkFlag = false
                    continue
                }
                this.targetMacroPkgs.add(fullName)
            }
            return checkFlag
        }

        return true
    }

    // Processing dependency module.
    func processDependencyModule(requires: HashMap<String, DepInfo>, prePath: String, preName: String, isLocked: Bool): BuildCheckResult {
        var buildCheckFlag = true
        var mockUsed = false
        for ((name, v) in requires) {
            // Apply pins only to dependencies reached in this resolution scope.
            if (v.isGitDep() && let Some(locked) <- this.lockedMap.get(name)) {
                let (_, error) = locked.isAlternative(v)
                if (error.isEmpty()) {
                    // Preserve the spelling of an explicit pin for existing case-sensitive caches.
                    v.commitId = v.commitId ?? locked.commitId
                    v.outputType = v.outputType ?? locked.outputType
                } else {
                    eprintln(tr("Error: locked dependency '${name}' changed; run 'cjpm update'",
                        "错误：锁定的依赖 '${name}' 已变更，请运行 'cjpm update'"))
                    return FAILED_BUILD_CHECK_RESULT
                }
            }
            // convert to absolute path for future comparisons
            if (let Some(vpath) <- v.path) {
                v.path = getPath(prePath, vpath)
            }

            if (isLocked) {
                v.importedPath = LOCK_FILE_NAME
                v.importedModuleName = LOCK_FILE_NAME
            } else {
                v.importedPath = Path(getCanonicalPath(prePath)).join(CONFIG_FILE_NAME).toString()
                v.importedModuleName = preName
            }

            var finalDepInfo: DepInfo = v
            if (finalDepInfo.isCenterRepoDep()) {
                // continue if replaced
                if (this.replaceMap.contains(name)) {
                    finalDepInfo = this.replaceMap[name]
                    if (let Some(newVersion) <- finalDepInfo.version) {
                        this.depAnalysisEngine.repoDepList.add((name, finalDepInfo))
                        continue
                    }
                } else {
                    this.depAnalysisEngine.repoDepList.add((name, finalDepInfo))
                    continue
                }
            }

            if (let Some(currentFinal) <- this.depAnalysisEngine.finalDepMap.get(name)) {
                let current = currentFinal.sourceInfo
                if (this.replaceMap.contains(name)) {
                    continue
                }
                let (isAlternative, errInfo) = current.isAlternative(v)
                let isGitLocalDep = this.checkGitLocalDep(name, current, v)
                if (!errInfo.isEmpty() && !isGitLocalDep) {
                    eprintln(tr("Error: modules with name '${name}' in dependency tree are conflicted. " +
                        "If existing dependency was updated in cjpm.toml then do `cjpm update`",
                        "错误：依赖树中名为 '${name}' 的模块存在冲突。如果在 cjpm.toml 中更新过已有依赖，请执行 `cjpm update`"))
                    eprintln(errInfo)
                    buildCheckFlag = false
                    continue
                }
                if (!errInfo.isEmpty() && isGitLocalDep) {
                    continue
                }
                if (errInfo.isEmpty() && !isAlternative) {
                    current.updateWith(v)
                    continue
                }
            } else if (let Some(replaceDepInfo) <- this.replaceMap.get(name)) {
                finalDepInfo = replaceDepInfo
                if (let Some(version) <- finalDepInfo.version) {
                    // replace with a central-repository dependence
                    this.depAnalysisEngine.repoDepList.add((name, finalDepInfo))
                    continue
                }
            }

            this.depAnalysisEngine.addDepInfo(name, finalDepInfo)

            let depInfo: DepInfo = this.depAnalysisEngine.finalDepMap[name].sourceInfo
            let (flag, isOnlineDep, depPath) = getDepPath(name, depInfo, prePath, this.globalConfig)
            if (!flag) {
                buildCheckFlag = false
                continue
            }

            freshGitPathDep(depInfo, this.globalConfig)

            // Recursive.
            let (checkSuccessful, mockUsedInDependentPackage) = this.depCheck(depPath, name, prePath, depInfo)
            if (isOnlineDep && !this.globalConfig.gitStack.pop()) {
                eprintln(tr("Error: failed to analyse online dependencies",
                    "错误：分析在线依赖失败"))
                buildCheckFlag = false
                continue
            }

            if (!checkSuccessful) {
                buildCheckFlag = false
            }
            if (mockUsedInDependentPackage) {
                mockUsed = true
            }
        }

        return (buildCheckFlag, mockUsed)
    }

    // Get valid package by validPackagePath.
    func processAllPkgs(tomlInfo: TomlInfo, features: HashSet<Feature>, deducer: FeatureDeducer): BuildCheckResult {
        var packageTasks = ArrayList<Future<(Bool, Bool)>>()
        let defaultSize = 16 // default parallel value
        let actualSize = min(defaultSize, maxParallelSize)
        let scanDepSem = Semaphore(actualSize)

        let directDeps = tomlInfo.getDirectDependencies()
        if (this.binDepMap.contains(tomlInfo.pkg.name)) {
            for (fullName in this.binDepMap[tomlInfo.pkg.name].packageRequiresSort) {
                let rootPkgName: String = getRootPkgName(fullName)
                if (!rootPkgName.isEmpty()) {
                    directDeps.add(rootPkgName)
                }
            }
        }
        if (this.crossBinDepMap.contains(tomlInfo.pkg.name)) {
            for (fullName in this.crossBinDepMap[tomlInfo.pkg.name].packageRequiresSort) {
                let rootPkgName: String = getRootPkgName(fullName)
                if (!rootPkgName.isEmpty()) {
                    directDeps.add(rootPkgName)
                }
            }
        }

        for (pkg in tomlInfo.pkg.validPkgMap) {
            if (!this.globalConfig.isTest && pkg.hasTestFiles && !pkg.hasProdFiles) {
                continue
            }
            scanDepSem.acquire()
            try {
                packageTasks.add(
                    spawn {
                        =>
                        try {
                            let pkgInfo: ResolveItem = ResolveItem(tomlInfo)
                            pkgInfo.packagePath = pkg.sources
                            pkgInfo.hasProdFiles = pkg.hasProdFiles
                            pkgInfo.hasTestFiles = pkg.hasTestFiles
                            pkgInfo.features = features
                            pkgInfo.featureDeducer = deducer
                            return runPackageTask(pkgInfo, pkg.timeStamp, directDeps)
                        } finally {
                            scanDepSem.release()
                        }
                    })
            } catch (e: Exception) {
                scanDepSem.release()
                let _ = waitForPackageScanTasks(packageTasks)
                throw e
            }
        }

        return waitForPackageScanTasks(packageTasks)
    }

    func waitForPackageScanTasks(packageTasks: ArrayList<Future<(Bool, Bool)>>): BuildCheckResult {
        var checkSuccessful = true
        var mockUsed = false
        for (task in packageTasks) {
            try {
                let (packageCheckSuccessful, mockUsedInPackage) = task.get()
                if (!packageCheckSuccessful) {
                    checkSuccessful = false
                }
                if (mockUsedInPackage) {
                    mockUsed = true
                }
            } catch (e: Exception) {
                synchronized(this.errPrintMtx) {
                    eprintln(tr("Error: ${e.message}", "错误：${e.message}"))
                }
                checkSuccessful = false
            } catch (e: Error) {
                synchronized(this.errPrintMtx) {
                    eprintln(tr("Error: ${e.message}", "错误：${e.message}"))
                }
                checkSuccessful = false
            }
        }
        return (checkSuccessful, mockUsed)
    }

    func runPackageTask(pkgInfo: ResolveItem, timeStamp: Int64, directDeps: HashSet<String>): BuildCheckResult {

        let info = getPackageInfo(pkgInfo.packagePath, pkgInfo.compileOption, pkgInfo.customizedOption, timeStamp) ??
            return FAILED_BUILD_CHECK_RESULT

        pkgInfo.fullName = info.packageName
        pkgInfo.isMacroPackage = info.isMacroPackage
        pkgInfo.accessLevel = info.accessLevel
        if (!pkgInfo.isPureTestPkg()) {
            pkgInfo.hasTestsInProdFiles = info.testUsed
        }

        if (!packageCheck(pkgInfo)) {
            return FAILED_BUILD_CHECK_RESULT
        }
        if (!appendPkgInfo(pkgInfo)) {
            synchronized(this.errPrintMtx) {
                eprintln(tr("Error: different package with same name '${pkgInfo.fullName}' is not supported",
                    "错误：不支持同名的不同包 '${pkgInfo.fullName}'"))
            }
            return FAILED_BUILD_CHECK_RESULT
        }

        for (d in info.dependencies where !d.isStdlibPackage) {
            // Native plugin APIs are supplied by the compiler host and must not be linked into the plugin.
            if (pkgInfo.outputType == CompilerPlugin && (d.packageName.startsWith("cjcj::") ||
                d.packageName == "cjcj.plugin" || d.packageName.startsWith("cjcj.plugin."))) { continue }
            let depRootPkgName: String = getRootPkgName(d.packageName)
            if (!directDeps.contains(depRootPkgName)) {
                synchronized(this.errPrintMtx) {
                    eprintln(tr("Error: root package '${pkgInfo.rootPkgName}' imports package '${d.packageName}' " +
                        "in its source code, but it is not added as a dependency in cjpm.toml",
                        "错误：根包 '${pkgInfo.rootPkgName}' 在源码中导入了包 '${d.packageName}'，但未在 cjpm.toml 中将其添加为依赖"))
                }
                return FAILED_BUILD_CHECK_RESULT
            }
            pkgInfo.requireDoublePkgs.add((d.packageName, d.orPkgName))
        }

        pkgInfo.stdRequires = info.stdDependencies

        // The output type of current module is executable, but other package should be static in this module.
        if (pkgInfo.modulePath == this.globalConfig.modulePath && isSubpackage(pkgInfo.fullName)) {
            if (pkgInfo.outputType == Exe) {
                pkgInfo.outputType = Static
            }
        }

        if (pkgInfo.isMacroPackage) {
            // The output type of macro package should be 'dynamic'.
            if (pkgInfo.outputType == Static || pkgInfo.outputType == CompilerPlugin) {
                pkgInfo.outputType = Dynamic
                pkgInfo.pluginTarget = None
            }
        }

        synchronized(this.packageMtx) {
            this.packageDepMap[pkgInfo.fullName] = pkgInfo
        }
        return (true, info.mockUsed)
    }

    // check if dep-package is executable
    func checkExePackage(src: String, dep: String): Bool {
        let rootPkgName: String = dep.split(".")[0]
        if (!this.depAnalysisEngine.finalDepMap.contains(rootPkgName)) {
            // bin-dependencies
            return false
        }
        let tomlInfo: TomlInfo = this.depAnalysisEngine.finalDepMap[rootPkgName].tomlInfo
        var flag: Bool = false
        if (dep == rootPkgName) {
            flag = (tomlInfo.pkg.outputType == Exe)
        }
        if (tomlInfo.pkg.packageConfiguration.contains(dep)) {
            flag = (tomlInfo.pkg.packageConfiguration[dep].outputType == Exe)
        }

        if (flag) {
            synchronized(this.errPrintMtx) {
                eprintln(tr("Error: package '${src}' imports root package '${dep}' " +
                    "in its source code, but root package is not compiled as a lib (outputType == 'executable')",
                    "错误：包 '${src}' 在源码中导入了根包 '${dep}'，但根包未编译为库（outputType == 'executable'）"))
            }
        }
        return flag
    }

    // consistency check between package name and path.
    func packageCheck(pkgInfo: ResolveItem): Bool {
        var isValid = true
        for (source in pkgInfo.packagePath._sources) {
            let canonicalizedPath = getPath(pkgInfo.modulePath, source.sourceSetDir.toString())
            let packagePath = source.srcDir.toString()
            let pkgPath = packagePath.removePrefix(canonicalizedPath)
            let actualName = getActualName(pkgPath, pkgInfo.rootPkgName)
            if (pkgInfo.fullName != actualName) {
                synchronized (this.errPrintMtx) {
                    eprintln(tr("Error: the package name in ${packagePath} is wrong, the right name should be '${actualName}'",
                        "错误：${packagePath} 中的包名不正确，正确的名称应为 '${actualName}'"))
                }
                isValid = false
            }
        }
        return isValid
    }

    func appendPkgInfo(pkgInfo: ResolveItem): Bool {
        synchronized(this.packageMtx) {
            if (this.sourceCodePkgList.contains(pkgInfo.fullName)) {
                return false
            }
            this.sourceCodePkgList.add(pkgInfo.fullName)
        }
        return true
    }

    func getPackageInfo(pkgSource: CJMPSource, cmdOption: String, customizedMap: HashMap<String, String>, timeStamp: Int64): ?RequiresPackages {
        let errors = ArrayList<String>()
        for (path in pkgSource.allPaths) {
            if (!sourcePathCheck(path)) {
                errors.add(tr("Error: the '${path}' contains illegal characters",
                    "错误：'${path}' 包含非法字符"))
            }
        }

        if (!errors.isEmpty()) {
            synchronized (this.errPrintMtx) {
                eprintln(
                    String.join(errors |> collectArray, delimiter: '\n')
                )
            }
            return None
        }

        var options = ""
        if (cmdOption.contains("--cfg")) {
            options = cmdOption
        }
        for (customizedKey in this.globalConfig.customizedOption) {
            if (customizedMap.contains(customizedKey) && customizedMap[customizedKey].contains("--cfg")) {
                options += " ${customizedMap[customizedKey]}"
            }
        }

        scanPkgInfo(pkgSource, timeStamp, isTest: this.globalConfig.isTest, compileOptions: options)
            .inspectErr { errs => synchronized (this.errPrintMtx) {
                for (e in errs) { eprintln(e) }
            } }.ok
    }

    func collectJsonInformation(tomlInfo: TomlInfo): ArrayList<String> {
        var jsonData = ArrayList<String>()
        jsonData.add(tomlInfo.pkg.name)
        for ((k, v) in tomlInfo.ffi.cLibs) {
            jsonData.add(k)
            jsonData.add(v)
        }
        for ((k, v) in tomlInfo.crossFfi.cLibs) {
            jsonData.add(k)
            jsonData.add(v)
        }
        jsonData.add(tomlInfo.pkg.outputType.toString())
        jsonData.add(tomlInfo.pkg.compileOption)
        jsonData.add(tomlInfo.pkg.linkOption)
        for ((k, v) in tomlInfo.profile.customizedOption) {
            jsonData.add(k)
            jsonData.add(v)
        }
        for ((k, v) in tomlInfo.pkg.packageConfiguration) {
            jsonData.add(k)
            jsonData.add(v.outputType.toString())
            jsonData.add(v.compileOption)
        }
        jsonData.add(tomlInfo.pkg.overrideCompileOption)
        if (this.binDepMap.contains(tomlInfo.pkg.name)) {
            let deps = this.binDepMap[tomlInfo.pkg.name]
            for (fullName in deps.packageRequiresSort) {
                jsonData.add(deps.packageRequires[fullName].libPath)
                jsonData.add(deps.packageRequires[fullName].libName)
            }
        }
        if (this.crossBinDepMap.contains(tomlInfo.pkg.name)) {
            let deps = this.crossBinDepMap[tomlInfo.pkg.name]
            for (fullName in deps.packageRequiresSort) {
                jsonData.add(deps.packageRequires[fullName].libPath)
                jsonData.add(deps.packageRequires[fullName].libName)
            }
        }
        return jsonData
    }

    func replaceRealPkg(): Bool {
        for ((sourcePkgName, item) in this.packageDepMap) {
            var depPkgName = ""
            for ((pkgName, orPkgName) in item.requireDoublePkgs) {
                if (orPkgName.isEmpty() || (!this.sourceCodePkgList.contains(orPkgName) &&
                    !this.binaryPkgList.contains(orPkgName))) {
                    depPkgName = pkgName
                } else {
                    depPkgName = orPkgName
                }
                if (checkExePackage(sourcePkgName, depPkgName)) {
                    return false
                }
                item.requires.add(depPkgName)
            }
        }
        return true
    }

    func checkSuperPkgDep(): Unit {
        for ((superPkgName, superPkgCfg) in this.superPkgMap) {
            // add requirement between combined root packages
            if (!this.packageDepMap.contains(superPkgName)) {
                continue
            }
            let checkedPkgSet: HashSet<String> = HashSet<String>()
            let extraSuperPkgDep: HashSet<String> = HashSet<String>()
            for (subPkg in superPkgCfg.subPkgSet) {
                extraSuperPkgDep.clear()
                let extraSuperPkgDep: HashSet<String> = HashSet<String>()
                getDepBetweenSuperPkg(subPkg, extraSuperPkgDep, checkedPkgSet)
                this.packageDepMap[superPkgName].requires.add(all: extraSuperPkgDep)
            }

            // add combine deps of all sub-pkg deps of super package from combined modules
            // and clear all these sub-pkg deps
            extraSuperPkgDep.clear()
            checkedPkgSet.remove(superPkgName)
            getDepBetweenSuperPkg(superPkgName, extraSuperPkgDep, checkedPkgSet)
            this.packageDepMap[superPkgName].requires.add(all: extraSuperPkgDep)
            this.packageDepMap[superPkgName].requires.remove(superPkgName)

            let dupSubPkgDep: HashSet<String> = HashSet<String>()
            for (dep in this.packageDepMap[superPkgName].requires) {
                if ((dep.split(".").size > 1) && (dep.split(".")[0] != superPkgName) &&
                    this.superPkgMap.contains(dep.split(".")[0])) {
                    dupSubPkgDep.add(dep)
                }
            }
            this.packageDepMap[superPkgName].requires.remove(all: dupSubPkgDep)

            // add force-linked sub-packages into requires, and record them
            // after toposort, remove them from requires
            this.packageDepMap[superPkgName].forcedRequires.add(all: superPkgCfg.subPkgSet)
            this.packageDepMap[superPkgName].forcedRequires.remove(all: this.packageDepMap[superPkgName].requires)
            this.packageDepMap[superPkgName].requires.add(all: this.packageDepMap[superPkgName].forcedRequires)
        }
    }

    func getDepBetweenSuperPkg(pkgName: String, extraSuperPkgDep: HashSet<String>,
        checkedPkgSet: HashSet<String>): Unit {
        if (checkedPkgSet.contains(pkgName)) {
            return
        }
        checkedPkgSet.add(pkgName)
        if (!this.packageDepMap.contains(pkgName)) {
            return
        }
        let srcSuperPkgName = pkgName.split(".")[0]
        for (dep in this.packageDepMap[pkgName].requires) {
            let dstSuperPkgName = dep.split(".")[0]
            if (srcSuperPkgName != dstSuperPkgName && this.superPkgMap.contains(dstSuperPkgName)) {
                extraSuperPkgDep.add(dstSuperPkgName)
            }
            getDepBetweenSuperPkg(dep, extraSuperPkgDep, checkedPkgSet)
        }
    }

    func checkGitLocalDep(name: String, curInfo: DepInfo, newInfo: DepInfo): Bool {
        if (!(curInfo.isGitDep() && newInfo.isPathDep()) || !this.depAnalysisEngine.finalDepMap.contains(name)) {
            return false
        }
        return this.depAnalysisEngine.finalDepMap[name].sourcePath == newInfo.path.getOrDefault({=> ""})
    }
}

func getActualName(pkgPath: String, rootPkgName: String): String {
    var actualName: String = rootPkgName
    if (pkgPath.isEmpty()) {
        return actualName
    }

    let dirs: Array<String> = pkgPath.removePrefix(PATH_SPLIT_CHAR).split(PATH_SPLIT_CHAR)
    for (dir in dirs) {
        let flag: Bool = dir.contains("-") || dir.contains(" ") || dir.contains(".")
        if (flag) {
            actualName += ".`${dir}`"
        } else {
            actualName += ".${dir}"
        }
    }

    return actualName
}

func constructSource(modulePath: String, srcDir: String, sourceSets: SourceLocations, deducer: FeatureDeducer, enabledFeatures: Array<Feature>, _globalFeatures: HashSet<Feature>): Result<(CJMPSource, HashSet<Feature>), String> {
    var _deducer = deducer
    let target = getCompileTarget()
    if (let Some(triple) <- Triple.fromString(target).ok) {
        _deducer = _deducer.deduceTargetFeatures(triple)
    }
    let localFeatures = _deducer
        .addFeature(enabledFeatures)
        .collect()
    let globalFeatures = _deducer
        .addFeature(_globalFeatures)
        .collect()
    assertion { globalFeatures.contains(all: localFeatures) }
    if (sourceSets.isEmpty) {
        return Ok((CJMPSource(modulePath, srcDir), localFeatures))
    } else {
        return sourceSets.selectSourceSets(modulePath, globalFeatures).map { it => (it, localFeatures) }
    }
}

func getAllPkgs(srcDir: CJMPSource, rootPkgName: String): Array<PackageInfo> {
    var pkgDirQueue = [srcDir]
    var validPkgs = ArrayList<PackageInfo>()
    var pathDepth = 0
    do {
        pathDepth++
        var temp = Array<CJMPSource>().iterator()
        for (pkgDir in pkgDirQueue) {
            let p = initPackageInfo(pkgDir)
                .inspectErr { e => println(e) }
                .ok ?? continue
            validPkgs.add(p)
            temp = temp |> concat(pkgDir.dirs())
        }
        pkgDirQueue = temp |> collectArray
    } while (pkgDirQueue.size != 0)

    if (pathDepth > 20) {
        eprintln(tr("Warning: the module depth of the '${rootPkgName}' is more than 20",
            "警告：'${rootPkgName}' 的模块深度超过 20"))
    }
    return validPkgs.toArray()
}

func initPackageInfo(pkgDir: CJMPSource): Result<PackageInfo, String> {
    var hasTestFile = false
    var hasProdFile = false
    var timeStamp: Int64 = Int64.Min
    for (fileInfo in pkgDir.files()) {
        let path = canonicalize(fileInfo.path)
        if (path.fileName.endsWith("_test.cj")) {
            hasTestFile = true
            timeStamp = max(timeStamp, fileInfo.lastModificationTime.toUnixTimeStamp().toSeconds())
        } else if (path.extensionName == "cj") {
            hasProdFile = true
            timeStamp = max(timeStamp, fileInfo.lastModificationTime.toUnixTimeStamp().toSeconds())
        }
    }
    if (hasTestFile || hasProdFile) {
        return Ok(PackageInfo(pkgDir, timeStamp, hasTestFile, hasProdFile))
    }
    if (pkgDir.allPaths.size == 1) {
        return Err(tr("Warning: there is no '.cj' file in directory '${pkgDir.allPaths[0]}', and its subdirectories will not be scanned as source code",
            "警告：目录 '${pkgDir.allPaths[0]}' 中没有 '.cj' 文件，其子目录不会作为源码扫描"))
    } else {
        return Err(tr("Warning: there is no '.cj' file in source-set directories '${pkgDir.allPaths}', and its subdirectories will not be scanned as source code",
            "警告：源集目录 '${pkgDir.allPaths}' 中没有 '.cj' 文件，其子目录不会作为源码扫描"))
    }
}

enum ScanDependencyError <: ToString {
    | FailedToExecute(String, String)
    | FailedToParse(String, String)
    | MultiplatformMergeError(String)

    public func toString(): String {
        match (this) {
            case FailedToExecute(cmd, error) =>
                let sb = StringBuilder()
                sb.append(error)
                sb.append("\n")
                sb.append(tr("Error: failed to obtain package import information, please execute '${cmd}' to check",
                    "错误：获取包导入信息失败，请执行 '${cmd}' 进行检查"))
                sb.toString()
            case FailedToParse(cmd, out) =>
                let sb = StringBuilder()
                sb.append(tr("Error: failed to parse package import information, please execute '${cmd}' to check",
                    "错误：解析包导入信息失败，请执行 '${cmd}' 进行检查"))
                sb.append("\n")
                sb.append(out)
                sb.toString()
            case MultiplatformMergeError(str) => str
        }
    }
}

private func scanDependencyArguments(packagePath: Path, isTest: Bool, compileOptions: String): ArrayList<String> {
    let arguments = ArrayList<String>()
    arguments.add(all: ["-p", "${packagePath}"])
    arguments.add("--scan-dependency")

    if (isTest) {
        arguments.add("--test")
    }
    arguments.add(all: extractCfgOption(compileOptions))
    return arguments
}

func scanDependency(packagePath: Path, isTest!: Bool = false, compileOptions!: String = ""): Result<RequiresPackages, ScanDependencyError> {
    let arguments = scanDependencyArguments(packagePath, isTest, compileOptions)
    let cmd: String = COMPILE_TOOL + " " + String.join(arguments.toArray(), delimiter: " ")
    let (scanFlag, out, error) = execWithOutput(COMPILE_TOOL, arguments)

    if (!scanFlag) {
        return Err(FailedToExecute(cmd, error))
    }

    try {
        Ok(RequiresPackages.deserialize(DataModel.fromJson(JsonValue.fromStr(out))))
    } catch (e: GetResultException) { // The features, specified in package are incorrect
        let sb = StringBuilder()
        sb.append(e.message.trimAscii())
        sb.append("\n\n")
        sb.append(out)
        Err(FailedToParse(cmd, sb.toString()))
    } catch (_: Exception) {
        Err(FailedToParse(cmd, out))
    }
}

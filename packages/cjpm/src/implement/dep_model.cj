// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.collection.concurrent.*
import std.sync.*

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
        HashMap<String, Int64>, HashMap<String, ArrayList<String>>) -> Unit): Unit {
        for ((name, _) in this.packageDepMap) {
            fn(name, this.indegrees, this.outdegrees, this.edges)
        }
        return
    }

    public func forEachDependency(name: String, fn: (String) -> Unit): Unit {
        if (let Some(item) <- packageDepMap.get(name)) {
            item.forEachDependency(fn)
        }
    }
}

extend DepModel {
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

        if (!runBuildScripts()) {
            return FAILED_BUILD_CHECK_RESULT
        }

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

    private func propagateFeatures(): Unit {
        for (name in this.depAnalysisEngine.finalDepMap.keys()) {
            propagatedFeatures[name] = HashSet()
        }

        let target = getCompileTarget()
        let triple = match (Triple.fromString(target)) {
            case Ok(value) => value
            case Err(err) => throw CliFailError(tr("Error: invalid target '${target}': ${err}",
                "错误：无效的目标平台 '${target}'：${err}"))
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
}

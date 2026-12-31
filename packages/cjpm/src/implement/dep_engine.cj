// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.sort.*
import std.sync.*
import std.fs.*
import std.time.*
import std.regex.*
import stdx.serialization.serialization.*
import stdx.encoding.json.*
import cjpm.util.tr
import cjpm.config.*
import stdx.crypto.common.CryptoException
import stdx.net.tls.common.TlsException

// Record modules finally chosen
public class FinalDepModule {
    public var name: String = ""                // module name
    public var sourceInfo: DepInfo = DepInfo()  // depInfo when imported
    public var sourcePath: String = ""          // path of source code
    public var tomlInfo: TomlInfo = TomlInfo()  // standardized toml data
    public var rootModulePath: String = ""      // path of root module for this analysis
}

/*
 * Engine for dependency-analysis
 *
 * Steps:
 * 1. Collect repo-deps after DepModel.depCheck (which only deal with local-deps and git-deps);
 * 2. Initialize dep-records for all collected repo-deps and make sure there is no confliction;
 * 3. Do BFS to fill dep-version map.
 */
public class DepAnalysisEngine {
    // sign of engine
    public var isTest: Bool = false
    public var isDebug: Bool = false
    public var refreshCache: Bool = false
    public var rootModulePath: String = ""
    public let target: String = getCompileTarget()

    // records of chosen dep-modules for each module name
    public let finalDepMap: HashMap<String, FinalDepModule> = HashMap<String, FinalDepModule>()

    // central-repo dependencies collected by DepModel.depCheck
    // records repo-deps imported by cjpm.lock
    public let lockRepoDepMap: HashMap<String, DepInfo> = HashMap<String, DepInfo>()
    // records repo-deps imported by local/git deps
    public let repoDepList: ArrayList<(String, DepInfo)> = ArrayList<(String, DepInfo)>()
    // records of replace modules
    public var replaceMap: HashMap<String, DepInfo> = HashMap<String, DepInfo>()
    public let replacedModuleSet: HashSet<String> = HashSet<String>()

    // data used for dep-analysis
    // current state
    public var currentState: DepAnalysisState = DepAnalysisState()
    // history states
    public let historyStates: ArrayStack<DepAnalysisState> = ArrayStack<DepAnalysisState>()
    // confliction counter: conflictedModule -> times
    public let conflictCounter: HashMap<String, Int64> = HashMap<String, Int64>()
    // record of broken index: name-version -> requireModule
    public let brokenRecord: HashMap<String, String> = HashMap<String, String>()

    // records for information from central repository
    // depot for central repository
    public var depot: Depot = Depot()
    // records of index for each version of each module
    public let indexMap: HashMap<String, HashMap<String, ArtifactIndex>> = HashMap<String, HashMap<String, ArtifactIndex>>()

    // record repo-dep from cjpm.lock
    public func recordLock(locked: HashMap<String, DepInfo>): Unit {
        for ((name, depInfo) in locked) {
            if (depInfo.isCenterRepoDep() && let Some(version) <- depInfo.version) {
                this.lockRepoDepMap.add(name, depInfo)
            }
        }
        locked.remove(all: this.lockRepoDepMap.keys())
    }

    // analyse repo-deps imported by local-deps and git-deps
    // repo-deps are expected to depend on only repo-deps
    public func analyseRepoDeps(): Bool {
        if (this.repoDepList.isEmpty()) {
            return true
        }

        this.depot = Depot.new() ?? return false

        // update index for replaced modules
        for ((fullName, replaceModule) in this.replaceMap) {
            if (let Some(version) <- replaceModule.version) {
                try {
                    let _ = DepRecord(fullName, version, OutputType.Unknown(""), this.depot, this.indexMap)
                } catch (ne: NoneValueException) {
                    // cannot find index or no available version for requirement
                    eprintln(tr("Error: ${ne.message}", "错误：${ne.message}"))
                    eprintln(tr("Error: module '${fullName}' from central repository in field 'replace' does not exist",
                        "错误：'replace' 字段中的中心仓模块 '${fullName}' 不存在"))
                    return false
                } catch (e: CryptoException | TlsException) {
                    eprintln(tr("Error: ${e.message}", "错误：${e.message}"))
                    eprintln(tr("Error: please ensure that openssl has been correctly installed and configured according to the \"Usage Instruction\" section of the documentation",
                        "错误：请确认已按照文档中“使用说明”一节正确安装并配置 openssl"))
                    return false
                } catch (e: Exception) {
                    if (e.message.contains("HttpEngine1#connect")) {
                        eprintln(tr("Error: ${e.message}", "错误：${e.message}"))
                        eprintln(tr("Error: unable to connect to https server.",
                            "错误：无法连接到 https 服务器。"))
                        return false
                    }
                    throw e
                }
            }
        }

        let conflictDepMap = HashMap<String, ArrayList<DepInfo>>()
        let conflictSet = HashSet<String>()

        this.replacedModuleSet.clear()
        let initialReplaced = HashSet<String>()

        // collect dep-record for repo-dep
        let depRecordMap: HashMap<String, DepRecord> = HashMap<String, DepRecord>()
        for ((name, repoDep) in this.repoDepList) {
            // replaced by local or git modules
            if (this.finalDepMap.contains(name)) {
                continue
            }

            // replaced by replace modules
            if (this.replaceMap.contains(name)) {
                initialReplaced.add(name)
                continue
            }

            // imported module is replaced
            if (!this.finalDepMap.contains(repoDep.importedModuleName) && repoDep.importedModuleName != BUILD_SCRIPT_NAME) {
                continue
            }

            let versionStr = repoDep.version ?? return false // always exist
            try {
                let depRecord = DepRecord(name, versionStr, repoDep.outputType ?? OutputType.Unknown(""), this.depot, this.indexMap)
                if (depRecordMap.contains(name)) {
                    conflictDepMap[name].add(repoDep)
                    if (!depRecordMap[name].combineRecords(depRecord)) {
                        conflictSet.add(name)
                    }
                } else {
                    depRecordMap.add(name, depRecord)
                    conflictDepMap.add(name, ArrayList<DepInfo>())
                    conflictDepMap[name].add(repoDep)
                }
            } catch (e: CryptoException | TlsException) {
                eprintln(tr("Error: ${e.message}", "错误：${e.message}"))
                eprintln(tr("Error: please ensure that openssl has been correctly installed and configured according to the \"Usage Instruction\" section of the documentation",
                    "错误：请确认已按照文档中“使用说明”一节正确安装并配置 openssl"))
                return false
            } catch (e: Exception) {
                eprintln(tr("Error: ${e.message}", "错误：${e.message}"))
                if (e.message.contains("HttpEngine1#connect")) {
                    eprintln(tr("Error: unable to connect to https server.",
                        "错误：无法连接到 https 服务器。"))
                    return false
                } else {
                    eprintln(tr("Error: wrong format with dependency '${name} = \"${versionStr}\"' depended by '${repoDep.importedModuleName}'",
                        "错误：'${repoDep.importedModuleName}' 依赖的 '${name} = \"${versionStr}\"' 格式不正确"))
                    return false
                }  
            }
        }

        for (conflictDep in conflictSet) {
            eprintln(tr("Error: no available artifact of module '${conflictDep}' could match all requirements from these modules:",
                "错误：模块 '${conflictDep}' 没有可用制品能同时满足以下模块的要求："))
            for (depInfo in conflictDepMap[conflictDep]) {
                let outputInfo = if (let Some(outputType) <- depInfo.outputType) { " with output-type = ${outputType.toString()}" } else { "" }
                eprintln(tr("    - '${depInfo.importedModuleName}' from '${depInfo.importedPath}', " +
                    "which requirement for '${conflictDep}' is '${depInfo.version ?? ""}'${outputInfo}",
                    "    - 来自 '${depInfo.importedPath}' 的 '${depInfo.importedModuleName}'，对 '${conflictDep}' 的要求为 '${depInfo.version ?? ""}'${outputInfo}"))
            }
        }
        if (!conflictSet.isEmpty()) {
            return false
        }

        // initialize state
        this.currentState = DepAnalysisState(depRecordMap, replacedModuleSet: initialReplaced)
        this.historyStates.add(DepAnalysisState(this.currentState))
        try {
            return doStateProcessing()
        } catch (e: CryptoException | TlsException) {
            eprintln(tr("Error: ${e.message}", "错误：${e.message}"))
            eprintln(tr("Error: please ensure that openssl has been correctly installed and configured according to the \"Usage Instruction\" section of the documentation",
                "错误：请确认已按照文档中“使用说明”一节正确安装并配置 openssl"))
            return false
        } catch (e: Exception) {
            if (e.message.contains("HttpEngine1#connect")) {
                eprintln(tr("Error: ${e.message}", "错误：${e.message}"))
                eprintln(tr("Error: unable to connect to https server.", "错误：无法连接到 https 服务器。"))
                return false
            }
            throw e
        }
    }

    /*
     * Till this step, we have already recorded all repo-deps directly imported from all local-deps and git-deps.
     * We have already collected all indexs of available versions, and select available versions due to original requirements.
     *
     * In this step, we will try to fix a version for each module, and download them if no confliction occurred.
     */
    func doStateProcessing(): Bool {
        // Step 1: decide which module will be fixed in this turn
        while (let Some(targetModuleName) <- this.currentState.unfixedQueue.remove()) {
            // Step 2: try to fix a version for current module
            let fixedVersion = this.currentState.depRecordMap[targetModuleName].getNextAvailable(this.lockRepoDepMap)
            if (fixedVersion.isEmpty()) {
                // Step 3: an unfixed module has no available version, backjump and mark last-chosen version as banned
                if (!this.backjump()) {
                    this.printErrorLog()
                    return false
                }
                continue
            }
            this.currentState.currentModule = targetModuleName
            this.currentState.fixedVersionMap[targetModuleName] = fixedVersion

            // Step 4: get requirements of this version
            let depMap = this.collectDepMap(targetModuleName, fixedVersion)

            // Step 5: add requirements into state
            var checkFlag = true
            for ((name, indexDep) in depMap) {
                // replaced by local or git modules
                if (this.finalDepMap.contains(name)) {
                    continue
                }

                // replaced by replaced modules
                if (this.replaceMap.contains(name)) {
                    this.currentState.replacedModuleSet.add(name)
                    continue
                }

                if (!this.currentState.depRecordMap.contains(name)) {
                    // Step 5.1: new module is involved
                    if (!this.pushNewDep(targetModuleName, fixedVersion, name, indexDep)) {
                        checkFlag = false
                        break
                    }
                }
                // Step 5.2: dep-record already exists
                if (!this.pushExistedDep(targetModuleName, fixedVersion, name, indexDep)) {
                    checkFlag = false
                    break
                }
            }

            // Step 6: all requirements are checked, push state forward
            if (checkFlag) {
                this.historyStates.add(DepAnalysisState(this.currentState))
            }
        }

        // analysis succeed
        this.replacedModuleSet.clear()
        this.replacedModuleSet.add(all: this.currentState.replacedModuleSet)
        return this.downloadRepoDeps()
    }

    // current state failed, backjump
    func backjump(): Bool {
        if (this.currentState.currentModule.isEmpty()) {
            // no state to backjump, analysis failed
            return false
        }
        let lastChosenName = this.currentState.currentModule
        let lastChosenVersion = this.currentState.fixedVersionMap[lastChosenName]
        this.historyStates.remove()
        this.currentState = DepAnalysisState(this.historyStates.remove() ?? return false) // always exist
        this.currentState.depRecordMap[lastChosenName].banned.add(lastChosenVersion)
        this.historyStates.add(DepAnalysisState(this.currentState))
        return true
    }

    // failed when try to push state, reset and record failure
    func resetState(name: String, version: String): Unit {
        this.currentState = DepAnalysisState(this.historyStates.remove() ?? return) // always exist
        this.currentState.depRecordMap[name].banned.add(version)
        this.historyStates.add(DepAnalysisState(this.currentState))
    }

    /*
     * Step 5.1: new module is involved
     *
     * 1. create a new dep-record for new module, which may fail due to broken index;
     * 2. add into unfixed list.
     */
    func pushNewDep(targetModuleName: String, fixedVersion: String, depName: String, indexDep: IndexDep): Bool {
        try {
            this.currentState.depRecordMap.add(depName,
                DepRecord(depName, indexDep.require, indexDep.outputType, this.depot, this.indexMap))
        } catch (e: CryptoException | TlsException) {
            throw e
        } catch (e: Exception) {
            if (e.message.contains("HttpEngine1#connect")) {
                throw e
            }

            // index is broken
            this.brokenRecord.add("${targetModuleName}-${fixedVersion}", depName)
            this.resetState(targetModuleName, fixedVersion)
            return false
        }
        this.currentState.unfixedQueue.add(depName)
        return true
    }

    /*
     * Step 5.2: dep-record already exists
     *
     * 1. create a new requirement and add it into dep-record;
     * 2. add unmatched versions into banned list;
     * 3. three cases to backjump:
     *     (1). all versions are banned;
     *     (2). version that already chosen is banned;
     *     (3). require is invalid (usually not happened).
     */
    func pushExistedDep(targetModuleName: String, fixedVersion: String, depName: String, indexDep: IndexDep): Bool {
        if (!this.currentState.depRecordMap[depName].addNewRequirement(indexDep.require, this.indexMap)) {
            // requirement is invalid (no satisfied version or broken)
            this.brokenRecord.add("${targetModuleName}-${fixedVersion}", depName)
            this.resetState(targetModuleName, fixedVersion)
            return false
        }

        // output-type of new require does not match
        if (!this.currentState.depRecordMap[depName].combineOutputType(indexDep.outputType)) {
            counterConfliction(depName)
            this.resetState(targetModuleName, fixedVersion)
            return false
        }

        // version already chosen is banned
        if (this.currentState.fixedVersionMap.contains(depName) &&
            this.currentState.depRecordMap[depName].banned.contains(this.currentState.fixedVersionMap[depName])) {
            counterConfliction(depName)
            this.resetState(targetModuleName, fixedVersion)
            return false
        }

        // all versions are banned
        if (this.currentState.depRecordMap[depName].banned.size == this.currentState.depRecordMap[depName].available.size) {
            counterConfliction(depName)
            this.resetState(targetModuleName, fixedVersion)
            return false
        }

        return true
    }

    // Collect all dependencies in need
    func collectDepMap(name: String, version: String): HashMap<String, IndexDep> {
        let depMap = HashMap<String, IndexDep>()
        let rawDeps = ArrayList<IndexDep>()
        let index = this.indexMap[name][version]
        rawDeps.add(all: index.dependencies)
        if (this.isTest) {
            rawDeps.add(all: index.testDependencies)
        }

        for (indexDep in rawDeps) {
            if (indexDep.name == name) {
                continue
            }

            if ((let Some(targetName) <- indexDep.target) && (targetName != this.target)) {
                continue
            }
            if ((let Some(mode) <- indexDep.depType) && ((mode == "debug") != this.isDebug)) {
                continue
            }

            if (depMap.contains(indexDep.name)) {
                // Use strict total specificity order: target+mode (3) > target-only (2) > mode-only (1) > base (0).
                let newRank = (if (indexDep.target.isSome()) { 2 } else { 0 }) +
                    (if (indexDep.depType.isSome()) { 1 } else { 0 })
                let existing = depMap[indexDep.name]
                let oldRank = (if (existing.target.isSome()) { 2 } else { 0 }) +
                    (if (existing.depType.isSome()) { 1 } else { 0 })
                if (newRank > oldRank) {
                    depMap.add(indexDep.name, indexDep)
                }
            } else {
                depMap.add(indexDep.name, indexDep)
            }
        }

        return depMap
    }

    // print the worst 3 conflictions when failed to analyse
    // and print all broken index
    func printErrorLog(): Unit {
        eprintln(tr("Error: conflictions occurred between dependencies from central repository:",
            "错误：中心仓依赖之间存在冲突："))
        for ((name, repoDep) in this.repoDepList) {
            let versionStr = repoDep.version ?? continue
            eprintln(tr("\t- '${name} = \"${versionStr}\"' depended by '${repoDep.importedModuleName}'",
                "\t- '${repoDep.importedModuleName}' 依赖 '${name} = \"${versionStr}\"'"))
        }

        let conflicts: Array<(String, Int64)> = this.conflictCounter.toArray()
        sort(conflicts, lessThan: { l: (String, Int64), r: (String, Int64) => l[1] > r[1] })
        eprintln("")
        eprintln(tr("\tThese are modules which cause the most conflictions, please try to force them with field 'replace':",
            "\t以下模块引起的冲突最多，请尝试使用 'replace' 字段强制指定："))
        for (index in 0..conflicts.size) {
            if (index >= 3) {
                break
            }
            eprintln("\t\t${conflicts[index][0]}")
        }

        if (!this.brokenRecord.isEmpty()) {
            eprintln("")
            eprintln(tr("\tThese index may be broken, please try to fix them with 'cjpm update':",
                "\t以下索引可能已损坏，请尝试使用 'cjpm update' 修复："))
            for ((sourceName, depName) in this.brokenRecord) {
                eprintln(tr("\t\tRequire for module '${depName}' in index of '${sourceName}'",
                    "\t\t'${sourceName}' 的索引中要求模块 '${depName}'"))
            }
        }
    }

    // download all deps
    func downloadRepoDeps(): Bool {
        var downloadTasks = ArrayList<Future<Bool>>()
        let defaultSize = 16 // default parallel value
        let actualSize = min(defaultSize, maxParallelSize)
        let downloadSem = Semaphore(actualSize)
        let downloadMtx: Mutex = Mutex()

        // down replaced repo-dep together
        for ((name, replaceInfo) in this.replaceMap) {
            if (let Some(version) <- replaceInfo.version) {
                this.currentState.fixedVersionMap.add(name, version)
                try {
                    this.currentState.depRecordMap.add(name,
                        DepRecord(name, version, replaceInfo.outputType ?? OutputType.Unknown(""), this.depot, this.indexMap))
                } catch (ne: NoneValueException) {
                    // cannot find index or no available version for requirement
                    eprintln(tr("Error: ${ne.message}", "错误：${ne.message}"))
                    eprintln(tr("Error: dependency '${name}' in field 'replace' is not valid",
                        "错误：'replace' 字段中的依赖 '${name}' 无效"))
                    return false
                }
            }
        }

        for ((fullName, version) in this.currentState.fixedVersionMap) {
            // Validate before the cache shortcut too. A cached source directory is
            // not permission to silently replace the lock's registry identity.
            if (!checkRegistryLock(fullName, version)) {
                return false
            }
        }

        for ((fullName, version) in this.currentState.fixedVersionMap) {
            let (org, name) = splitFullName(fullName)
            downloadSem.acquire()
            downloadTasks.add(
                spawn {
                    =>
                    try {
                        // download artifact
                        let sourcePath = Path(this.depot.localRepo).join("source").
                            join(if (org.isEmpty()) { "default" } else { org }).
                            join("${name}-${version}").toString()
                        if (this.refreshCache || !directoryExists(sourcePath)) {
                            try {
                                let checksum: ?String = if (let Some(locked) <- this.lockRepoDepMap.get(fullName)) {
                                    locked.checksum
                                } else { None }
                                let (flag, output) = this.depot.download(name, org, version, lockedChecksum: checksum)
                                if (!flag) {
                                    eprintln(tr("Error: ${output}", "错误：${output}"))
                                    return false
                                }
                            } catch (e: CryptoException | TlsException) {
                                eprintln(tr("Error: ${e.message}", "错误：${e.message}"))
                                eprintln(tr("Error: please ensure that openssl has been correctly installed and configured according to the \"Usage Instruction\" section of the documentation",
                                    "错误：请确认已按照文档中“使用说明”一节正确安装并配置 openssl"))
                                return false
                            } catch (e: Exception) {
                                eprintln(tr("Error: ${e.message}", "错误：${e.message}"))
                                if (e.message.contains("HttpEngine1#connect")) {
                                    eprintln(tr("Error: unable to connect to https server.",
                                        "错误：无法连接到 https 服务器。"))
                                }
                                return false
                            }
                        }

                        // save final module
                        let finalDep = FinalDepModule()
                        finalDep.name = fullName
                        finalDep.sourcePath = sourcePath
                        finalDep.rootModulePath = this.rootModulePath
                        finalDep.sourceInfo.version = version
                        if (this.currentState.depRecordMap[fullName].outputType.isValid) {
                            finalDep.sourceInfo.outputType = this.currentState.depRecordMap[fullName].outputType
                        }
                        synchronized(downloadMtx) {
                            this.finalDepMap.add(fullName, finalDep)
                        }

                        return true
                    } finally {
                        downloadSem.release()
                    }
                }
            )
        }

        return waitForRegistryDownloads(downloadTasks)
    }

    func checkRegistryLock(name: String, version: String): Bool {
        let locked = this.lockRepoDepMap.get(name) ?? return true
        if (locked.source.isSome() && locked.version != Some(version)) {
            eprintln(tr("Error: locked version of '${name}' changed; run 'cjpm update'",
                "错误：'${name}' 的锁定版本已变更，请运行 'cjpm update'"))
            return false
        }
        // v0 has no source/checksum. Its resolved metadata is filled on migration.
        if (let Some(source) <- locked.source) {
            let expectedSource = "registry+${this.depot.baseUrl.removeSuffix("/")}"
            let indexChecksum = this.indexMap[name][version].sha256sum.toAsciiLower()
            let expectedChecksum = if (indexChecksum.isEmpty()) { "" } else { "sha256:${indexChecksum}" }
            if (source != expectedSource || locked.checksum != Some(expectedChecksum)) {
                eprintln(tr("Error: locked registry source/checksum of '${name}' changed; run 'cjpm update'",
                    "错误：'${name}' 锁定的仓库源或校验和已变更，请运行 'cjpm update'"))
                return false
            }
        }
        return true
    }

    func initFinalKey(name: String): Unit {
        if (!finalDepMap.contains(name)) {
            finalDepMap.add(name, FinalDepModule())
        }
    }

    public func getDepMap(): HashMap<String, DepInfo> {
        let depMap = HashMap<String, DepInfo>()
        for ((name, depModule) in finalDepMap) {
            // Copy: lock metadata must not change dependency declarations used by the build.
            let dep = DepInfo.deserialize(depModule.sourceInfo.serialize())
            dep.pathDepInGit = depModule.sourceInfo.pathDepInGit
            let names = HashSet<String>()
            if (dep.isCenterRepoDep()) {
                let version = dep.version.getOrThrow()
                dep.source = "registry+${this.depot.baseUrl}"
                let checksum = this.indexMap[name][version].sha256sum.toAsciiLower()
                dep.checksum = if (checksum.isEmpty()) { "" } else { "sha256:${checksum}" }
                names.add(all: this.collectDepMap(name, version).keys())
            } else {
                dep.version = depModule.tomlInfo.pkg.version
                if (dep.isGitDep()) {
                    dep.source = gitLockSource(dep)
                }
                names.add(all: depModule.tomlInfo.dependencies.keys())
                if (this.isTest) {
                    names.add(all: depModule.tomlInfo.testDependencies.keys())
                }
            }
            dep.dependencies = names.toArray()
            sort(dep.dependencies)
            depMap.add(name, dep)
        }
        return depMap
    }

    public func addDepInfo(name: String, depInfo: DepInfo): Unit {
        initFinalKey(name)
        finalDepMap[name].sourceInfo = depInfo
    }

    public func addDepPath(name: String, depPath: String): Unit {
        initFinalKey(name)
        finalDepMap[name].sourcePath = depPath
    }

    public func addDepToml(name: String, depToml: TomlInfo): Unit {
        initFinalKey(name)
        finalDepMap[name].tomlInfo = depToml
    }

    public func addDepRoot(name: String, depRoot: String): Unit {
        initFinalKey(name)
        finalDepMap[name].rootModulePath = depRoot
    }

    func counterConfliction(name: String): Unit {
        if (this.conflictCounter.contains(name)) {
            this.conflictCounter[name] += 1
        } else {
            this.conflictCounter[name] = 1
        }
    }
}

// Record of template analysis result for one module
public class DepRecord {
    public let name: String
    public let org: String
    public let fullName: String
    public let requires: ArrayList<RequireVersion> = ArrayList<RequireVersion>()
    public var outputType: OutputType
    public let available: ArrayList<String> = ArrayList<String>()
    public let banned: HashSet<String> = HashSet<String>()

    public init(other: DepRecord) {
        this.name = other.name
        this.org = other.org
        this.fullName = other.fullName
        this.available.add(all: other.available)
        this.banned.add(all: other.banned)
        for (require in other.requires) {
            this.requires.add(RequireVersion(require))
        }
        this.outputType = other.outputType
    }

    // initialize with exception
    public init(name: String, require: String, outputType: OutputType,
        depot: Depot, indexMap: HashMap<String, HashMap<String, ArtifactIndex>>) {
        this.fullName = name
        this.outputType = if (outputType.isValid) { outputType } else { OutputType.Unknown("") }
        (this.org, this.name) = splitFullName(this.fullName)
        this.requires.add(RequireVersion(this.fullName, require))

        // try to get available versions based on index
        var newDownloadFlag = false
        var indexPath = depot.getIndex(this.name, this.org)
        if (indexPath.isEmpty()) {
            // no local index, try to update
            if (!depot.updateIndex(this.name, this.org)) {
                // failed to update with error log in updateIndex
                throw NoneValueException(tr("cannot get index for '${this.fullName}'",
                    "无法获取 '${this.fullName}' 的索引"))
            }
            indexPath = depot.getIndex(this.name, this.org)
            newDownloadFlag = true
        }

        // get available set
        let availableSet = HashSet<String>()
        getAvailableSet(indexPath, indexMap, availableSet, newDownloadFlag)

        if (availableSet.isEmpty() && // cannot match any available version for the first time
            (!fileExists(indexPath) || // index is not newest, and is deleted because it is broken
            (DateTime.now().toUnixTimeStamp().toHours() - FileInfo(indexPath).lastModificationTime.toUnixTimeStamp().toHours() >= 24))) { // index is too old
            if (!depot.updateIndex(this.name, this.org)) {
                // failed to update with error log in updateIndex
                throw NoneValueException(tr("cannot get index for '${this.fullName}', and local index is invalid",
                    "无法获取 '${this.fullName}' 的索引，且本地索引无效"))
            }
            getAvailableSet(indexPath, indexMap, availableSet, true)
        }

        // no available version for first requirement
        if (availableSet.isEmpty()) {
            throw NoneValueException(tr("no available version for module '${this.fullName}' by require '${require}'",
                "模块 '${this.fullName}' 没有满足要求 '${require}' 的可用版本"))
        }

        // sort available list
        let availableArray = availableSet.toArray()
        sort(availableArray, lessThan: { l: String, r: String => SingleVersion(l) > SingleVersion(r) })
        this.available.add(all: availableArray)
    }

    // update index map and get available set
    func getAvailableSet(indexPath: String, indexMap: HashMap<String, HashMap<String, ArtifactIndex>>,
        availableSet: HashSet<String>, isNewest: Bool): Unit {
        func dealWithBrokenIndex(): Unit {
            if (isNewest) {
                // index is newest, report unexpected failure
                throw NoneValueException(tr("broken index for '${this.fullName}' in repository, please contact relative authors",
                    "仓库中 '${this.fullName}' 的索引已损坏，请联系相关作者"))
            }

            // index is not newest, delete broken index
            eprintln(tr("Warning: index for '${this.fullName}' is broken, try to refresh it",
                "警告：'${this.fullName}' 的索引已损坏，正在尝试刷新"))
            deleteFile(indexPath)
        }

        let indexMapForModule = HashMap<String, ArtifactIndex>()

        // read index for each version
        var indexRawData = String.fromUtf8(File.readFrom(indexPath))
        var indexIter = indexRawData.lines()
        let versionRegex = Regex(REGEXP_VERSION)
        while (true) {
            match (indexIter.next()) {
                case Some(indexStr) =>
                    try {
                        let index: ArtifactIndex = ArtifactIndex.deserialize(DataModel.fromJson(JsonValue.fromStr(indexStr)))
                        if (index.yanked) {
                            continue
                        }

                        if (!versionRegex.matches(index.version)) {
                            // version is broken
                            dealWithBrokenIndex()
                            return
                        }

                        indexMapForModule.add(index.version, index)
                    } catch (_: Exception) {
                        // index is broken
                        dealWithBrokenIndex()
                        return
                    }
                case None => break
            }
        }

        // index is empty, delete it
        if (indexMapForModule.isEmpty()) {
            dealWithBrokenIndex()
            return
        }

        indexMap.add(this.fullName, indexMapForModule)

        // get available set
        for ((version, _) in indexMapForModule) {
            if (this.requires[0].isMatchWith(version)) {
                availableSet.add(version)
            }
        }
    }

    // combine two records
    public func combineRecords(other: DepRecord): Bool {
        // check if output-type matches
        if (!combineOutputType(other.outputType)) {
            return false
        }

        this.requires.add(all: other.requires)

        let combinedAvailable = HashSet<String>()
        for (version in this.available) {
            var conflictFlag = false
            for (req in this.requires) {
                if (!req.isMatchWith(version)) {
                    conflictFlag = true
                    break
                }
            }
            if (!conflictFlag) {
                combinedAvailable.add(version)
            }
        }
        for (version in other.available) {
            var conflictFlag = false
            for (req in this.requires) {
                if (!req.isMatchWith(version)) {
                    conflictFlag = true
                    break
                }
            }
            if (!conflictFlag) {
                combinedAvailable.add(version)
            }
        }

        // check if requires do not match
        this.available.clear()
        let availableArray = combinedAvailable.toArray()
        sort(availableArray, lessThan: { l: String, r: String => SingleVersion(l) > SingleVersion(r) })
        this.available.add(all: availableArray)
        return !this.available.isEmpty()
    }

    public func combineOutputType(otherOutputType: OutputType): Bool {
        // check if output-type matches
        if (this.outputType.isValid && !otherOutputType.isValid) {
            // current record do config output-type, and coming record do not config, do nothing
            return true
        } else if (!this.outputType.isValid && otherOutputType.isValid) {
            // current record do not config output-type, and comming record do config, replace it
            this.outputType = otherOutputType
            return true
        } else {
            // both do or do not config, verify if they are the same
            return this.outputType == otherOutputType
        }
    }

    // get the highest available version
    public func getNextAvailable(lockRepoDepMap: HashMap<String, DepInfo>): String {
        // if any version is locked, use it first
        if (let Some(locked) <- lockRepoDepMap.get(this.fullName)) {
            let lockedVersion = locked.version.getOrThrow()
            if (this.available.contains(lockedVersion) && !this.banned.contains(lockedVersion)) {
                return lockedVersion
            }
            // Preserve v0's version preference; a v1 identity is an explicit pin.
            if (locked.source.isSome()) { return "" }
        }

        for (version in this.available) {
            if (!this.banned.contains(version)) {
                return version
            }
        }
        return ""
    }

    // add new requirement and update banned list
    public func addNewRequirement(require: String, indexMap: HashMap<String, HashMap<String, ArtifactIndex>>): Bool {
        try {
            this.requires.add(RequireVersion(this.fullName, require))
        } catch (ne: NoneValueException) {
            // requirement from index is invalid, maybe broken
            return false
        }

        for (version in this.available) {
            for (req in this.requires) {
                if (!req.isMatchWith(version)) {
                    this.banned.add(version)
                    break
                }
            }
        }

        // check if new requirement is invalid
        for (version in indexMap[this.fullName].keys()) {
            if (this.requires[this.requires.size - 1].isMatchWith(version)) {
                return true
            }
        }

        // no version in index matches with newest requirement
        return false
    }
}

/*
 * State for each iteration of dep-analysis
 *
 * Each state includes:
 * 1. version map for fixed module names so far;
 * 2. dep-record map for all related modules;
 * 3. unfixed modules in dep-record map.
 */
public class DepAnalysisState {
    public var currentModule: String = ""
    public let fixedVersionMap: HashMap<String, String> = HashMap<String, String>()
    public let depRecordMap: HashMap<String, DepRecord>
    public let unfixedQueue: ArrayQueue<String> = ArrayQueue<String>()
    public let replacedModuleSet: HashSet<String> = HashSet<String>()

    public init() {
        this.depRecordMap = HashMap<String, DepRecord>()
    }

    public init(depRecordMap: HashMap<String, DepRecord>, replacedModuleSet!: HashSet<String> = HashSet<String>()) {
        this.depRecordMap = depRecordMap
        for (name in this.depRecordMap.keys()) {
            unfixedQueue.add(name)
        }
        this.replacedModuleSet.add(all: replacedModuleSet)
    }

    public init(other: DepAnalysisState) {
        this.currentModule = other.currentModule
        this.fixedVersionMap.add(all: other.fixedVersionMap)
        this.depRecordMap = HashMap<String, DepRecord>()
        for ((name, depRecord) in other.depRecordMap) {
            this.depRecordMap.add(name, DepRecord(depRecord))
        }
        for (name in other.unfixedQueue) {
            this.unfixedQueue.add(name)
        }
        this.replacedModuleSet.add(all: other.replacedModuleSet)
    }
}


// A failed task must not let resolution return while another download is still running.
func waitForRegistryDownloads(tasks: ArrayList<Future<Bool>>): Bool {
    var succeeded = true
    for (task in tasks) {
        try {
            if (!task.get()) {
                succeeded = false
            }
        } catch (e: Exception) {
            eprintln(tr("Error: ${e.message}", "错误：${e.message}"))
            succeeded = false
        }
    }
    return succeeded
}

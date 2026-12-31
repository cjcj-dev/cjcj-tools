// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.fs.*
import std.sync.*
import cjpm.util.tr
import cjpm.config.*

let UPDATE_GLOBAL_CONFIG = GlobalConfig()
let UPDATE_ANALYSIS_ENGINE = DepAnalysisEngine()
let UPDATE_INDEX_LIST = ArrayList<(String, String)>()
var UPDATE_DEPOT = Depot()

// Command update implement.
public func doUpdate(): Bool {
    // main prepares the index before resolving either scripts or ordinary dependencies.
    // initialize dep-analysis engine
    UPDATE_ANALYSIS_ENGINE.isTest = true
    UPDATE_ANALYSIS_ENGINE.refreshCache = true
    UPDATE_ANALYSIS_ENGINE.rootModulePath = getCanonicalPath(DIR_CURRENT)

    var tomlInfo: TomlInfo = loadModuleFile(DIR_CURRENT) ?? return false
    if (!checkForWorkspace(DIR_CURRENT, tomlInfo, "", requireCLibs: false)) {
        return false
    }

    let (loadFlag, lockFile) = loadLockFile(DIR_CURRENT)
    if (!loadFlag) {
        return false
    }

    // update 'cjpm.lock' file
    var checkFlag: Bool = updateDepMap(DIR_CURRENT, "", "", None)
    if (!COMMON_INFO.inWorkspace) {
        if (!checkFlag) {
            return false
        }
    } else {
        for (mem in COMMON_INFO.members) {
            checkFlag = checkFlag && updateDepMap(mem, "", "", None)
        }
        if (!checkFlag) {
            return false
        }
    }

    // deal with repo-deps
    if (!UPDATE_ANALYSIS_ENGINE.analyseRepoDeps()) {
        return false
    }

    // toml check for repo-deps
    for ((_, finalDep) in UPDATE_ANALYSIS_ENGINE.finalDepMap) {
        if (!finalDep.sourceInfo.isCenterRepoDep()) {
            continue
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
        if (!verifyModuleConfig(tomlInfo, finalDep.sourcePath, DIR_CURRENT, requireCLibs: false)) {
            return false
        }
    }

    // Don't add path dependencies for 'cjpm.lock'
    let depMap = UPDATE_ANALYSIS_ENGINE.getDepMap()
    depMap.removeIf {_, v => v.path.isSome()}

    lockFile.requires = ModuleLock(depMap).requires
    return writeResolvedLocks(DIR_CURRENT, lockFile)
}

func updateDepMap(path: String, preName: String, prePath: String, requires: ?DepInfo): Bool {
    if (!directoryExists(path)) {
        eprintln(tr("Error: the path '${path}' does not exist", "错误：路径 '${path}' 不存在"))
        return false
    }

    var tomlInfo = loadModuleFile(path) ?? return false
    if (!tomlInfo.pkg.organization.isEmpty()) {
        tomlInfo.pkg.name = tomlInfo.pkg.organization + "::" + tomlInfo.pkg.name
    }
    var curModulePath: String = path

    if (let Some(depInfo) <- requires) {
        if (tomlInfo.isWorkSpaceConfig) {
            let memPath = searchModuleFromWorkspace(tomlInfo, preName, curModulePath)
            if (memPath.isEmpty()) {
                eprintln(tr("Error: the member module '${preName}' does not exist in the workspace of '${path}'",
                    "错误：'${path}' 工作空间中不存在成员模块 '${preName}'"))
                return false
            }
            tomlInfo = loadModuleFile(memPath) ?? return false
            depInfo.pathInWorkspace = memPath
            curModulePath = memPath
        }
    }

    if (!verifyModuleConfig(tomlInfo, curModulePath, DIR_CURRENT, requireCLibs: false)) {
        return false
    }

    if (let Some(depInfo) <- requires) {
        // verify that `requires` block that added this module is compatible with its medatada
        if (preName != tomlInfo.pkg.name) {
            eprintln(tr("Error: the require name '${preName}' is different to name '${tomlInfo.pkg.name}'",
                "错误：依赖名 '${preName}' 与模块名 '${tomlInfo.pkg.name}' 不一致"))
            eprintln("  - ${Path(getCanonicalPath(prePath)).join(CONFIG_FILE_NAME).toString()}")
            eprintln("  - ${Path(curModulePath).join(CONFIG_FILE_NAME).toString()}")
            return false
        }
    } else {
        UPDATE_ANALYSIS_ENGINE.addDepInfo(tomlInfo.pkg.name, DepInfo(getCanonicalPath(curModulePath)))
    }
    UPDATE_ANALYSIS_ENGINE.addDepPath(tomlInfo.pkg.name, curModulePath)
    UPDATE_ANALYSIS_ENGINE.addDepToml(tomlInfo.pkg.name, tomlInfo)

    tomlInfo.pkg.path = curModulePath
    return updateDepModule(tomlInfo.dependencies, curModulePath, tomlInfo.pkg.name, "dependencies") &&
        updateDepModule(tomlInfo.testDependencies, curModulePath, tomlInfo.pkg.name, "test-dependencies")
}

func updateDepModule(requires: HashMap<String, DepInfo>, prePath: String, preName: String, fieldName: String): Bool {
    var updateCheckFlag = true
    for ((name, v) in requires) {
        // save temp repo-dep
        v.importedPath = Path(getCanonicalPath(prePath)).join(CONFIG_FILE_NAME).toString()
        v.importedModuleName = preName
        if (let Some(version) <- v.version) {
            UPDATE_ANALYSIS_ENGINE.repoDepList.add((name, v))
            continue
        }

        // convert to absolute path for future comparisons
        if (let Some(vpath) <- v.path) {
            if (!checkEnvVars(vpath, prePath)) {
                updateCheckFlag = false
                continue
            }
            let newPath = replaceEnvVars(vpath)
            if (newPath.isEmpty()) {
                eprintln(tr("Error: the path can't be empty which is listed in '${fieldName}' field" +
                    " at ${Path(prePath).join(CONFIG_FILE_NAME).toString()}",
                    "错误：${Path(prePath).join(CONFIG_FILE_NAME).toString()} 的 '${fieldName}' 字段中列出的路径不能为空"))
                updateCheckFlag = false
                continue
            }
            let depPath: String = getPath(prePath, newPath)
            if (!directoryExists(depPath)) {
                eprintln(tr("Error: the path '${newPath}' does not exist which is listed in '${fieldName}' field" +
                    " at ${Path(prePath).join(CONFIG_FILE_NAME).toString()}",
                    "错误：${Path(prePath).join(CONFIG_FILE_NAME).toString()} 的 '${fieldName}' 字段中列出的路径 '${newPath}' 不存在"))
                return false
            }
            v.path = depPath
        }

        if (let Some(currentDep) <- UPDATE_ANALYSIS_ENGINE.finalDepMap.get(name)) {
            let current = currentDep.sourceInfo
            let (isAlternative, errInfo) = current.isAlternative(v)
            let isGitLocalDep = checkGitLocalDep(name, current, v)
            if (!errInfo.isEmpty() && !isGitLocalDep) {
                eprintln(tr("Error: modules with name '${name}' in dependency tree are conflicted. " +
                    "If existing dependency was updated in cjpm.toml then do `cjpm update`",
                    "错误：依赖树中名为 '${name}' 的模块存在冲突。如果在 cjpm.toml 中更新过已有依赖，请执行 `cjpm update`"))
                eprintln(errInfo)
                updateCheckFlag = false
                continue
            }
            if (!errInfo.isEmpty() && isGitLocalDep) {
                continue
            }
            if (errInfo.isEmpty() && !isAlternative) {
                current.updateWith(v)
                continue
            }
        }
        UPDATE_ANALYSIS_ENGINE.addDepInfo(name, v)

        let depInfo: DepInfo = UPDATE_ANALYSIS_ENGINE.finalDepMap[name].sourceInfo
        let (flag, isOnlineDep, depPath) = getDepPath(name, depInfo, prePath, UPDATE_GLOBAL_CONFIG)
        if (!flag) {
            updateCheckFlag = false
            continue
        }

        freshGitPathDep(depInfo, UPDATE_GLOBAL_CONFIG)

        if (!updateDepMap(depPath, name, prePath, depInfo)) {
            updateCheckFlag = false
        }

        if (isOnlineDep && !UPDATE_GLOBAL_CONFIG.gitStack.pop()) {
            eprintln(tr("Error: failed to analyse online dependencies", "错误：分析在线依赖失败"))
            updateCheckFlag = false
        }
    }

    return updateCheckFlag
}

func checkGitLocalDep(name: String, curInfo: DepInfo, newInfo: DepInfo): Bool {
    if (!(curInfo.isGitDep() && newInfo.isPathDep()) || !UPDATE_ANALYSIS_ENGINE.finalDepMap.contains(name)) {
        return false
    }
    return UPDATE_ANALYSIS_ENGINE.finalDepMap[name].sourcePath == newInfo.path.getOrDefault({=> ""})
}

public func updateIndex(): Bool {
    if (!UPDATE_DEPOT.loadConfiguration(isError: false)) {
        return true
    }
    let indexDir = Path(UPDATE_DEPOT.localRepo).join("index").toString()
    if (!directoryExists(indexDir)) {
        return true
    }

    for (orgDir in getDirectoryList(indexDir)) {
        updateIndexForOrg(orgDir, orgDir.name)
    }

    let downloadTasks = ArrayList<Future<(Bool, String)>>()
    let defaultSize = 16 // default parallel value
    let actualSize = min(defaultSize, maxParallelSize)
    let downloadSem = Semaphore(actualSize)

    for ((org, name) in UPDATE_INDEX_LIST) {
        downloadSem.acquire()
        downloadTasks.add(
            spawn {
                =>
                try {
                    let organization = if (org == DEFAULT_ORGANIZATION) { "" } else { org }
                    return UPDATE_DEPOT.updateIndexWithOutput(name, organization)
                } finally {
                    downloadSem.release()
                }
            }
        )
    }

    // Join every refresh before consuming diagnostics or starting dependency resolution.
    let downloadErrorLogs = ArrayList<String>()
    for (task in downloadTasks) {
        try {
            if (let (false, output) <- task.get()) {
                downloadErrorLogs.add(output)
            }
        } catch (e: Exception) {
            downloadErrorLogs.add(e.message)
        }
    }

    if (!downloadErrorLogs.isEmpty()) {
        logDownloadErrors(downloadErrorLogs)
    }
    return true
}

func logDownloadErrors(downloadErrorLogs: ArrayList<String>): Unit {
    var hasOpenSSLError = false
    var hasConnectError = false
    let unknownErrors = HashSet<String>() 

    eprintln(tr("Warning: cannot update some index files due to following reason:",
        "警告：由于以下原因，部分索引文件无法更新："))

    for (output in downloadErrorLogs) {
        if (output.contains("Can not load openssl library") && !hasOpenSSLError) {
            eprintln(tr("Warning: ${output}", "警告：${output}"))
            eprintln(tr("Warning: please ensure that openssl has been correctly installed and configured according to the \"Usage Instruction\" section of the documentation",
                "警告：请确认已按照文档中“使用说明”一节正确安装并配置 openssl"))
            hasOpenSSLError = true
        } else if (output.contains("HttpEngine1#connect") && !hasConnectError) {
            eprintln(tr("Warning: ${output}", "警告：${output}"))
            eprintln(tr("Warning: unable to connect to https server.", "警告：无法连接到 https 服务器。"))
            hasConnectError = true
        } else {
            unknownErrors.add(output)
        }
    }

    for (msg in unknownErrors) {
        eprintln(tr("Warning: ${msg}", "警告：${msg}"))
    }
}

func updateIndexForOrg(dir: FileInfo, org: String): Unit {
    for (level1Dir in getDirectoryList(dir.path.toString())) {
        // directory of level1, size of name should be 2
        if (level1Dir.name.size != 2) {
            continue
        }
        for (level2Dir in getDirectoryList(level1Dir.path.toString())) {
            // directory of level1, size of name should be 1 or 2
            if (level2Dir.name.size > 2) {
                continue
            }
            for (indexFile in getFileList(level2Dir.path.toString())) {
                // files of index
                if (indexFile.name.startsWith(level1Dir.name + level2Dir.name)) {
                    UPDATE_INDEX_LIST.add((org, indexFile.name))
                }
            }
        }
    }
}

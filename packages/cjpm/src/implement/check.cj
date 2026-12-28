// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import cjpm.util.tr
import cjpm.config.*

// Dependency resolve.
func resolve(globalConfig: GlobalConfig, isScriptDep!: Bool = false,
    rootTomlDocument!: ?ModuleTomlDocument = None): (DepModel, Bool, Bool) {
    var dm = DepModel(globalConfig)

    let (loadFlag, lockFile) = loadLockFile(globalConfig.rootPath)
    if (!loadFlag) {
        return (dm, false, false)
    }

    let locked = if (isScriptDep) {
        if (globalConfig.updateScriptLocks) { HashMap<String, DepInfo>() } else { lockFile.scripts }
    } else { lockFile.requires }
    dm.depAnalysisEngine.refreshCache = isScriptDep && globalConfig.updateScriptLocks
    let (checkSuccessful, mockUsed) = dm.resolve(globalConfig.rootPath, locked, isScriptDep,
        rootTomlDocument: rootTomlDocument)
    if (!checkSuccessful) {
        return (dm, false, mockUsed)
    }

    let depMap = dm.depAnalysisEngine.getDepMap()
    // Don't lock path dependencies since it would only cause problems for transitive path dependencies
    depMap.removeIf {_, v => v.path.isSome()}

    // combined is only used in cjpm build
    if (!dm.globalConfig.isPureBuild) {
        dm.superPkgMap.clear()
    } else if (!applySuperPkgCombineState(dm, globalConfig.isProjectCombine)) {
        // Validate and apply profile.build.combined state (see lto_combine_state.cj).
        return (dm, false, mockUsed)
    }

    // Circular dependency check.
    if (!topoSort(dm)) {
        return (dm, false, mockUsed)
    }

    if (globalConfig.isProjectCombine) {
        // Project lto-combine root must link after all .bc dependencies are built.
        applyProjectCombineBuildOrder(dm, globalConfig.rootName)
    }

    // Check parent-child package accessLevel.
    if (!checkAccessLevel(dm)) {
        return (dm, false, mockUsed)
    }

    stripSuperPkgForcedRequires(dm)

    if (isScriptDep) {
        resolvedScriptDeps[getCanonicalPath(globalConfig.rootPath)] = dm.depAnalysisEngine.getDepMap()
    } else {
        lockFile.requires = ModuleLock(depMap).requires
        if (!writeResolvedLocks(globalConfig.rootPath, lockFile)) {
            return (dm, false, mockUsed)
        }
    }

    return (dm, true, mockUsed)
}

public func doCheck(memberModule: String, testCheck: Bool): Bool {
    let tomlInfo: TomlInfo = loadModuleFile(DIR_CURRENT) ?? return false
    if (!checkForWorkspace(DIR_CURRENT, tomlInfo, memberModule, isTest: testCheck)) {
        return false
    }

    let config = BuildConfig()
    let globalConfig = config.globalConfig
    if (!configurePluginTarget(tomlInfo, config)) { return false }
    globalConfig.isTest = testCheck
    let (dataModel, flag, _) = resolve(globalConfig)
    if (!flag) {
        return false
    }
    // Dependency scanning alone cannot run plugin semantic checks. Reuse the selected graph
    // and the ordinary incremental compiler tasks only if a plugin actually applies.
    if (dataModel.packageDepMap.values().iterator().any { pkg =>
        effectivePlugins(tomlInfo, pkg).values().iterator().any { plugin =>
            plugin.matches(pkg.rootPkgName, pkg.fullName)
        }
    }) {
        globalConfig.isSkipScript = true
        config.isIncremental = true
        if (!prepareTargetDirectory(config, tomlInfo) || !checkBuildConfiguration(tomlInfo, config)) { return false }
        let packages = prepareResolvedPackages(config, tomlInfo, dataModel, false) ?? return false
        if (!buildResolvedPackages(config, packages, false)) { return false }
    }
    let res: String = String.join(dataModel.readyPkgs.toArray(), delimiter: " -> ")
    println(tr("The valid serial compilation order is:\n    ${res}", "有效的串行编译顺序为：\n    ${res}"))
    return true
}

func checkAccessLevel(topoData: DepModel): Bool {
    var levelMap = HashMap<String, String>()
    for ((k, v) in topoData.packageDepMap) {
        levelMap[k] = v.accessLevel
    }

    var checkFlag: Bool = true
    for (subPkg in topoData.readyPkgs) {
        if (!subPkg.contains(".")) {
            continue
        }
        let parentPkg: String = getParentPkg(subPkg)
        if (!levelMap.contains(parentPkg) || !levelMap.contains(subPkg)) {
            continue
        }
        if (!checkParentChildPkg(parentPkg, levelMap[parentPkg], subPkg, levelMap[subPkg])) {
            checkFlag = false
        }
    }
    return checkFlag
}

func getParentPkg(subPkg: String): String {
    let pos = subPkg.lastIndexOf(".").getOrThrow()
    return subPkg[0..pos]
}

func checkParentChildPkg(parentPkg: String, parentLevel: String, subPkg: String, subLevel: String): Bool {
    let leverErr: Bool = (parentLevel == "protected" && subLevel == "public") ||
        (parentLevel == "internal" && subLevel != "internal")

    if (leverErr) {
        eprintln(tr("Error: the access level of child package can't be higher than that of parent package",
            "错误：子包的访问级别不能高于父包"))
        eprintln(tr("    parent package '${parentPkg}' access level: '${parentLevel}'",
            "    父包 '${parentPkg}' 的访问级别：'${parentLevel}'"))
        eprintln(tr("    child package '${subPkg}' access level: '${subLevel}'", "    子包 '${subPkg}' 的访问级别：'${subLevel}'"))
        return false
    }

    return true
}

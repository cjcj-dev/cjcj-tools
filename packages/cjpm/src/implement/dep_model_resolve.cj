// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.fs.*

import cjpm.config.*
import cjpm.util.*

extend DepModel {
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
                // Transitive users resolve replacements relative to the declaring module.
                if (let Some(relative) <- replaceModule.path && Path(relative).isRelative()) {
                    replaceModule.path = getPath(this.globalConfig.rootPath, relative)
                }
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
            // verify that `requires` block that added this module is compatible with its metadata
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
            if (let Some(existing) <- depAnalysisEngine.finalDepMap.get(tomlInfo.pkg.name)) {
                let (isAlternative, errInfo) = existing.sourceInfo.isAlternative(curDepInfo)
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
            let None <- locked.source && let Some(version) <- locked.version && version != finalVersion) {
            eprintln(tr("Warning: locked version '${version}' of module '${finalDep.name}' " +
                "caused conflictions during dependency-analysis, use version '${finalVersion}' instead",
                "警告：模块 '${finalDep.name}' 的锁定版本 '${version}' 在依赖分析时产生冲突，改用版本 '${finalVersion}'"))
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
        // Only the root may reuse the parsed document. Dependencies load their own manifests.
        var tomlInfo = match ((requires, rootTomlDocument)) {
            case (None, Some(document)) where getCanonicalPath(path) == document.canonicalModulePath =>
                document.toTomlInfo() ?? return None
            case _ => loadModuleFile(path) ?? return None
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
                if (let Some(replacement) <- replaceMap.get(name)) {
                    finalDepInfo = replacement
                    if (let Some(_) <- finalDepInfo.version) {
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
                if (let Some(_) <- finalDepInfo.version) {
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

    func checkGitLocalDep(name: String, curInfo: DepInfo, newInfo: DepInfo): Bool {
        if (!curInfo.isGitDep()) { return false }
        let path = newInfo.path ?? return false
        let current = depAnalysisEngine.finalDepMap.get(name) ?? return false
        current.sourcePath == path
    }
}

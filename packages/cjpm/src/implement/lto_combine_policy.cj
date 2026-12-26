// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import cjpm.util.tr
import cjpm.config.*

// LTO/combine validation and user-facing messages, grouped by build pipeline phase:
//   1. dep-resolve  — checkProjectCombineAtDepResolve
//   2. dep-model    — validateSuperPkgEntries
//   3. build-config — configureLtoAndCombineBuild, validateProjectCombineRootDependency
//
// State mutation lives in lto_combine_state.cj; platform checks in lto_combine_capabilities.cj.

private func combineAllDepsField(rootName: String): String {
    "'package.package-configuration.${rootName}.combine-all-deps = true'"
}

// Whether LTO is enabled for the current build (root module or workspace members).
func isBuildLtoConfigured(dm: DepModel): Bool {
    if (!COMMON_INFO.inWorkspace) {
        let rootName = dm.globalConfig.rootName
        if (!dm.depAnalysisEngine.finalDepMap.contains(rootName)) {
            return false
        }
        return isLtoConfiguredInToml(dm.depAnalysisEngine.finalDepMap[rootName].tomlInfo)
    }
    for (memberPath in COMMON_INFO.currentMembers) {
        let canonicalMemberPath = getCanonicalPath(memberPath)
        for ((_, finalDep) in dm.depAnalysisEngine.finalDepMap) {
            if (getCanonicalPath(finalDep.tomlInfo.pkg.path) == canonicalMemberPath &&
                isLtoConfiguredInToml(finalDep.tomlInfo)) {
                return true
            }
        }
    }
    false
}

// Prefer struct lto.level over deprecated string profile.build.lto.
func resolveLtoLevelFromToml(tomlInfo: TomlInfo): String {
    if (!tomlInfo.profile.build.lto.level.isEmpty()) {
        tomlInfo.profile.build.lto.level
    } else {
        tomlInfo.profile.build.ltoValue
    }
}

// Dep-resolve phase: validate and set isProjectCombine on globalConfig.
func checkProjectCombineAtDepResolve(globalConfig: GlobalConfig, tomlInfo: TomlInfo): Bool {
    if (!tomlInfo.pkg.packageConfiguration.contains(globalConfig.rootName) ||
        !tomlInfo.pkg.packageConfiguration[globalConfig.rootName].combineAllDeps) {
        return true
    }
    if (tomlInfo.profile.build.combined.isEmpty()) {
        eprintln(tr("Error: field ${combineAllDepsField(globalConfig.rootName)} " +
            "is invalid when field 'profile.build.combined' is empty",
            "错误：'profile.build.combined' 字段为空时，字段 ${combineAllDepsField(globalConfig.rootName)} 无效"))
        return false
    }
    if (globalConfig.isForScript) {
        println(tr("Warning: module '${tomlInfo.pkg.name}' will not be compiled as " +
            "combine-all-deps module when depended by build.cj",
            "警告：模块 '${tomlInfo.pkg.name}' 被 build.cj 依赖时不会编译为 combine-all-deps 模块"))
    } else if (globalConfig.isTest) {
        println(tr("Warning: module '${tomlInfo.pkg.name}' will not be compiled as " +
            "combine-all-deps module for test",
            "警告：测试时模块 '${tomlInfo.pkg.name}' 不会编译为 combine-all-deps 模块"))
    } else {
        globalConfig.isProjectCombine = true
    }
    true
}

// Build-config phase: apply LTO settings and validate lto-combine prerequisites.
func configureLtoAndCombineBuild(buildConfig: BuildConfig, tomlInfo: TomlInfo): Bool {
    let rootName = buildConfig.globalConfig.rootName
    if (buildConfig.globalConfig.isProjectCombine &&
        buildConfig.packageList.isMacro(rootName)) {
        eprintln(tr("Error: field ${combineAllDepsField(rootName)} " +
            "is not support for macro root package '${rootName}'",
            "错误：宏根包 '${rootName}' 不支持字段 ${combineAllDepsField(rootName)}"))
        return false
    }

    if (!isLtoConfiguredInToml(tomlInfo) && tomlInfo.profile.build.lto.keepPkgVisibility.isSome()) {
        eprintln(tr("Error: field 'keep-pkg-visibility' of '[profile.build.lto]' is not supported when lto is disabled",
            "错误：未启用 LTO 时，不支持 '[profile.build.lto]' 的 'keep-pkg-visibility' 字段"))
        return false
    }

    if (isLtoConfiguredInToml(tomlInfo)) {
        if (isWasmCrossCompile()) {
            eprintln(wasmUnsupportedFeatureMessage("field 'profile.build.lto' (LTO)"))
            return false
        }
        buildConfig.isLto = supportLtoForCurrentTarget()
        if (!buildConfig.isLto) {
            println(tr("Warning: configuration failed, field 'profile.build.lto' " +
                "settings only support compilation for ${LTO_SUPPORTED_PLATFORMS}",
                "警告：配置失败，'profile.build.lto' 字段的设置仅支持以下平台的编译：${LTO_SUPPORTED_PLATFORMS}"))
        }
        if (!tomlInfo.profile.build.ltoValue.isEmpty()) {
            println(tr("Warning: The string-type 'lto' under 'profile.build' will be deprecated. " +
                "Please use the struct-type 'lto' to enable LTO functionality. For details, refer to the user guide.",
                "警告：'profile.build' 下字符串类型的 'lto' 即将废弃，请使用结构体类型的 'lto' 启用 LTO 功能。详情请参阅用户指南。"))
        }
        buildConfig.ltoValue = resolveLtoLevelFromToml(tomlInfo)
        buildConfig.keepPkgVisibility = tomlInfo.profile.build.lto.keepPkgVisibility
        if (let Some(keepPkgs) <- buildConfig.keepPkgVisibility) {
            for (fullName in keepPkgs) {
                if (!keepPkgVisibilityNameCheck(fullName)) {
                    return false
                }
            }
        }
    }

    if (supportLtoForCurrentTarget() && buildConfig.globalConfig.isProjectCombine &&
        buildConfig.ltoValue.isEmpty()) {
        eprintln(tr("Error: field ${combineAllDepsField(rootName)} " +
            "is invalid when field 'profile.build.lto' is empty",
            "错误：'profile.build.lto' 字段为空时，字段 ${combineAllDepsField(rootName)} 无效"))
        return false
    } else if (!supportLtoForCurrentTarget() && buildConfig.globalConfig.isProjectCombine) {
        eprintln(tr("Error: field ${combineAllDepsField(rootName)} " +
            "only supports compilation to ${LTO_SUPPORTED_PLATFORMS}",
            "错误：字段 ${combineAllDepsField(rootName)} 仅支持编译到 ${LTO_SUPPORTED_PLATFORMS}"))
        return false
    }

    if (isIosTarget(getCompileTarget()) && !buildConfig.globalConfig.isProjectCombine &&
        !tomlInfo.profile.build.combined.isEmpty() && !buildConfig.isLto) {
        reportIosCombinedRequiresLto()
        return false
    }
    true
}

// Build-config phase: root package must not be depended on when combine-all-deps is enabled.
func validateProjectCombineRootDependency(buildConfig: BuildConfig, depPkgName: String,
    depRequires: HashSet<String>): Bool {
    if (!buildConfig.globalConfig.isProjectCombine) {
        return true
    }
    let rootName = buildConfig.globalConfig.rootName
    if (depRequires.contains(rootName)) {
        eprintln(tr("Error: root package '${rootName}' is depended by package ${depPkgName}, " +
            "it cannot be depended by any package when field 'combine-all-deps = true' is valid",
            "错误：根包 '${rootName}' 被包 ${depPkgName} 依赖；'combine-all-deps = true' 生效时，根包不能被任何包依赖"))
        return false
    }
    true
}

func validateIosLtoCombineRootOutputType(superPkgName: String, outputType: OutputType,
    configFilePath: String, isProjectCombine: Bool): Bool {
    // iOS lto-combine root must be static; linked as native staticlib in Xcode later.
    if (outputType == Static) {
        return true
    }
    if (isProjectCombine) {
        eprintln(tr("Error: output-type of combined root package '${superPkgName}' in " +
            "${configFilePath} is not 'static' for iOS " +
            "when field 'combine-all-deps = true' is valid",
            "错误：'combine-all-deps = true' 生效时，${configFilePath} 中合并根包 '${superPkgName}' 的 output-type 在 iOS 上必须为 'static'"))
    } else {
        eprintln(tr("Error: output-type of combined root package '${superPkgName}' in " +
            "${configFilePath} is not 'static' for iOS " +
            "when field 'profile.build.combined' is valid with LTO enabled",
            "错误：启用 LTO 且 'profile.build.combined' 生效时，${configFilePath} 中合并根包 '${superPkgName}' 的 output-type 在 iOS 上必须为 'static'"))
    }
    false
}

func validateIosProjectCombineRootOutputType(superPkgName: String, outputType: OutputType,
    configFilePath: String): Bool {
    validateIosLtoCombineRootOutputType(superPkgName, outputType, configFilePath, true)
}

func validateCombinedRootHasSource(superPkgName: String): Bool {
    eprintln(tr("Error: field 'profile.build.combined' is not supported for root package '${superPkgName}' " +
        "which contain no source code for compilation",
        "错误：根包 '${superPkgName}' 没有可编译的源码，不支持 'profile.build.combined' 字段"))
    false
}

func warnCombinedMacroRoot(superPkgName: String): Unit {
    println(tr("Warning: field 'profile.build.combined' is not supported for macro root package '${superPkgName}'",
        "警告：宏根包 '${superPkgName}' 不支持 'profile.build.combined' 字段"))
}

func warnCombinedPlatformUnsupported(superPkgName: String): Unit {
    println(tr("Warning: field 'profile.build.combined' only supports '${MODULE_COMBINE_SUPPORTED_PLATFORMS}', " +
        "so output targeted for module '${superPkgName}' will not be combined",
        "警告：'profile.build.combined' 字段仅支持 '${MODULE_COMBINE_SUPPORTED_PLATFORMS}'，模块 '${superPkgName}' 的输出不会合并"))
}

func warnCombinedRootOutputTypeNotDynamic(superPkgName: String, configFilePath: String): Unit {
    println(tr("Warning: output-type of combined root package '${superPkgName}' in " +
        "${configFilePath} is not 'dynamic', " +
        "final output will be dynamic library",
        "警告：${configFilePath} 中合并根包 '${superPkgName}' 的 output-type 不是 'dynamic'，最终输出将为动态库"))
}

func isValidCombinedEntry(dm: DepModel, pkgName: String): Bool {
    if (!dm.packageDepMap.contains(pkgName)) {
        return false
    }
    if (dm.packageDepMap[pkgName].isMacroPackage) {
        return false
    }
    let hasLto = isBuildLtoConfigured(dm)
    if (!supportModuleCombineForCurrentTarget(hasLto)) {
        return false
    }
    true
}

func reportInvalidCombinedEntry(dm: DepModel, pkgName: String): Unit {
    if (!dm.packageDepMap.contains(pkgName)) {
        eprintln(tr("Error: field 'profile.build.combined' is not supported for root package '${pkgName}' " +
            "which contain no source code for compilation",
            "错误：根包 '${pkgName}' 没有可编译的源码，不支持 'profile.build.combined' 字段"))
        return
    }
    if (dm.packageDepMap[pkgName].isMacroPackage) {
        eprintln(tr("Error: field 'profile.build.combined' is not supported for macro root package '${pkgName}'",
            "错误：宏根包 '${pkgName}' 不支持 'profile.build.combined' 字段"))
        return
    }
    let hasLto = isBuildLtoConfigured(dm)
    if (isIosTarget(getCompileTarget()) && !hasLto) {
        reportIosCombinedRequiresLto()
        return
    }
    if (!supportModuleCombineForCurrentTarget(hasLto)) {
        eprintln(tr("Error: field 'profile.build.combined' only supports '${MODULE_COMBINE_SUPPORTED_PLATFORMS}', " +
            "so output targeted for module '${pkgName}' cannot be combined",
            "错误：'profile.build.combined' 字段仅支持 '${MODULE_COMBINE_SUPPORTED_PLATFORMS}'，模块 '${pkgName}' 的输出无法合并"))
        return
    }
}

func isCombinedEntryConfigured(dm: DepModel): Bool {
    if (!COMMON_INFO.inWorkspace) {
        return dm.rootConfiguredCombined
    }
    if (COMMON_INFO.currentMembers.isEmpty()) {
        return false
    }
    for (memberPath in COMMON_INFO.currentMembers) {
        if (!dm.combinedConfiguredMembers.contains(getCanonicalPath(memberPath))) {
            return false
        }
    }
    true
}

func validateCombinedEntry(dm: DepModel): Bool {
    if (!COMMON_INFO.inWorkspace) {
        let rootName = dm.globalConfig.rootName
        if (isValidCombinedEntry(dm, rootName)) {
            return true
        }
        reportInvalidCombinedEntry(dm, rootName)
        return false
    }

    var entryValid = true
    for (memberPath in COMMON_INFO.currentMembers) {
        let canonicalMemberPath = getCanonicalPath(memberPath)
        for ((moduleName, finalDep) in dm.depAnalysisEngine.finalDepMap) {
            if (getCanonicalPath(finalDep.tomlInfo.pkg.path) == canonicalMemberPath &&
                !isValidCombinedEntry(dm, moduleName)) {
                reportInvalidCombinedEntry(dm, moduleName)
                entryValid = false
            }
        }
    }
    entryValid
}

func shouldSkipModuleCombineOnPlatform(compileTarget: String, isProjectCombine: Bool, hasLto: Bool): Bool {
    !supportModuleCombine(compileTarget, isProjectCombine, hasLto)
}

// Returns modules that should be removed from superPkgMap (macro root or unsupported platform).
func validateSuperPkgEntries(dm: DepModel, isProjectCombine: Bool, compileTarget: String,
    configFilePath: String): (Bool, HashSet<String>) {
    let notSupportSet = HashSet<String>()
    var superPkgInValidFlag = false
    let hasLto = isBuildLtoConfigured(dm)
    if (!dm.superPkgMap.isEmpty() && isIosTarget(compileTarget) && !isProjectCombine && !hasLto) {
        reportIosCombinedRequiresLto()
        return (false, notSupportSet)
    }
    for ((superPkgName, _) in dm.superPkgMap) {
        if (isIosTarget(compileTarget) && dm.packageDepMap.contains(superPkgName) &&
            !validateIosLtoCombineRootOutputType(superPkgName, dm.packageDepMap[superPkgName].outputType,
                configFilePath, isProjectCombine)) {
            superPkgInValidFlag = true
            continue
        }
        if (!dm.packageDepMap.contains(superPkgName)) {
            superPkgInValidFlag = true
            validateCombinedRootHasSource(superPkgName)
            continue
        }
        if (dm.packageDepMap[superPkgName].isMacroPackage) {
            warnCombinedMacroRoot(superPkgName)
            notSupportSet.add(superPkgName)
            continue
        }
        if (shouldSkipModuleCombineOnPlatform(compileTarget, isProjectCombine, hasLto)) {
            warnCombinedPlatformUnsupported(superPkgName)
            notSupportSet.add(superPkgName)
            continue
        }
    }
    (!superPkgInValidFlag, notSupportSet)
}

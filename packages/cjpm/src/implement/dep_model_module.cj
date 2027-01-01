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
    func moduleCheck(path: String, tomlInfo: TomlInfo): BuildCheckResult {
        if (!globalConfig.isSkipScript && globalConfig.resolveType != RESOLVE_CHECK &&
            (path != globalConfig.modulePath || COMMON_INFO.inWorkspace)) {
            let scriptDir = globalConfig.scriptDir
            if (fileExists(findBuildScript(tomlInfo, path)) && !directoryExists(scriptDir) &&
                !createDirectory(scriptDir)) {
                return FAILED_BUILD_CHECK_RESULT
            }
            let scriptConfig = makeScriptConfigByToml(scriptDir, path, tomlInfo, globalConfig.isDebug,
                globalConfig.isVerbose, globalConfig.isCross) ?? return FAILED_BUILD_CHECK_RESULT
            setBuildScriptOutDir(scriptConfig, globalConfig.targetDir)
            if (!runScript(scriptConfig, Pre, globalConfig.resolveType)) {
                return FAILED_BUILD_CHECK_RESULT
            }
            globalConfig.scriptList.add(scriptConfig)
        }

        if (!verifyModuleConfigPost(tomlInfo, path, isTest: globalConfig.isTest, isDebug: globalConfig.isDebug)) {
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

        let target = targetConfigMap.get(crossCompileTarget) ?? return true
        let allTargetMacros = target.commonTargetInfo.allTargetMacros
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

        let someTargetMacros = target.commonTargetInfo.someTargetMacros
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

    func collectJsonInformation(tomlInfo: TomlInfo): ArrayList<String> {
        let jsonData = ArrayList<String>()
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
        for (dependencies in [binDepMap, crossBinDepMap]) {
            let deps = dependencies.get(tomlInfo.pkg.name) ?? continue
            for (fullName in deps.packageRequiresSort) {
                let dependency = deps.packageRequires[fullName]
                jsonData.add(dependency.libPath)
                jsonData.add(dependency.libName)
            }
        }
        return jsonData
    }
}

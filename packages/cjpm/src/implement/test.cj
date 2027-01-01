// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.fs.*
import cjpm.util.tr
import cjpm.config.*
import cjpm.util.PackageFqName

// Command test implement.
public func doTest(unparseArgs: Array<String>, testConfig: TestConfig): Bool {
    if (testConfig.skipBuild && testConfig.noRun) {
        eprintln(tr("Warning: cjpm doesn't do ${testConfig.origCommand} in current mode",
            "警告：当前模式下 cjpm 不执行 ${testConfig.origCommand}"))
        return true
    }

    let (packagesToTest, packagePathsToTest, checkFlag) = testArgsCheck(unparseArgs, testConfig)

    if (!checkFlag) {
        return false
    }

    let tomlInfo: TomlInfo = loadModuleFile(DIR_CURRENT) ?? return false

    testConfig.packagesToTest = packagesToTest
    testConfig.packagePathsToTest = packagePathsToTest

    if (!testConfig.isModuleTest && !testConfig.testModule.isEmpty()) {
        eprintln(tr("Error: single package unittest option conflicts with module test by '--module'",
            "错误：单包单元测试选项与 '--module' 指定的模块测试冲突"))
        return false
    }

    if (!replaceEnvforTargetDir(tomlInfo, Path(DIR_CURRENT).join(CONFIG_FILE_NAME).toString())) {
        return false
    }
    var configFileDir: String
    if (tomlInfo.isPkgConfig) {
        configFileDir = tomlInfo.pkg.targetDir
    } else {
        configFileDir = tomlInfo.workspace.targetDir
    }
    testConfig.globalConfig.targetDir = getOriginTargetDirectory(testConfig.globalConfig.targetDir, DIR_CURRENT,
        testConfig.targetDir, configFileDir, true) ?? return false
    testConfig.originTargetPath = testConfig.globalConfig.targetDir

    var targetName: String = targetConfigName
    if (testConfig.isCrossCompile) {
        targetName = crossCompileTarget
    }
    if (testConfig.isCrossCompile && isWasmCrossCompile()) {
        testConfig.originTargetPath = Path(testConfig.originTargetPath).join(targetName).toString()
        let unittestCjo = wasmStdModulePath(targetName, "std.unittest") ?? ""
        if (unittestCjo.isEmpty() || !fileExists(unittestCjo)) {
            let profile = if (isWasmJsTarget(targetName) || isWasmComponentTarget(targetName)) { targetName } else { "wasm32-wasi" }
            eprintln(tr("Error: running unit tests or benchmarks needs std.unittest built for ${profile}, " +
                "which this SDK does not provide (missing ${unittestCjo})",
                "错误：运行单元测试或基准测试需要为 ${profile} 构建的 std.unittest，但此 SDK 未提供（缺少 ${unittestCjo}）"))
            return false
        }
    }
    if (!tomlInfo.replaceTargetConfig(DIR_CURRENT, targetName, testConfig.isDebug, true)) {
        return false
    }

    if (!replaceEnvforScriptDir(tomlInfo, Path(DIR_CURRENT))) {
        return false
    }
    let configScriptFileDir = getScriptDirValue(tomlInfo)
    testConfig.globalConfig.scriptDir = getScriptDirectory(testConfig.globalConfig.scriptDir,
        testConfig.globalConfig.rootPath, configScriptFileDir, true) ?? return false

    var scriptConfig: ScriptConfig = ScriptConfig()
    if (!testConfig.globalConfig.isSkipScript) {
        scriptConfig = makeScriptConfigByToml(testConfig.globalConfig.scriptDir, testConfig.globalConfig.rootPath,
            tomlInfo, testConfig.isDebug, testConfig.isVerbose, testConfig.isCrossCompile) ?? return false
        setBuildScriptOutDir(scriptConfig, testConfig.globalConfig.targetDir)
        if (!runScript(scriptConfig, Pre, testConfig.origCommand)) {
            return false
        }
    }

    if (testConfig.isBench) {
        testConfig.profile = tomlInfo.profile.bench
    } else {
        testConfig.profile = tomlInfo.profile.test
    }
    if (!verifyConfigForTest(tomlInfo, testConfig)) {
        return false
    }

    if (!checkForWorkspace(DIR_CURRENT, tomlInfo, testConfig.memberModule, isDebug: testConfig.isDebug, isTest: true)) {
        return false
    }
    if (COMMON_INFO.inWorkspace && !testConfig.isModuleTest && !testConfig.memberModule.isEmpty()) {
        eprintln(tr("Error: single package unittest option conflicts with -m/--member option",
            "错误：单包单元测试选项与 -m/--member 选项冲突"))
        return false
    }

    if (!verifyEnvConfig(testConfig.profile.envConfig, testConfig.origCommand,
        Path(DIR_CURRENT).join(CONFIG_FILE_NAME).toString())) {
        return false
    }
    testConfig.envConfig = testConfig.profile.envConfig

    testConfig.globalConfig.isVerbose = testConfig.isVerbose
    testConfig.globalConfig.isDebug = testConfig.isDebug
    testConfig.globalConfig.isTest = true
    testConfig.globalConfig.isCross = testConfig.isCrossCompile
    testConfig.globalConfig.resolveType = RESOLVE_TEST
    let (dm, flag, mockUsed) = resolve(testConfig.globalConfig)
    if (!flag) {
        return false
    }
    testConfig.packageDepMap = dm.packageDepMap

    if (testConfig.testModule.isEmpty() && dm.globalConfig.rootName != WORKSPACE_NAME) {
        testConfig.testModule = HashSet<String>(dm.globalConfig.rootName)
    } else if (!testConfig.testModule.isEmpty()) {
        for (testModuleName in testConfig.testModule) {
            if (!dm.depAnalysisEngine.finalDepMap.contains(testModuleName)) {
                eprintln(tr("Error: cannot find module '${testModuleName}' of option '--module'",
                    "错误：找不到选项 '--module' 指定的模块 '${testModuleName}'"))
                return false
            }
        }
    }
    testConfig.globalConfig.scriptList = dm.globalConfig.scriptList

    testConfig.reportFormat = testConfig.reportFormat ?? testConfig.profile.reportFormat
    testConfig.reportPath = testConfig.reportPath ?? testConfig.profile.reportPath

    testConfig.isProgressReportDisabled ||= testConfig.profile.isProgressReportDisabled
    testConfig.isProgressReportBrief ||= testConfig.profile.isProgressReportBrief
    testConfig.progressReportEntriesLimit = testConfig.progressReportEntriesLimit ?? testConfig.profile.progressReportEntriesLimit

    if (let Some(limit) <- testConfig.progressReportEntriesLimit && limit < 0) {
        eprintln(tr("Error: illegal format of option '--progress-entries-limit'. " +
            "Expected positive integer or 0 to disable the limit (default), but got: '${limit}'",
            "错误：选项 '--progress-entries-limit' 的格式不合法。应为正整数，或用 0 取消限制（默认），实际为：'${limit}'"))
        return false
    }

    testConfig.mock = match (testConfig.profile.mock) {
        case Some(mock) => mock // explicit mock compilation option is preferred
        case None where testConfig.isBench => MockSupport.RuntimeError
        case None where mockUsed => MockSupport.On
        case None => MockSupport.Off
    }

    if (!execPreTestArgs(testConfig)) {
        return false
    }

    return startTest(testConfig, scriptConfig)
}

func startTest(testConfig: TestConfig, scriptConfig: ScriptConfig): Bool {
    let historyFile = Path(testConfig.originTargetPath).join(HISTORY_FILE_NAME).toString()
    if (!fileExists(historyFile)) {
        eprintln(tr("Error: load file '${historyFile}' failed", "错误：加载文件 '${historyFile}' 失败"))
        if (testConfig.skipBuild) {
            eprintln(tr("Error: failed to show unittest result, please generate it with '--no-run' option first",
                "错误：无法显示单元测试结果，请先使用 '--no-run' 选项生成"))
        }
        return false
    }
    let resolve: ModuleResolve = if (let Some(res) <- loadHistoryFile(historyFile)) {
        res
    } else {
        return false
    }

    (testConfig.globalConfig.targetDir, testConfig.globalConfig.nativeDir) = setFinalTargetDirectory(
        testConfig.globalConfig, testConfig.isCrossCompile, testConfig.isDebug, testConfig.mock == MockSupport.On)
    let (ldPath, cLibLinkMap, crossCLibLinkMap, cjPathList) = configureModuleResolveData(
        testConfig.globalConfig.targetDir, testConfig.globalConfig.nativeDir, resolve)
    testConfig.globalConfig.cLibLinkMap = cLibLinkMap.clone()
    testConfig.globalConfig.crossCLibLinkMap = crossCLibLinkMap.clone()
    testConfig.globalConfig.ldPath.add(all: ldPath)
    if (testConfig.isCrossCompile && isWasmCrossCompile()) {
        testConfig.globalConfig.cjPathList = wasmGuestImportPaths(testConfig.globalConfig.targetDir,
            testConfig.globalConfig.nativeDir, resolve.resolves, resolve.binDeps, resolve.crossBinDeps)
    } else {
        testConfig.globalConfig.cjPathList.add(all: cjPathList)
    }

    let (testPkgsMap, linkMap) = prepareTest(resolve, testConfig)

    if (!parallelTest(testConfig, testPkgsMap, linkMap)) {
        return false
    }

    if (testConfig.globalConfig.isSkipScript) {
        return true
    }

    if (!runMultiScriptPost(testConfig.globalConfig)) {
        return false
    }

    return runScript(scriptConfig, Post, testConfig.origCommand)
}

// Get all the information in preparation for unittest.
func prepareTest(res: ModuleResolve, testConfig: TestConfig): (HashMap<PackageFqName, PkgDescTest>, HashMap<PackageFqName, Array<String>>) {
    let testPkgsMap = HashMap<PackageFqName, PkgDescTest>()
    let dependencies = getDependencyMap(res, testConfig)
    var testModuleNames: HashSet<String> = HashSet<String>(testConfig.testModule)
    if (COMMON_INFO.inWorkspace && testConfig.isModuleTest && testModuleNames.isEmpty()) {
        testModuleNames = appendModulesForWorkspace(res)
    }

    for (r in res.resolves where !r.isMacroPackage) {
        let fqname = PackageFqName(r.fullName)
        let selected = if (testConfig.isModuleTest) {
            (COMMON_INFO.inWorkspace && testModuleNames.contains(r.rootPkgName)) ||
                testConfig.testModule.contains(r.rootPkgName)
        } else if (state.isExperimental) {
            testConfig.packagesToTest.contains(fqname)
        } else {
            testConfig.packagePathsToTest.contains(r.packagePath.allPaths[0].toString())
        }
        if (selected) {
            testPkgsMap[fqname] = PkgDescTest(
                fqname,
                r.packagePath,
                r.modulePath,
                r.wasmJsAssets,
                dependencies.get(r.fullName) ?? HashSet<String>(),
                r.hasTestFiles,
                r.hasProdFiles,
                r.hasTestsInProdFiles
            )
        }
    }

    return (testPkgsMap, getTestLinkMap(testConfig, res, testPkgsMap.values()))
}

func appendModulesForWorkspace(res: ModuleResolve): HashSet<String> {
    let testModuleNames = HashSet<String>()
    if (!COMMON_INFO.memberModule.isEmpty()) { // for the single module
        for (r in res.resolves) {
            if (COMMON_INFO.memberModule == getCanonicalPath(r.modulePath)) {
                testModuleNames.add(r.rootPkgName)
                break
            }
        }
    } else { // for all workspace modules
        for (r in res.resolves) {
            if (testModuleNames.contains(r.rootPkgName)) {
                continue
            }
            if (COMMON_INFO.testMembers.contains(getCanonicalPath(r.modulePath))) {
                testModuleNames.add(r.rootPkgName)
            }
        }
    }
    return testModuleNames
}

// Generate the required static library files in parallel, then execute the test command.
func parallelTest(testConfig: TestConfig, testPkgsMap: HashMap<PackageFqName, PkgDescTest>,
    linkMap: HashMap<PackageFqName, Array<String>>): Bool {
    if (!testConfig.isModuleTest) {
        for (pkgFqName in testConfig.packagesToTest) {
            if (!testPkgsMap.contains(pkgFqName)) {
                eprintln(tr("Warning: unknown package `${pkgFqName}`, it will be ignored",
                    "警告：未知的包 `${pkgFqName}`，将被忽略"))
            }
        }
    }

    backupGcnoData(testConfig.isCov, BUILD_GCNO_OUTPUT)

    if (!compileAllTests(linkMap, testPkgsMap, testConfig)) {
        return false
    }

    backupGcnoData(testConfig.isCov, TEST_GCNO_OUTPUT)

    if (!execAllTests(testPkgsMap, testConfig)) {
        return false
    }

    // A skipped build ran existing binaries, not the current source inputs.
    if (testConfig.skipBuild) {
        return true
    }
    return saveTestIncremental(testConfig, testPkgsMap)
}

func verifyConfigForTest(cfg: TomlInfo, testConfig: TestConfig): Bool {
    let configFilePath: String = Path(DIR_CURRENT).join(CONFIG_FILE_NAME).toString()
    if (!cfg.checkJsonEnvVars()) {
        return false
    }
    cfg.replaceJsonEnvVars()

    if (!safeCheck(cfg.pkg.targetDir, configFilePath)) {
        return false
    }

    if (!ltoValueCheck(testConfig.profile.ltoValue, configFilePath)) {
        return false
    }

    if (!testConfig.profile.ltoValue.isEmpty()) {
        if (isWasmCrossCompile()) {
            eprintln(wasmUnsupportedFeatureMessage("field 'profile.test.lto' (LTO)"))
            return false
        }
        testConfig.isLto = supportLtoForCurrentTarget()
        testConfig.ltoValue = testConfig.profile.ltoValue
    }

    if (!verifyTargetConfig(cfg.targetConfigMap, DIR_CURRENT, configFilePath, isTest: true, isDebug: testConfig.isDebug)) {
        return false
    }

    return combineDevDependencies(cfg)
}

public func combineDevDependencies(tomlInfo: TomlInfo): Bool {
    for ((devDepName, devDep) in tomlInfo.testDependencies) {
        if (tomlInfo.dependencies.contains(devDepName)) {
            var dep = tomlInfo.dependencies[devDepName]
            let (isAlternative, errInfo) = dep.isAlternative(devDep)
            if (!errInfo.isEmpty()) {
                eprintln(tr("Error: modules with name '${devDepName}' in dependency tree are conflicted, " +
                    "which is detected from test-dependencies. " +
                    "Please check test-dependencies config in ${Path(DIR_CURRENT).join(CONFIG_FILE_NAME).toString()}",
                    "错误：依赖树中名为 '${devDepName}' 的模块存在冲突（来自 test-dependencies）。请检查 ${Path(DIR_CURRENT).join(CONFIG_FILE_NAME).toString()} 中的 test-dependencies 配置"))
                eprintln(errInfo)
                return false
            }
            if (!isAlternative) {
                continue
            }
        }
        tomlInfo.dependencies.add(devDepName, devDep)
    }
    return true
}

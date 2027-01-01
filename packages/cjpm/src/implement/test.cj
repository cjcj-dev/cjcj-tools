// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.deriving.{Derive, DeriveExclude}
import std.collection.*
import std.sync.*
import std.fs.*
import std.env.getVariables
import stdx.encoding.json.*
import stdx.serialization.serialization.*
import cjpm.util.tr
import cjpm.config.*
import cjpm.util.{Result, PackageFqName, unorderedHash}

var dependencyMap: HashMap<String, HashSet<String>> = HashMap<String, HashSet<String>>()
@When[os == "Windows"]
const TEST_GCNO_FILE: String = "$test"
@When[os != "Windows"]
const TEST_GCNO_FILE: String = "\\$test"

class PkgTestInfo {
    PkgTestInfo(
        public let fqname: PackageFqName,
        public let packagePath: CJMPSource,
        public var linkOptions!: Array<String>,
        public let modulePath!: String,
        public let outLogFile!: String = "",
        public let errLogFile!: String = ""
    ) { }
}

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

    testConfig.isProgressReportDisabled = match (testConfig.isProgressReportDisabled) {
        case true => true
        case false => testConfig.profile.isProgressReportDisabled
    }

    testConfig.isProgressReportBrief = match (testConfig.isProgressReportBrief) {
        case true => true
        case false => testConfig.profile.isProgressReportBrief
    }

    testConfig.progressReportEntriesLimit = match (testConfig.progressReportEntriesLimit) {
        case Some(limit) => limit
        case None => testConfig.profile.progressReportEntriesLimit
    }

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

private enum TestArgKind {
    | Long(String)
    | Short(String)
    | PkgArg(PackageFqName)
    | DirArg(String)
    | Unknown(String)
}

// Parses non-flag argument of `cjpm test` and decides whether that's an explicit path, or package fully qualified name
private func deduceTestArgKind(s: String): TestArgKind {
    if (s.startsWith('--')) {
        Long(s[2..])
    } else if (s.startsWith('-')) {
        Short(s[1..])
    } else {
        if (state.isExperimental && !s.contains('/') && !s.contains('\\')) {
            PkgArg(PackageFqName(s))
        } else if (directoryExists(s)) {
            DirArg(s)
        } else {
            Unknown(s)
        }
    }
}

func testArgsCheck(unparseArgs: Array<String>, testConfig: TestConfig): (HashSet<PackageFqName>, HashSet<String>, Bool) {
    var checkFlag: Bool = true
    var packagesToTest = HashSet<PackageFqName>()
    var packagePathsToTest = HashSet<String>()

    if (unparseArgs.size == 0) {
        return (packagesToTest, packagePathsToTest, checkFlag)
    }

    for (val in unparseArgs) {
        if (val.trimAscii().isEmpty()) {
            eprintln(tr("Error: invalid path '${val}' for 'cjpm test'", "错误：'cjpm test' 的路径 '${val}' 无效"))
            checkFlag = false
            continue
        }
        match (deduceTestArgKind(val)) {
            case Long(option) =>
                if (!customizedOptionCheck(option, "")) {
                    checkFlag = false
                } else {
                    testConfig.customizedOption.add(option)
                }
            case Short(flag) =>
                eprintln(tr("Error: unknown command '${val}' for cjpm ${testConfig.origCommand}",
                    "错误：cjpm ${testConfig.origCommand} 不支持命令 '${val}'"))
                checkFlag = false
            case PkgArg(fqname) =>
                testConfig.isModuleTest = false
                packagesToTest.add(fqname)
            case DirArg(path) where state.isExperimental =>
                testConfig.isModuleTest = false
                let pname = scanDependency(Path(path))
                    .map { t => ": ${t.packageName}" }
                    .getOrDefault { => "" }
                eprintln(tr("Error: package arguments as directory paths are deprecated in experimental, please specify full-qualified name of the package instead${pname}",
                    "错误：实验模式下已废弃用目录路径指定包，请改用包的全限定名${pname}"))
                checkFlag = false
            case DirArg(path) where !state.isExperimental =>
                testConfig.isModuleTest = false
                packagePathsToTest.add(getCanonicalPath(path))
            case Unknown(path) =>
                eprintln(tr("Error: the path '${path}' does not exist", "错误：路径 '${path}' 不存在"))
                checkFlag = false
            case _ => () // Check exaustiveness, if planning to change
        }
    }
    return (packagesToTest, packagePathsToTest, checkFlag)
}

func execPreTestArgs(testConfig: TestConfig): Bool {
    if (testConfig.skipBuild) {
        return true
    }

    let buildConfig = BuildConfig()
    buildConfig.isIncremental = true
    buildConfig.isDebug = testConfig.isDebug
    buildConfig.memberModule = testConfig.memberModule
    buildConfig.isCrossCompile = testConfig.isCrossCompile
    buildConfig.wasmThreads = testConfig.wasmThreads
    buildConfig.isCov = testConfig.isCov
    buildConfig.isVerbose = testConfig.isVerbose
    buildConfig.customizedOption = testConfig.customizedOption
    buildConfig.targetDir = testConfig.targetDir
    buildConfig.globalConfig = GlobalConfig(testConfig.globalConfig)
    buildConfig.globalConfig.targetDir = TARGET
    buildConfig.globalConfig.resolveType = RESOLVE_BUILD
    buildConfig.requiredForTests = true

    if (testConfig.mock == MockSupport.On) {
        buildConfig.mockSupported = true
    }

    let targetDirectoryCache: String = testConfig.globalConfig.targetDir
    let commonInfoCache: CommonInfo = COMMON_INFO
    COMMON_INFO = CommonInfo()
    if (!doBuild(buildConfig)) {
        eprintln(tr("Error: please execute '${generateBuildCmd(testConfig)}' successfully first",
            "错误：请先成功执行 '${generateBuildCmd(testConfig)}'"))
        return false
    }
    for ((name, pkg) in buildConfig.resolveItemMap) {
        if (let Some(testPkg) <- testConfig.packageDepMap.get(name)) {
            testPkg.pluginArgs.add(all: pkg.pluginArgs)
            testPkg.pluginHashes.add(all: pkg.pluginHashes)
        }
    }
    testConfig.rebuildList = buildConfig.rebuildList
    testConfig.testPkgs = HashSet<String>(buildConfig.packageList.test)
    testConfig.globalConfig.targetDir = targetDirectoryCache
    testConfig.globalConfig.nativeDir = buildConfig.globalConfig.nativeDir
    testConfig.globalConfig.overrideCompileOption = buildConfig.globalConfig.overrideCompileOption
    testConfig.superPkgSubMap = buildConfig.superPkgSubMap

    COMMON_INFO = commonInfoCache
    return true
}

func generateBuildCmd(testConfig: TestConfig): String {
    var cmdList = ArrayList<String>()
    cmdList.add("${CJPM_TOOL} build -i")
    if (testConfig.isDebug) {
        cmdList.add("-g")
    }
    if (!testConfig.memberModule.isEmpty()) {
        cmdList.add("--member=\"${testConfig.memberModule}\"")
    }
    if (testConfig.isSpecifiedConcurrency) {
        cmdList.add("-j${maxParallelSize}")
    }
    if (testConfig.isCrossCompile) {
        cmdList.add("--target=${crossCompileTarget}")
    }
    if (testConfig.wasmThreads) {
        cmdList.add("--wasm-threads")
    }
    if (testConfig.mock == MockSupport.On) {
        cmdList.add("--mock")
    }
    if (testConfig.isCov) {
        cmdList.add("--coverage")
    }
    if (testConfig.customizedOption.size != 0) {
        for (option in testConfig.customizedOption) {
            cmdList.add("--${option}")
        }
    }
    if (!testConfig.targetDir.isEmpty()) {
        cmdList.add("--target-dir=${testConfig.targetDir}")
    }
    return String.join(cmdList.toArray(), delimiter: " ")
}

func collectCovData(isCov: Bool, pkgName: String): Bool {
    if (!isCov) {
        return true
    }

    var covOutput = Path(DIR_COV_OUTPUT).join(pkgName).toString()
    if (!createDirectory(covOutput)) {
        return false
    }

    if (directoryExists(BUILD_GCNO_OUTPUT) && !getFileList(BUILD_GCNO_OUTPUT).isEmpty()) {
        exec("${COPY_COMMAND} ${BUILD_GCNO_OUTPUT}${PATH_SPLIT_CHAR}* ${covOutput} ${REMOVE_OUTPUT}")
    }

    for (subFile in getFileList(TEST_GCNO_OUTPUT)) {
        let filePath = subFile.path.toString()
        if (filePath.endsWith("-${pkgName}$test.gcno")) {
            exec("${COPY_COMMAND} ${TEST_GCNO_OUTPUT}${PATH_SPLIT_CHAR}*-${pkgName}${TEST_GCNO_FILE}.gcno ${covOutput} ${REMOVE_OUTPUT}")
            break
        }
    }

    for (subFile in getFileList(DIR_CURRENT)) {
        let filePath = subFile.path.toString()
        if (filePath.endsWith(".gcda")) {
            exec("${MOVE_COMMAND} ${DIR_CURRENT}${PATH_SPLIT_CHAR}*-${pkgName}.gcda ${covOutput} ${REMOVE_OUTPUT}")
            exec("${MOVE_COMMAND} ${DIR_CURRENT}${PATH_SPLIT_CHAR}*-${pkgName}${TEST_GCNO_FILE}.gcda ${covOutput} ${REMOVE_OUTPUT}")
            break
        }
    }

    return true
}

// Get all the information in preparation for unittest.
func prepareTest(res: ModuleResolve, testConfig: TestConfig): (HashMap<PackageFqName, PkgDescTest>, HashMap<PackageFqName, Array<String>>) {
    // Record the packages that need to be tested, the format is ["pkgPath": PkgDescTest].
    var testPkgsMap = HashMap<PackageFqName, PkgDescTest>()
    // Record all dependency.
    dependencyMap = getDependencyMap(res, testConfig)
    // Record c libs.
    var cLibPathSet = HashSet<String>()

    // Recod test module names for workspace
    var testModuleNames: HashSet<String> = HashSet<String>(testConfig.testModule)
    if (COMMON_INFO.inWorkspace && testConfig.isModuleTest && testModuleNames.isEmpty()) {
        testModuleNames = appendModulesForWorkspace(res)
    }

    for (r in res.resolves) {
        if (testConfig.isCrossCompile) {
            for ((_, cLibPath) in r.crossCLibs) {
                cLibPathSet.add(cLibPath)
            }
        } else {
            for ((_, cLibPath) in r.cLibs) {
                cLibPathSet.add(cLibPath)
            }
        }

        if (r.isMacroPackage) {
            continue
        }
        // package will be added into testPkgsMap if one of following conditions is satisfied:
        // 1. in single-package test mode, and package is contained in input package list;
        // 2. in module test mode, and module of the package is in module list or in test-member of workspace

        let fqname = PackageFqName(r.fullName)
        let specifiedArgIsPresent = if (state.isExperimental) {
            !testConfig.isModuleTest && testConfig.packagesToTest.contains(fqname)
        } else {
            (!testConfig.isModuleTest && testConfig.packagePathsToTest.contains(r.packagePath.allPaths[0].toString()))
        }
        let testCheck: Bool = (testConfig.isModuleTest &&
            ((COMMON_INFO.inWorkspace && testModuleNames.contains(r.rootPkgName)) ||
            testConfig.testModule.contains(r.rootPkgName))) ||
            specifiedArgIsPresent

        if (testCheck) {
            testPkgsMap[fqname] = PkgDescTest(
                fqname,
                r.packagePath,
                r.modulePath,
                r.wasmJsAssets,
                r.hasTestFiles,
                r.hasProdFiles,
                r.hasTestsInProdFiles
            )
        }
    }

    return (testPkgsMap, getTestLinkMap(testConfig, res, testPkgsMap.values(), dependencyMap))
}

func getTestLinkMap(testConfig: TestConfig, res: ModuleResolve, testPkgsMap: Collection<PkgDescTest>,
    dependencyMap: HashMap<String, HashSet<String>>): HashMap<PackageFqName, Array<String>> {
    let linkMap = HashMap<PackageFqName, Array<String>>()
    for (pkgDesc in testPkgsMap) {
        let requires = if (dependencyMap.contains(pkgDesc.fqname.value)) {
            dependencyMap[pkgDesc.fqname.value]
        } else { HashSet<String>() }
        linkMap[pkgDesc.fqname] = getLinkList(res, pkgDesc.fqname.value, requires, testConfig).toArray()
    }
    return linkMap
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

func appendLinkOption(option: String): Array<String> {
    if (!option.isEmpty()) {
        return ["--link-options", option]
    }
    return []
}

// A test binary links for one platform, just like a regular compile task.
func appendBinOptionForTest(binDeps: HashMap<String, BinDeps>, requires: HashSet<String>,
    isLto: Bool): ArrayList<String> {
    let binOptions = ArrayList<String>()
    for ((_, eachModuleDepMap) in binDeps) {
        for (depName in eachModuleDepMap.packageRequiresSort) {
            if (!requires.contains(depName)) {
                continue
            }
            let info = eachModuleDepMap.packageRequires[depName]
            if (info.isMacroPackage) {
                continue
            }
            binOptions.add(all: linkPackage(info.libName, info.libPath, isLto), at: 0)
        }
    }
    return binOptions
}

func getLinkList(res: ModuleResolve, fullName: String, requires: HashSet<String>,
    testConfig: TestConfig): ArrayList<String> {
    let cLibNameList = HashSet<String>()
    let ownOptions = ArrayList<String>()

    let binDeps = selectBinDepMap(testConfig.isCrossCompile, res.binDeps, res.crossBinDeps)
    let pkgOptions = appendBinOptionForTest(binDeps, requires, testConfig.isLto)

    for (r in res.resolves) {
        if (!requires.contains(r.fullName) && r.fullName != fullName) {
            continue
        }
        if (r.isMacroPackage) {
            continue
        }
        cLibNameList.add(r.rootPkgName)
        if (r.fullName == fullName) {
            ownOptions.add(all: getTestConditionOption(testConfig.customizedOption, r.customizedOption))
            if (!r.compileOption.isEmpty()) {
                ownOptions.add(all: extractOptionByString(r.compileOption))
            }
            if (!testConfig.globalConfig.overrideCompileOption.isEmpty()) {
                ownOptions.add(all: extractOptionByString(testConfig.globalConfig.overrideCompileOption))
            }
            ownOptions.add(all: extractOptionByString(testConfig.profile.compileOption))
            ownOptions.add(all: appendLinkOption(r.linkOption))
            let modulePath = getCanonicalPath(r.modulePath)
            ownOptions.add(all: buildScriptRegistry.compileArgs(modulePath))
            ownOptions.add(all: buildScriptRegistry.linkArgs(modulePath, getCompileTarget()))
            if (testConfig.isCrossCompile && isWasmJsTarget(crossCompileTarget)) {
                appendWasmJsAssetArgs(ownOptions, r.wasmJsAssets)
            }
            break
        }
        if (r.isPureTestPkg()) {
            continue
        }
        let libPath = Path(testConfig.globalConfig.targetDir).join(swapOrgName(r.rootPkgName)).toString()
        pkgOptions.add(all: linkPackage(r.fullName, libPath, testConfig.isLto), at: 0)
    }

    let validCommand = wrapLinkAsNeeded(pkgOptions, getCompileTarget())
    validCommand.add(all: ownOptions)
    for (k in cLibNameList) {
        if (testConfig.globalConfig.cLibLinkMap.contains(k)) {
            validCommand.add(all: testConfig.globalConfig.cLibLinkMap[k])
        }
    }

    let reduced = ArrayList<String>()

    var index: Int64 = 0
    let libPathSet = HashSet<String>()
    // Cleanup to remove redundant LIBRARY_PATH locations
    while (index < validCommand.size) {
        if (validCommand[index] == "-L") {
            if (!libPathSet.contains(validCommand[index + 1])) {
                reduced.add(validCommand[index])
                reduced.add(validCommand[index + 1])
                libPathSet.add(validCommand[index + 1])
            }
            index += 2
        } else {
            reduced.add(validCommand[index])
            index += 1
        }
    }
    if (let Some(pkg) <- testConfig.packageDepMap.get(fullName)) {
        reduced.add(all: pkg.pluginArgs)
    }
    return reduced
}

func getTestConditionOption(cmdOption: HashSet<String>, conditionMap: HashMap<String, String>): Array<String> {
    cmdOption.iterator()
        .filterMap { k: String => conditionMap.get(k) }
        .flatMap { k: String => extractOptionByString(k).iterator() }|>
        collectArray
}

// Dependency analysis
func getDependencyMap(res: ModuleResolve, testConfig: TestConfig): HashMap<String, HashSet<String>> {
    let requiresMap = HashMap<String, HashSet<String>>()
    for (r in res.resolves) {
        requiresMap[r.fullName] = r.requires
    }
    for ((_, deps) in res.binDeps) {
        for ((fullName, info) in deps.packageRequires) {
            if (requiresMap.contains(fullName)) {
                continue
            }
            requiresMap[fullName] = info.requires
        }
    }
    for ((_, deps) in res.crossBinDeps) {
        for ((fullName, info) in deps.packageRequires) {
            if (requiresMap.contains(fullName)) {
                continue
            }
            requiresMap[fullName] = info.requires
        }
    }

    var dependencyMap = HashMap<String, HashSet<String>>()
    for (r in res.resolves) {
        if (r.requires.size == 0) {
            continue
        }
        dependencyMap[r.fullName] = getDepSet(r.fullName, requiresMap, testConfig.superPkgSubMap)
    }
    return dependencyMap
}

public func getOutput(targetDir: String, fullName: String, isCross: Bool): String {
    let output = Path(targetDir).join(UNITTEST_BIN).join(swapOrgName(fullName)).toString()
    return getUnittestOutput(output, isCross)
}

func getRootPackageDir(pkgInfo: PkgTestInfo, targetDir: String) {
    let pkgRootName = swapOrgName(pkgInfo.fqname.value.split(".")[0])
    if (pkgInfo.packagePath.isMultiplatform) {
        let suffix = pkgInfo.packagePath.product.outputSuffix.toString()
        return getPath(targetDir.replace(UNITTEST_BIN, RELEASE), pkgRootName, suffix)
    } else {
        return getPath(targetDir.replace(UNITTEST_BIN, RELEASE), pkgRootName)
    }
}

func addOptionsForSeparateCompilation(pkgInfo: PkgTestInfo, testConfig: TestConfig) {
    let rootProdPkgDir = getRootPackageDir(pkgInfo, testConfig.globalConfig.targetDir)
    if (testConfig.isLto) {
        pkgInfo.linkOptions = ["${rootProdPkgDir}${PATH_SPLIT_CHAR}${swapOrgName(pkgInfo.fqname.value)}.bc"].concat(pkgInfo.linkOptions)
    } else {
        pkgInfo.linkOptions = ["-L", rootProdPkgDir, "-l${swapOrgName(pkgInfo.fqname.value)}"].concat(pkgInfo.linkOptions)
    }
}

func wasmTestCompilerDirectory(modulePath: String, testConfig: TestConfig): ?Path {
    if (testConfig.isCrossCompile && isWasmJsTarget(crossCompileTarget)) { Some(Path(modulePath)) } else { None }
}

func packageTest(pkgInfo: PkgTestInfo, testConfig: TestConfig, hasProdFiles: Bool): Bool {
    let cmdList = ArrayList<String>()
    cmdList.add(all: [])
    for (p in testConfig.globalConfig.cjPathList where directoryExists(p)) {
        cmdList.add(all: ["--import-path", p])
    }

    if (pkgInfo.packagePath.isMultiplatform) {
        let rootName = getRootPkgName(pkgInfo.fqname.value)
        let suffix = pkgInfo.packagePath.product.outputSuffix.toString()
        let cjopath = getPath(testConfig.globalConfig.targetDir, rootName, suffix)
        cmdList.add(all: ["--import-path", cjopath])
    }

    if (hasProdFiles) {
        addOptionsForSeparateCompilation(pkgInfo, testConfig)
        cmdList.add("--test-only")
    } else {
        cmdList.add("--test")
    }
    cmdList.add(all: pkgInfo.linkOptions)
    cmdList.add(all: ["-p", pkgInfo.packagePath.product.srcDir.toString()])
    cmdList.add(all: ["-o", getOutput(testConfig.globalConfig.targetDir, pkgInfo.fqname.value, testConfig.isCrossCompile)])
    cmdList.add("--mock=${testConfig.mock}")
    if (testConfig.isCrossCompile) {
        cmdList.add("--target=${crossCompileTarget}")
    }
    if (testConfig.wasmThreads) {
        cmdList.add("--wasm-threads")
    }
    if (testConfig.isDebug) {
        cmdList.add("-g")
    }
    if (testConfig.isCov) {
        cmdList.add("--coverage")
    }
    if (testConfig.isLto) {
        cmdList.add("--lto=${testConfig.ltoValue}")
    }
    cmdList.add("--no-sub-pkg")

    if (state.isExperimental) {
        cmdList.add("--experimental")
    }

    if (!deleteFile(pkgInfo.outLogFile)) {
        return false
    }
    if (!deleteFile(pkgInfo.errLogFile)) {
        return false
    }

    let envBuilder = EnvironmentBuilder()
    envBuilder.prepend(LD_PATH, testConfig.globalConfig.ldPath)
    addBuildScriptCjcEnv(envBuilder, pkgInfo.packagePath.product.srcDir.toString())
    let env = getVariables()

    if (testConfig.isVerbose || testConfig.profile.verbose) {
        let verbose: String = tr("Compiling test package `${pkgInfo.fqname}`: ${getCmdStr(envBuilder.asCliStrings(env), compileTool(), cmdList)}\n",
            "正在编译测试包 `${pkgInfo.fqname}`：${getCmdStr(envBuilder.asCliStrings(env), compileTool(), cmdList)}\n")
        if (!createAndWriteFile(pkgInfo.outLogFile, verbose)) {
            return false
        }
    }

    let (compilerTool, compilerArgs) = cjcCompileCommand(cmdList)
    let code = execAndToFile(
        compilerTool,
        compilerArgs,
        File(pkgInfo.outLogFile, OpenMode.Append),
        File(pkgInfo.errLogFile, OpenMode.ReadWrite),
        envBuilder: envBuilder,
        originalEnv: env,
        workingDirectory: wasmTestCompilerDirectory(pkgInfo.modulePath, testConfig)
    )
    code == 0
}

// It is too hard to do proper json escaping for serialization and then command line,
// so Unittest prefers to inherit json configuration from test runner.
func mkUnittestArgs(testConfig: TestConfig, includeJson!: Bool): Array<String> {
    let args = ArrayList<String>()
    if (testConfig.isBench) {
        args.add("--bench")
    }
    if (testConfig.dryRun) {
        args.add("--dry-run")
    }
    if (let Some(filters) <- testConfig.filters) {
        args.add("--filter=${filters}")
    }
    if (let Some(tags) <- testConfig.includeTags) {
        args.add("--include-tags=${tags}")
    }
    if (let Some(tags) <- testConfig.excludeTags) {
        args.add("--exclude-tags=${tags}")
    }
    if (testConfig.noColor) {
        args.add("--no-color")
    }
    if (testConfig.showTags) {
        args.add("--show-tags")
    }
    if (testConfig.noCaptureOutput) {
        args.add("--no-capture-output")
    }
    if (testConfig.showAllOutput) {
        args.add("--show-all-output")
    }
    if (let Some(timeout) <- testConfig.timeoutEach) {
        args.add("--timeout-each=${timeout}")
    }
    if (let Some(nWorkers) <- testConfig.nWorkers) {
        args.add("--parallel=${nWorkers}")
    }
    if (let Some(randomSeed) <- testConfig.randomSeed) {
        args.add("--random-seed=${randomSeed}")
    }
    if (let Some(baselinePath) <- testConfig.baselinePath) {
        args.add("--baseline-path=${baselinePath}")
    }
    // to generate report, at least one option should be specified explicitly
    // for benchmarks always generate report so that it can compare with previous run
    if (testConfig.reportFormat.isSome() || testConfig.reportPath.isSome() || testConfig.isBench) {
        if (let Some(reportFormat) <- testConfig.reportFormat) {
            args.add("--report-format=${reportFormat}")
        }

        let reportPath = testConfig.reportPath ?? Path(testConfig.globalConfig.targetDir).join("reports").toString()
        args.add("--report-path=${reportPath}")
    }
    if (includeJson) {
        let jsonTestConfiguration = testConfig.profile.toStringWithoutCompilationOptions()
        if (!jsonTestConfiguration.isEmpty()) {
            args.add("--json-configuration=${jsonTestConfiguration}")
        }
    }
    if (testConfig.isProgressReportDisabled) {
        args.add("--no-progress")
    }
    if (testConfig.isProgressReportBrief) {
        args.add("--progress-brief")
    }
    if (let Some(limit) <- testConfig.progressReportEntriesLimit) {
        args.add("--progress-entries-limit=${limit}")
    }

    args.toArray()
}

func mkExecTestRunnerCommand(testConfig: TestConfig, pkgFullName: String, runnerArgs: Array<String>): (String, ArrayList<String>, EnvironmentBuilder) {
    let envBuilder = EnvironmentBuilder.fromEnvConfig(testConfig.envConfig)
    for ((key, value) in HashMap<String, String>()) {
        envBuilder.replace(key, value)
    }
    envBuilder.prepend(LD_PATH, testConfig.globalConfig.ldPath)

    let cmdList = ArrayList<String>()
    let output = getOutput(getCanonicalPath(testConfig.globalConfig.targetDir), pkgFullName,
        testConfig.isCrossCompile && !isWasmCrossCompile())

    cmdList.add(all: mkUnittestArgs(testConfig, includeJson: true))
    cmdList.add(all: runnerArgs)

    (output, cmdList, envBuilder)
}

// Node.js runner for Wasm test modules, set by execAllTests.
var wasmTestRunner: ?WasmRunner = None

func mkExecTestPackageCommand(testConfig: TestConfig, pkgFullName: String): TestPackageExecuteCommand {
    let output = getOutput(getCanonicalPath(testConfig.globalConfig.targetDir), pkgFullName, testConfig.isCrossCompile)
    let unittestArgs = mkUnittestArgs(testConfig, includeJson: isWasmCrossCompile())
    if (let Some(runner) <- wasmTestRunner) {
        let (command, args) = runner.command(output, unittestArgs)
        return TestPackageExecuteCommand(command, args, HashMap<String, String>())
    }
    TestPackageExecuteCommand(output, unittestArgs, HashMap<String, String>())
}

func compileAllTests(linkMap: HashMap<PackageFqName, Array<String>>, testPkgsMap: HashMap<PackageFqName, PkgDescTest>,
    testConfig: TestConfig): Bool {
    if (testConfig.skipBuild) {
        return true
    }
    if (testPkgsMap.isEmpty()) { // if no test package to compile, then generate dummy runner
        if (!checkTestDir(testConfig.globalConfig.targetDir, testPkgsMap.values())) {
            return false
        }
        TestRunner.generateSources(testConfig)
        return TestRunner.compile(testConfig)
    }

    if (!checkTestDir(testConfig.globalConfig.targetDir, testPkgsMap.values())) {
        return false
    }

    if (testConfig.isIncremental) {
        loadTestIncremental(testConfig)
        let finalTestPkgsMap = HashMap<PackageFqName, PkgDescTest>()
        for ((pkgFqName, pkgDesc) in testPkgsMap) {
            if (testConfig.rebuildList.contains(pkgDesc.fqname.value) || rebuildTestPkgs(testConfig, pkgDesc.fqname) ||
                    rebuildTestSources(testConfig, pkgDesc.srcDir, pkgDesc.fqname) ||
                    rebuildWasmTest(testConfig, pkgDesc) ||
                    rebuildPureTestDependencies(testConfig, pkgDesc.fqname)) {
                finalTestPkgsMap.add(pkgDesc.fqname, pkgDesc)
            }
        }
        return parallelCompileTests(linkMap, finalTestPkgsMap, testConfig)
    }

    return parallelCompileTests(linkMap, testPkgsMap, testConfig)
}

// Check packages: rebuild if cjo file is changed
func rebuildTestPkgs(testConfig: TestConfig, fqname: PackageFqName): Bool {
    try {
        let binPath: Path = Path(testConfig.globalConfig.targetDir).join(UNITTEST_BIN)
        let cjoFilePath = binPath.join("${fqname}.cjo")
        let testCjoFilePath = binPath.join("${fqname}$test.cjo")
        if (fileExists(cjoFilePath)) {
            return max(FileInfo(cjoFilePath).lastModificationTime.toUnixTimeStamp().toSeconds().toString(),
                FileInfo(binPath.join(getUnittestOutput(fqname.value, testConfig.isCrossCompile)))
                    .lastModificationTime.toUnixTimeStamp().toSeconds().toString()) !=
                    testConfig.incrementalCache[fqname.value]["binTimeStamp"]
        } else if (fileExists(testCjoFilePath)) {
            return max(FileInfo(testCjoFilePath).lastModificationTime.toUnixTimeStamp().toSeconds().toString(),
                FileInfo(binPath.join(getUnittestOutput(fqname.value, testConfig.isCrossCompile)))
                    .lastModificationTime.toUnixTimeStamp().toSeconds().toString()) !=
                    testConfig.incrementalCache[fqname.value]["binTimeStamp"]
        } else {
            return true
        }
    } catch (e: Exception) {
        return true
    }
}

func rebuildWasmTest(testConfig: TestConfig, pkg: PkgDescTest): Bool {
    if (!testConfig.isCrossCompile || !isWasmCrossCompile()) {
        return false
    }
    let cache = testConfig.incrementalCache.get(pkg.fqname.value)
    if (cache?.get("wasmThreads") != Some(testConfig.wasmThreads.toString())) {
        return true
    }
    if (!isWasmJsTarget(crossCompileTarget)) {
        return false
    }
    for (dependency in dependencyMap.get(pkg.fqname.value) ?? HashSet<String>()) {
        if (testConfig.rebuildList.contains(dependency)) {
            return true
        }
    }
    let hash = wasmJsTestFingerprint(testConfig, pkg) ?? return true
    cache?.get("wasmJsFingerprint") != Some(hash)
}

func wasmJsTestFingerprint(testConfig: TestConfig, pkg: PkgDescTest): ?String {
    let output = getOutput(testConfig.globalConfig.targetDir, pkg.fqname.value, true)
    let product = hashWasmJsTestProduct(output) ?? return None
    let assets = wasmAssetCacheOptions(pkg.modulePath, pkg.wasmJsAssets)
    let dependencies = dependencyMap.get(pkg.fqname.value) ?? HashSet<String>()
    assets.add(all: wasmDependencyAssetCacheOptions(dependencies, testConfig.packageDepMap))
    Some("${product}:${unorderedHash(assets)}")
}

// Every test compilation consumes its test sources, including mixed packages.
func rebuildTestSources(testConfig: TestConfig, pkgSrcDir: CJMPSource, pkgName: PackageFqName): Bool {
    try {
        let pkg = testConfig.packageDepMap[pkgName.value]
        if (pluginCacheKey(pkg) != (testConfig.incrementalCache[pkgName.value].get("plugins") ?? "")) {
            return true
        }
        return getTestSourceHash(pkgSrcDir) != testConfig.incrementalCache[pkgName.value]["testSourceHash"]
    } catch (e: Exception) {
        // Old caches lack this input and must be upgraded by recompiling tests.
        return true
    }
}

// Pure test packages also depend on rebuilt production packages.
func rebuildPureTestDependencies(testConfig: TestConfig, pkgName: PackageFqName): Bool {
    if (!testConfig.testPkgs.contains(pkgName.value)) {
        return false
    }

    for (require in testConfig.packageDepMap[pkgName.value].requires) {
        if (testConfig.rebuildList.contains(require)) {
            return true
        }
    }

    return false
}

// Load test incremental cache
func loadTestIncremental(testConfig: TestConfig): Unit {
    let testCachePath: Path = Path(testConfig.globalConfig.targetDir).join(UNITTEST_BIN).join(INCREMENTAL_CACHE)
    if (!fileExists(testCachePath)) {
        return
    }

    // load json file
    // format: pkgName -> (testSourceHash, binTimeStamp); runner keeps its timestamp
    var buf: String = ""
    try {
        buf = String.fromUtf8(File.readFrom(testCachePath))
        testConfig.incrementalCache = HashMap<String, HashMap<String, String>>.deserialize(
            DataModel.fromJson(JsonValue.fromStr(buf)))
    } catch (e: Exception) {
        return
    }

    return
}

// Save test incremental cache
func saveTestIncremental(testConfig: TestConfig, testPkgsMap: HashMap<PackageFqName, PkgDescTest>): Bool {
    let testBinPath: Path = Path(testConfig.globalConfig.targetDir).join(UNITTEST_BIN)
    testConfig.incrementalCache.add(".testrunner",
        HashMap<String, String>([
            ("binTimeStamp", max(
                FileInfo(testBinPath.join("${TestRunner.PKG_FULL_NAME}.cjo"))
                    .lastModificationTime.toUnixTimeStamp().toSeconds(),
                FileInfo(testBinPath.join(makeExeName(TestRunner.PKG_FULL_NAME)))
                    .lastModificationTime.toUnixTimeStamp().toSeconds()).toString()),
            ("fileTimeStamp", FileInfo(testBinPath.join("testrunner.cj"))
                .lastModificationTime.toUnixTimeStamp().toSeconds().toString())]))
    for ((pkgFqName, pkgDesc) in testPkgsMap) {
        let pkgCache = HashMap<String, String>()
        let cjoFilePath = testBinPath.join("${pkgDesc.fqname}.cjo")
        let testCjoFilePath = testBinPath.join("${pkgDesc.fqname}$test.cjo")
        if (fileExists(cjoFilePath)) {
            pkgCache.add("binTimeStamp", max(FileInfo(cjoFilePath).lastModificationTime.
                toUnixTimeStamp().toSeconds(), FileInfo(testBinPath.
                join(getUnittestOutput(pkgDesc.fqname.value, testConfig.isCrossCompile))).lastModificationTime.
                toUnixTimeStamp().toSeconds()).toString())
        } else if (fileExists(testCjoFilePath)) {
            pkgCache.add("binTimeStamp", max(FileInfo(testCjoFilePath).lastModificationTime.
                toUnixTimeStamp().toSeconds(), FileInfo(testBinPath.
                join(getUnittestOutput(pkgDesc.fqname.value, testConfig.isCrossCompile))).lastModificationTime.
                toUnixTimeStamp().toSeconds()).toString())
        } else {
            pkgCache.add("binTimeStamp", "")
        }
        // Record the same test-source input consumed by incremental selection.
        pkgCache.add("plugins", pluginCacheKey(testConfig.packageDepMap[pkgDesc.fqname.value]))
        pkgCache.add("testSourceHash", getTestSourceHash(pkgDesc.srcDir))
        if (testConfig.isCrossCompile && isWasmCrossCompile()) {
            pkgCache.add("wasmThreads", testConfig.wasmThreads.toString())
        }
        if (testConfig.isCrossCompile && isWasmJsTarget(crossCompileTarget) &&
            let Some(hash) <- wasmJsTestFingerprint(testConfig, pkgDesc)) {
            pkgCache.add("wasmJsFingerprint", hash)
        }
        testConfig.incrementalCache.add(pkgDesc.fqname.value, pkgCache)
    }
    let cacheStr = testConfig.incrementalCache.serialize().toJson().toJsonString()
    return createAndWriteFile(testBinPath.join(INCREMENTAL_CACHE).toString(), cacheStr)
}

// Hash file identity and contents, rather than a maximum timestamp. This
// detects additions, removals and same-timestamp edits independent of order.
func getTestSourceHash(pkgSrcDir: CJMPSource): String {
    let files = pkgSrcDir.files()
        .filter { info => info.path.toString().endsWith("_test.cj") }
        .map { info =>
            let name = info.path.toString()
            let source = String.fromUtf8(File.readFrom(info.path))
            "${name.size}:${name}${source.size}:${source}"
        }
    return (files |> unorderedHash).toString()
}

// Create a unittest directory to store middle files.
func checkTestDir(targetDir: String, testPkgsMap: Collection<PkgDescTest>): Bool {
    let testBinPath: String = Path(targetDir).join(UNITTEST_BIN).toString()
    if (!createDirectory(testBinPath)) {
        return false
    }

    let testLogPath: String = Path(targetDir).join(".test-logs").toString()
    if (!createDirectory(testLogPath)) {
        return false
    }

    for (pkgDesc in testPkgsMap) {
        let rootPkgName: String = getRootPkgName(swapOrgName(pkgDesc.fqname.value))
        let logModPath: String = Path(testLogPath).join(rootPkgName).toString()
        if (!createDirectory(logModPath)) {
            return false
        }
    }

    return true
}

func packageTestIfNeeded(pkgInfo: PkgTestInfo, testConfig: TestConfig, pkgDesc: PkgDescTest): Bool {
    return if (pkgDesc.hasTestFiles) {
        packageTest(pkgInfo, testConfig, pkgDesc.hasProdFiles)
    } else {
        true
    }
}

func parallelCompileTests(
    linkMap: HashMap<PackageFqName, Array<String>>,
    testPkgsMap: HashMap<PackageFqName, PkgDescTest>,
    testConfig: TestConfig
): Bool {
    let logger = BoundedFileLogger(testPkgsMap.size)
    logger.start()

    var testFlag: Bool = true
    let testLogPath: Path = Path(testConfig.globalConfig.targetDir).join(".test-logs")
    let sem = Semaphore(maxParallelSize)
    let testFut = ArrayList<Future<Bool>>()
    for ((pkgFqName, pkgDesc) in testPkgsMap) {
        sem.acquire()
        testFut.add(spawn { =>
            try {
                if (pkgDesc.hasTestsInProdFiles && !pkgDesc.hasTestFiles) {
                    // Propagate dummy compilation failures through the test future.
                    DummyTestFile.generateSources(testConfig.globalConfig.targetDir, pkgDesc.fqname.value)
                    return DummyTestFile.compile(testConfig, pkgDesc, linkMap)
                }
                let rootPkgName: String = getRootPkgName(swapOrgName(pkgDesc.fqname.value))
                let outLogFile = testLogPath.join(rootPkgName).join("${swapOrgName(pkgDesc.fqname.value)}.outlog").toString()
                let errLogFile = testLogPath.join(rootPkgName).join("${swapOrgName(pkgDesc.fqname.value)}.errlog").toString()
                let pkgInfo = PkgTestInfo(
                    pkgDesc.fqname,
                    pkgDesc.srcDir,
                    linkOptions: linkMap[pkgDesc.fqname],
                    modulePath: pkgDesc.modulePath,
                    outLogFile: outLogFile,
                    errLogFile: errLogFile
                )
                let flag = packageTestIfNeeded(pkgInfo, testConfig, pkgDesc)
                logger.log((pkgInfo.outLogFile, pkgInfo.errLogFile))
                return flag
            } catch (e: Exception) {
                eprintln(tr("Error: failed to compile tests for `${pkgFqName}` at ${pkgDesc.srcDir.allPaths}: ${e.message}",
                    "错误：编译位于 ${pkgDesc.srcDir.allPaths} 的 `${pkgFqName}` 的测试失败：${e.message}"))
                return false
            } finally {
                sem.release()
                logger.release()
            }
        })
    }

    // Compile test runner
    sem.acquire()
    testFut.add(
        spawn {
            =>
            try {
                TestRunner.generateSources(testConfig)
                return TestRunner.compile(testConfig)
            } finally {
                sem.release()
            }
        })

    for (f in testFut) {
        try {
            let res = f.get() // Wait for the thread to complete
            if (!res) {
                testFlag = false
            }
        } catch (e: Exception) {
            testFlag = false
        }
    }

    if (!logger.unsafeWait()) {
        testFlag = false
    }
    return testFlag
}

class DummyTestFile {
    static func generateSources(targetDir: String, packageName: String): Unit {
        let path = Path(targetDir).join(UNITTEST_BIN).join("._${packageName}_test.cj")
        File.writeTo(path, "package ${packageName}".toArray())
    }

    static func compile(testConfig: TestConfig, pkgDesc: PkgDescTest, linkMap: HashMap<PackageFqName, Array<String>>): Bool {
        let fqname = pkgDesc.fqname
        let cmdList = ArrayList<String>()
        if (testConfig.isCov) {
            cmdList.add("--coverage")
        }
        cmdList.add(all: [])
        cmdList.add(
            Path(testConfig.globalConfig.targetDir).join(UNITTEST_BIN).join("._${fqname}_test.cj").toString())
        cmdList.add(all: ["-o", getOutput(testConfig.globalConfig.targetDir, fqname.value, testConfig.isCrossCompile)])

        let pkgInfo = PkgTestInfo(
            fqname,
            pkgDesc.srcDir,
            linkOptions: linkMap.get(fqname) ?? Array<String>(),
            modulePath: pkgDesc.modulePath
        )
        addOptionsForSeparateCompilation(pkgInfo, testConfig)
        cmdList.add("--test-only")
        cmdList.add(all: pkgInfo.linkOptions)

        if (pkgDesc.srcDir.isMultiplatform) {
            let rootName = getRootPkgName(fqname.value)
            let suffix = pkgDesc.srcDir.product.outputSuffix.toString()
            let cjopath = getPath(testConfig.globalConfig.targetDir, rootName, suffix)
            cmdList.add(all: ["--import-path", cjopath])
        } else {
            cmdList.add(all: ["--import-path", testConfig.globalConfig.targetDir])
        }

        for (p in testConfig.globalConfig.cjPathList where directoryExists(p)) {
            cmdList.add(all: ["--import-path", p])
        }

        if (testConfig.isCrossCompile) {
            cmdList.add("--target=${crossCompileTarget}")
        }
        if (testConfig.wasmThreads) {
            cmdList.add("--wasm-threads")
        }

        let envBuilder = EnvironmentBuilder()
        envBuilder.prepend(LD_PATH, testConfig.globalConfig.ldPath)
        let env = getVariables()

        if (testConfig.isVerbose || testConfig.profile.verbose) {
            println(tr("Compiling dummy test file: ${getCmdStr(envBuilder.asCliStrings(env), compileTool(), cmdList)}",
                "正在编译占位测试文件：${getCmdStr(envBuilder.asCliStrings(env), compileTool(), cmdList)}"))
        }

        let (compilerTool, compilerArgs) = cjcCompileCommand(cmdList)
        return execAndToTerminal(
            compilerTool,
            compilerArgs.toArray(),
            envBuilder: envBuilder,
            originalEnv: env,
            workingDirectory: wasmTestCompilerDirectory(pkgDesc.modulePath, testConfig)
        )
    }
}

class TestRunner {
    static let PKG_FULL_NAME: String = "std.testrunner"
    static let RUNNER_SOURCE = """
package std.testrunner // Hack to make testRunnerEntryMain not public
import std.unittest.testRunnerEntryMain
main() { testRunnerEntryMain() }"""

    static func generateSources(testConfig: TestConfig): Unit {
        let path = Path(testConfig.globalConfig.targetDir).join(UNITTEST_BIN).join("testrunner.cj")
        if (testConfig.isIncremental && fileExists(path)) {
            return
        }
        File.writeTo(path, TestRunner.RUNNER_SOURCE.toArray())
    }

    static func compile(testConfig: TestConfig): Bool {
        if (testConfig.isIncremental && isIncremental(testConfig)) {
            return true
        }
        let cmdList = ArrayList<String>()
        if (testConfig.isCov) {
            cmdList.add("--coverage")
        }
        cmdList.add(Path(testConfig.globalConfig.targetDir).join(UNITTEST_BIN).join("testrunner.cj").toString())
        cmdList.add(all: ["-o", getOutput(testConfig.globalConfig.targetDir, TestRunner.PKG_FULL_NAME, false)])


        let envBuilder = EnvironmentBuilder()
        envBuilder.prepend(LD_PATH, testConfig.globalConfig.ldPath)
        let env = getVariables()

        if (testConfig.isVerbose || testConfig.profile.verbose) {
            println(tr("Compiling test runner: ${getCmdStr(envBuilder.asCliStrings(env), compileTool(), cmdList)}",
                "正在编译测试运行程序：${getCmdStr(envBuilder.asCliStrings(env), compileTool(), cmdList)}"))
        }

        let (compilerTool, compilerArgs) = cjcCompileCommand(cmdList)
        return execAndToTerminal(
            compilerTool,
            compilerArgs.toArray(),
            envBuilder: envBuilder,
            originalEnv: env
        )
    }

    static func exec(testConfig: TestConfig, tests: ExecutableTestProject): Bool {
        // Wasm guests cannot participate in the native runner's file-based protocol.
        // Run each validated package through its Node runner with the same test options.
        if (isWasmCrossCompile()) {
            let envBuilder = EnvironmentBuilder.fromEnvConfig(testConfig.envConfig)
            envBuilder.prepend(LD_PATH, testConfig.globalConfig.ldPath)
            let env = getVariables()
            var success = true
            for (testModule in tests.testModules) {
                for (pkg in testModule.testPackages) {
                    let cmd = pkg.executeCommand
                    if (!execAndToTerminal(cmd.command, cmd.args, envBuilder: envBuilder, originalEnv: env)) {
                        success = false
                    }
                }
            }
            return success
        }
        let path = Path(testConfig.globalConfig.targetDir).join(UNITTEST_BIN)
        if (!directoryExists(path.toString())) {
            Directory.create(path, recursive: true)
        }
        let configFile = File.createTemp(path)
        try {
            let json = tests.toJson()
            configFile.write(json.toArray())
            let (command, args, envBuilder) = mkExecTestRunnerCommand(testConfig, TestRunner.PKG_FULL_NAME,
                ["--internal-testrunner-input-path=${configFile.info.path}"])
            let env = getVariables()
            if (testConfig.isVerbose || testConfig.profile.verbose) {
                let cmdStr = getCmdStr(envBuilder.asCliStrings(env), command, args)
                println("Executing test runner: ${cmdStr}; with input: ${json}")
            }
            execAndToTerminal(command, args.toArray(), envBuilder: envBuilder, originalEnv: env)
        } finally {
            configFile.close()
            remove(configFile.info.path)
        }
    }

    private static func isIncremental(testConfig: TestConfig): Bool {
        try {
            let binPath: Path = Path(testConfig.globalConfig.targetDir).join(UNITTEST_BIN)
            return (
                FileInfo(binPath.join("testrunner.cj"))
                    .lastModificationTime.toUnixTimeStamp().toSeconds().toString() ==
                    testConfig.incrementalCache[".testrunner"]["fileTimeStamp"]) &&
                (max(FileInfo(binPath.join("${TestRunner.PKG_FULL_NAME}.cjo"))
                    .lastModificationTime.toUnixTimeStamp().toSeconds(),
                FileInfo(binPath.join(makeExeName(TestRunner.PKG_FULL_NAME)))
                    .lastModificationTime.toUnixTimeStamp().toSeconds()).toString() ==
                testConfig.incrementalCache[".testrunner"]["binTimeStamp"])
        } catch (e: Exception) {
            return false
        }
    }
}

func execAllTests(testPkgsMap: HashMap<PackageFqName, PkgDescTest>, testConfig: TestConfig): Bool {
    if (!testConfig.skipBuild && (testConfig.noRun || testConfig.isVerbose)) {
        println(tr("   Finished `test` profile compilation", "   `test` 配置编译完成"))
        // Note: Currently IDE relies on the message below to find correct path to test executable.
        println("   Executable files at `${Path(testConfig.globalConfig.targetDir).join(UNITTEST_BIN)}`")
    }

    if (testConfig.noRun || (testConfig.isCrossCompile && !isWasmCrossCompile())) {
        return true
    }
    if (isWasmCrossCompile()) {
        wasmTestRunner = resolveWasmRunner(Path(testConfig.globalConfig.targetDir).join(UNITTEST_BIN).toString(),
            crossCompileTarget)
        if (wasmTestRunner.isNone()) {
            return false
        }
    }

    var execTestFlag = true

    let (flag, tests) = makeExecutableTests(testConfig, testPkgsMap.values())
    execTestFlag &&= flag
    if (!TestRunner.exec(testConfig, tests)) {
        execTestFlag = false
    }
    if (!collectAllCovData(testConfig, testPkgsMap.values())) {
        execTestFlag = false
    }

    return deleteDirectory(BUILD_GCNO_OUTPUT) && deleteDirectory(TEST_GCNO_OUTPUT) && execTestFlag
}

func makeExecutableTests(testConfig: TestConfig, pkgFullNames: Collection<PkgDescTest>): (Bool, ExecutableTestProject) {
    let moduleNameToPackages = HashMap<String, ArrayList<ExecutableTestPackage>>()
    var successFlag = true
    for (pkgDesc in pkgFullNames) {
        if (!pkgDesc.hasTestFiles && !pkgDesc.hasTestsInProdFiles) {
            continue
        }
        if (!validateOutputAndReport(testConfig.globalConfig.targetDir, pkgDesc.fqname.value, testConfig.isCrossCompile)) {
            successFlag = false
            continue
        }
        let rootPkgName = getRootPkgName(pkgDesc.fqname.value)
        let executeCommand = mkExecTestPackageCommand(testConfig, pkgDesc.fqname.value)
        let packageInfo = ExecutableTestPackage(pkgDesc.fqname.value, executeCommand)
        if (let Some(packages) <- moduleNameToPackages.get(rootPkgName)) {
            packages.add(packageInfo)
        } else {
            moduleNameToPackages.add(rootPkgName, ArrayList([packageInfo]))
        }
    }
    let modules = ArrayList<ExecutableTestModule>()
    for ((rootPkgName, packages) in moduleNameToPackages) {
        modules.add(ExecutableTestModule(rootPkgName, packages.toArray()))
    }
    (successFlag, ExecutableTestProject(modules.toArray()))
}

func validateOutputAndReport(targetDir: String, pkgFullName: String, isCross: Bool): Bool {
    let output = getOutput(targetDir, pkgFullName, isCross)
    if (!fileExists(output)) {
        eprintln(tr("Error: failed to show unittest result, " +
            "please generate the '${output}' file with '--no-run' option first",
            "错误：无法显示单元测试结果，请先使用 '--no-run' 选项生成文件 '${output}'"))
        false
    } else {
        true
    }
}

func collectAllCovData(testConfig: TestConfig, pkgFullNames: Collection<PkgDescTest>): Bool {
    var successFlag = true
    for (pkgDesc in pkgFullNames) {
        if (!collectCovData(testConfig.isCov, pkgDesc.fqname.value)) {
            successFlag = false
        }
    }
    successFlag
}

func backupGcnoData(isCov: Bool, outputDir: String): Bool {
    if (!isCov) {
        return true
    }

    if (!createDirectory(outputDir)) {
        return false
    }

    for (subFile in getFileList(DIR_CURRENT)) {
        let filePath = subFile.path.toString()
        if (filePath.endsWith(".gcno")) {
            exec("${MOVE_COMMAND} *.gcno ${outputDir} ${REMOVE_OUTPUT}")
            break
        }
    }

    return true
}

public func getUnittestOutput(output: String, isCross: Bool): String {
    if (isCross) {
        return makeTargetExeName(output, crossCompileTarget)
    }
    return makeExeName(output)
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

    if (!verifyTargetConfig(cfg.targetConfigMap, DIR_CURRENT, configFilePath, isTest: true)) {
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

// Serialization should remain compatible std.unittest.
struct ExecutableTestProject <: Serializable<ExecutableTestProject> {
    ExecutableTestProject(let testModules: Array<ExecutableTestModule>) {}
    static let API_VERSION = 2

    public func serialize(): DataModel {
        DataModelStruct()
            .add(field<Int64>("apiVersion", API_VERSION))
            .add(field<Array<ExecutableTestModule>>("testModules", testModules))
    }

    public static func deserialize(_: DataModel): ExecutableTestProject {
        throw Exception("Implemented in std.unittest")
    }

    func toJson(): String {
        this.serialize().toJson().toString()
    }
}

// Serialization should remain compatible std.unittest.
struct ExecutableTestModule <: Serializable<ExecutableTestModule> {
    ExecutableTestModule(let name: String, let testPackages: Array<ExecutableTestPackage>) {}

    public func serialize(): DataModel {
        DataModelStruct()
            .add(field<String>("name", name))
            .add(field<Array<ExecutableTestPackage>>("testPackages", testPackages))
    }

    public static func deserialize(_: DataModel): ExecutableTestModule {
        throw Exception("Implemented in std.unittest")
    }
}

// Serialization should remain compatible std.unittest.
struct ExecutableTestPackage <: Serializable<ExecutableTestPackage> {
    ExecutableTestPackage(let name: String, let executeCommand: TestPackageExecuteCommand) {}

    public func serialize(): DataModel {
        DataModelStruct()
            .add(field<String>("name", name))
            .add(field<TestPackageExecuteCommand>("executeCommand", executeCommand))
    }

    public static func deserialize(_: DataModel): ExecutableTestPackage {
        throw Exception("Implemented in std.unittest")
    }
}

// Serialization should remain compatible std.unittest.
struct TestPackageExecuteCommand <: Serializable<TestPackageExecuteCommand> {
    TestPackageExecuteCommand(
        public let command: String,
        public let args: Array<String>,
        public let env: Map<String, String>
    ) {}

    public func serialize(): DataModel {
        DataModelStruct()
            .add(field<String>("command", command))
            .add(field<Array<String>>("args", args))
            .add(field<HashMap<String, String>>("env", HashMap<String, String>(env)))
    }

    public static func deserialize(_: DataModel): TestPackageExecuteCommand {
        throw Exception("Implemented in std.unittest")
    }
}

// Support structure which contains only the information from ResolveItem struct relevant to compilation and
// execution of the tests
@Derive[Hashable]
struct PkgDescTest {
    PkgDescTest(
        let fqname: PackageFqName,
        @DeriveExclude let srcDir: CJMPSource,
        @DeriveExclude let modulePath: String,
        @DeriveExclude let wasmJsAssets: ArrayList<String>,
        @DeriveExclude let hasTestFiles: Bool,
        @DeriveExclude let hasProdFiles: Bool,
        @DeriveExclude let hasTestsInProdFiles: Bool
    ) {}
}

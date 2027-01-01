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
import cjpm.util.{Result, PackageFqName}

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

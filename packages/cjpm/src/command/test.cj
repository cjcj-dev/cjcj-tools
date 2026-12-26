// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.command

import std.collection.*
import std.convert.*
import cjpm.implement.*
import cjpm.util.tr
import cjpm.config.*

public let TEST_LONG_OPTION: Array<String> = ["filter=", "include-tags=", "exclude-tags=", "verbose", "no-run",
    "skip-build", "target=", "target-dir=", "enable-features=", "no-feature-deduce", "coverage", "jobs=", "no-color",
    "random-seed=", "timeout-each=", "parallel=", "member=", "report-format=", "report-path=", "skip-script",
    "no-capture-output", "show-all-output", "module=", "incremental", "dry-run", "no-progress", "progress-brief",
    "progress-entries-limit=", "show-tags", "wasm-threads"]
let TEST_SHORT_OPTION: String = "gVj:m:i"
let TEST_USAGE: String = """
Build and run unittest for all packages in current module.
If you specify some package paths, it will only test those specified packages.

Usage:
  cjpm test [option] [path1 path2 ...]

Available options:
  -h, --help                              help for test
  --lang <auto|zh|en>                     language of cjpm messages (default: auto)
  -j, --jobs <N>                          the number of jobs to spawn in parallel during the test process
  -V, --verbose                           enable verbose
  -g                                      enable compile debug version tests
  -i, --incremental                       enable incremental compilation
  --no-run                                compile, but don't run tests
  --skip-build                            skip compile, only run tests
  --coverage                              enable coverage
  --cfg                                   enable the customized option 'cfg'
  --module <value|"value1 value2">        specify modules to test, default as current module
  -m, --member <value>                    specify a member module of the workspace
  --target <value>                        unittest for the given target platform
  --wasm-threads                          pass the Wasm threads feature to the target compiler
  --target-dir <value>                    specify target directory
  --dry-run                               print tests without execution
  --enable-features <value>               explicitly specify comma-separated list of features to be enabled
  --no-feature-deduce                     disables auto-enabling of features, deduced from other options, machine properties, etc.
  --filter <value>                        enable filter test
  --include-tags <value>                  run tests with specified tags
  --exclude-tags <value>                  run tests without specified tags
  --no-color                              enable colorless result output
  --random-seed <N>                       enable random seed
  --timeout-each=%d[millis|s|m|h]         specify default timeout for test cases
  --parallel <N>                          specify number of workers running tests
  --show-tags                             print tags in text report
  --show-all-output                       enable test output printing for all test cases including passed ones
  --no-capture-output                     disable test output capturing, output will be printed during test execution immediately
  --report-path <value>                   specify path to directory of report
  --report-format <value>                 specify format of report
  --skip-script                           disable script 'build.cj'
  --no-progress                           disable progress report
  --progress-brief                        display brief progress report instead of detailed one
  --progress-entries-limit                limit the entries amount displayed in the progress report."""

let TEST_USAGE_ZH: String = """
构建并运行当前模块中所有包的单元测试。
如果指定了包路径，则只测试这些包。

用法：
  cjpm test [选项] [路径1 路径2 ...]

可用选项：
  -h, --help                              显示 test 的帮助信息
  --lang <auto|zh|en>                     cjpm 消息的语言（默认：auto）
  -j, --jobs <N>                          测试过程中并行执行的任务数
  -V, --verbose                           启用详细输出
  -g                                      编译调试版本的测试
  -i, --incremental                       启用增量编译
  --no-run                                只编译，不运行测试
  --skip-build                            跳过编译，只运行测试
  --coverage                              启用覆盖率统计
  --cfg                                   启用自定义选项 'cfg'
  --module <value|"value1 value2">        指定要测试的模块，默认为当前模块
  -m, --member <value>                    指定工作空间的成员模块
  --target <value>                        针对指定的目标平台执行单元测试
  --wasm-threads                          向目标编译器传递 Wasm 线程特性
  --target-dir <value>                    指定目标目录
  --dry-run                               只打印测试，不执行
  --enable-features <value>               显式指定要启用的特性列表，以逗号分隔
  --no-feature-deduce                     禁止根据其他选项、机器属性等自动启用特性
  --filter <value>                        启用测试过滤
  --include-tags <value>                  运行带有指定标签的测试
  --exclude-tags <value>                  运行不带指定标签的测试
  --no-color                              以无颜色方式输出结果
  --random-seed <N>                       指定随机种子
  --timeout-each=%d[millis|s|m|h]         指定测试用例的默认超时时间
  --parallel <N>                          指定运行测试的工作进程数
  --show-tags                             在文本报告中打印标签
  --show-all-output                       打印所有测试用例的输出，包括已通过的用例
  --no-capture-output                     不捕获测试输出，测试执行时立即打印
  --report-path <value>                   指定报告所在目录
  --report-format <value>                 指定报告格式
  --skip-script                           禁用脚本 'build.cj'
  --no-progress                           禁用进度报告
  --progress-brief                        显示简要进度报告，而不是详细报告
  --progress-entries-limit                限制进度报告中显示的条目数量。"""

// TestCommand represents the test command
class TestCommand <: Handle {
    init(args: Array<String>) {
        this.cmdName = args[0]
        this.arguments = args[1..] // remove subcommand itself
        this.shortOptionSpec = TEST_SHORT_OPTION
        this.longOptionSpecs = TEST_LONG_OPTION
    }

    public override func printHelp(): Unit {
        println(tr(TEST_USAGE, TEST_USAGE_ZH))
        return
    }

    static func handleUnparseArgs(unparseArgs: Array<String>): Bool {
        if (unparseArgs.isEmpty()) {
            return true
        }

        if (unparseArgs.contains("-j") || unparseArgs.contains("--jobs")) {
            eprintln(tr("Error: the '-j/--jobs' option requires a positive integer argument, " +
                "its valid range is (0, 2147483647]",
                "错误：选项 '-j/--jobs' 需要一个正整数参数，有效范围为 (0, 2147483647]"))
            return false
        }

        let options = ["--filter", "--include-tags", "--exclude-tags", "--target", "--target-dir", "--enable-features",
            "--random-seed", "--timeout-each", "--parallel", "--report-path", "--report-format", "--no-progress",
            "--progress-brief", "--progress-entries-limit"]
        for (val in options) {
            if (unparseArgs.contains(val)) {
                eprintln(tr("Error: the '${val}' option needs a value", "错误：选项 '${val}' 需要一个值"))
                return false
            }
        }

        return true
    }

    public override func handleCommand(): Bool {
        let (argMap, unparseArgs) = getParseOption(this.arguments, TEST_SHORT_OPTION, TEST_LONG_OPTION)

        let testConfig = processTestCliOptions(argMap, unparseArgs) ?? return false

        doTest(unparseArgs, testConfig)
    }

    static func processTestCliOptions(argMap: HashMap<String, String>, unparseArgs: Array<String>): ?TestConfig {
        let testConfig = TestConfig()
        testConfig.isCov = getBoolOption(argMap, "--coverage")
        testConfig.noRun = getBoolOption(argMap, "--no-run")
        testConfig.showTags = getBoolOption(argMap, "--show-tags")
        testConfig.noCaptureOutput = getBoolOption(argMap, "--no-capture-output")
        testConfig.showAllOutput = getBoolOption(argMap, "--show-all-output")
        testConfig.skipBuild = getBoolOption(argMap, "--skip-build")
        testConfig.isVerbose = getBoolOption(argMap, "-V", "--verbose")
        testConfig.noColor = getBoolOption(argMap, "--no-color")
        testConfig.isDebug = getBoolOption(argMap, "-g")
        testConfig.isIncremental = getBoolOption(argMap, "-i", "--incremental")
        testConfig.dryRun = getBoolOption(argMap, "--dry-run")
        testConfig.globalConfig.isSkipScript = getBoolOption(argMap, "--skip-script")
        let noFeatureDeduce = getBoolOption(argMap, "--no-feature-deduce")

        if (!state.isExperimental && noFeatureDeduce) {
            eprintln(tr("Error: `--no-feature-deduce` is part of experimental Cangjie Multiplatform feature, please enable `experimental = true` in cjpm.toml of this project",
                "错误：`--no-feature-deduce` 属于实验性的仓颉多平台特性，请在本项目的 cjpm.toml 中设置 `experimental = true`"))
            return None
        }

        testConfig.globalConfig.noFeatureDeduce = noFeatureDeduce
        testConfig.globalConfig.enabledFeatures = handleEnableFeaturesOption(argMap)
            .inspectErr { errs => for (err in errs) { eprintln(tr("Error: ${err}", "错误：${err}")) } }
            .ok ?? return None

        let (testModule, hasTestModule) = getArgValue(argMap, "--module")
        if (hasTestModule) {
            if (testModule.isEmpty()) {
                eprintln(tr("Error: the '--module' option can't be empty", "错误：选项 '--module' 不能为空"))
                return None
            }
            testConfig.testModule = HashSet<String>(testModule.split(" "))
        }
        let (timeout, hasTimeoutEach) = getArgValue(argMap, "--timeout-each")
        if (hasTimeoutEach) {
            testConfig.timeoutEach = timeout
        }
        let (nWorkers, hasParallel) = getArgValue(argMap, "--parallel")
        if (hasParallel) {
            testConfig.nWorkers = nWorkers
        }
        let (seed, hasRandomSeed) = getArgValue(argMap, "--random-seed")
        if (hasRandomSeed) {
            testConfig.randomSeed = seed
        }

        testConfig.filters = handleFilterOption(argMap)
        testConfig.includeTags = handleTagsOption(argMap, isInclude: true)
        testConfig.excludeTags = handleTagsOption(argMap, isInclude: false)

        testConfig.targetDir = handleTargetDirOption(argMap) ?? return None

        let (reportFormat, hasReportFormat) = getArgValue(argMap, "--report-format")
        let (reportPath, hasReportPath) = getArgValue(argMap, "--report-path")

        if (hasReportFormat) {
            testConfig.reportFormat = reportFormat
        }
        if (hasReportPath) {
            testConfig.reportPath = reportPath
        }

        testConfig.isCrossCompile = handleCrossTarget(argMap) ?? return None
        testConfig.wasmThreads = handleWasmThreads(argMap, testConfig.isCrossCompile) ?? return None
        testConfig.memberModule = handleMemberOption(argMap) ?? return None
        if (!testConfig.memberModule.isEmpty() && !testConfig.testModule.isEmpty()) {
            eprintln(tr("Error: -m/--member option option conflicts with module test by '--module'",
                "错误：选项 -m/--member 与 '--module' 指定的模块测试冲突"))
            return None
        }

        if (!handleParallelSize(argMap)) {
            return None
        }
        testConfig.isSpecifiedConcurrency = getBoolOption(argMap, "-j", "--jobs")

        testConfig.isProgressReportDisabled = getBoolOption(argMap, "--no-progress")
        testConfig.isProgressReportBrief = getBoolOption(argMap, "--progress-brief")

        let (progressReportEntriesLimit, hasProgressReportEntriesLimit) = getArgValue(argMap, "--progress-entries-limit"
        )
        if (hasProgressReportEntriesLimit) {
            try {
                let limit = Int64.parse(progressReportEntriesLimit)
                testConfig.progressReportEntriesLimit = limit
            } catch (e: Exception) {
                eprintln(tr("Error: the '--progress-entries-limit' option requires a positive integer argument " +
                    "or 0 if there is no limit (default)",
                    "错误：选项 '--progress-entries-limit' 需要一个正整数参数，0 表示不限制（默认）"))
                return None
            }
        }

        if (!handleUnparseArgs(unparseArgs)) {
            return None
        }

        testConfig
    }
}

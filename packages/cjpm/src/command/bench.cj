// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.command

import cjpm.config.tr
import cjpm.implement.*

let BENCH_LONG_OPTION: Array<String> = ["filter=", "include-tags=", "exclude-tags=", "verbose", "no-run", "skip-build",
    "target=", "target-dir=", "jobs=", "no-color", "random-seed=", "member=", "report-format=", "report-path=",
    "baseline-path=", "skip-script", "module=", "incremental", "dry-run", "show-tags"]
let BENCH_SHORT_OPTION: String = "gVj:m:i"
let BENCH_USAGE: String = """
Build and run benchmarks for all packages.
If you specify some package paths, it will only execute benchmarks in those specified packages.

Usage:
  cjpm bench [option] [path1 path2 …]

Available options:
  -h, --help                              help for bench
  --lang <auto|zh|en>                     language of cjpm messages (default: auto)
  -j, --jobs <N>                          the number of jobs to spawn in parallel during the test process
  -V, --verbose                           enable verbose
  -g                                      enable compile debug version tests
  -i, --incremental                       enable incremental compilation
  --no-run                                compile, but don't run tests
  --skip-build                            skip compile, only run tests
  --cfg                                   enable the customized option 'cfg'
  --module <value|"value1 value2">        specify modules to test, default as current module
  -m, --member <value>                    specify a member module of the workspace
  --target <value>                        unittest for the given target platform
  --target-dir <value>                    specify target directory
  --dry-run                               print benchmarks without execution
  --filter <value>                        enable filter test
  --include-tags <value>                  run tests with specified tags
  --exclude-tags <value>                  run tests without specified tags
  --no-color                              enable colorless result output
  --show-tags                             print tags in text report
  --random-seed <N>                       enable random seed
  --report-path <value>                   specify path to directory of report
  --report-format <value>                 specify format of report
  --baseline-path <value>                 specify path to directory of report to compare the results with
  --skip-script                           disable script 'build.cj'."""

let BENCH_USAGE_ZH: String = """
构建并运行所有包的基准测试。
如果指定了包路径，则只运行这些包中的基准测试。

用法：
  cjpm bench [选项] [路径1 路径2 …]

可用选项：
  -h, --help                              显示 bench 的帮助信息
  --lang <auto|zh|en>                     cjpm 消息的语言（默认：auto）
  -j, --jobs <N>                          测试过程中并行执行的任务数
  -V, --verbose                           启用详细输出
  -g                                      编译调试版本的测试
  -i, --incremental                       启用增量编译
  --no-run                                只编译，不运行测试
  --skip-build                            跳过编译，只运行测试
  --cfg                                   启用自定义选项 'cfg'
  --module <value|"value1 value2">        指定要测试的模块，默认为当前模块
  -m, --member <value>                    指定工作空间的成员模块
  --target <value>                        针对指定的目标平台执行单元测试
  --target-dir <value>                    指定目标目录
  --dry-run                               只打印基准测试，不执行
  --filter <value>                        启用测试过滤
  --include-tags <value>                  运行带有指定标签的测试
  --exclude-tags <value>                  运行不带指定标签的测试
  --no-color                              以无颜色方式输出结果
  --show-tags                             在文本报告中打印标签
  --random-seed <N>                       指定随机种子
  --report-path <value>                   指定报告所在目录
  --report-format <value>                 指定报告格式
  --baseline-path <value>                 指定用于对比结果的报告所在目录
  --skip-script                           禁用脚本 'build.cj'。"""

// BenchCommand represents the bench command
class BenchCommand <: Handle {
    init(args: Array<String>) {
        this.cmdName = args[0]
        this.arguments = args[1..] // remove subcommand itself
        this.shortOptionSpec = BENCH_SHORT_OPTION
        this.longOptionSpecs = BENCH_LONG_OPTION
    }

    public override func printHelp(): Unit {
        println(tr(BENCH_USAGE, BENCH_USAGE_ZH))
        return
    }

    public override func handleCommand(): Bool {
        let (argMap, unparseArgs) = getParseOption(this.arguments, BENCH_SHORT_OPTION, BENCH_LONG_OPTION)

        let testConfig = TestCommand.processTestCliOptions(argMap, unparseArgs) ?? return false

        for (unparsed in unparseArgs) {
            for (testOption in TEST_LONG_OPTION) {
                if (unparsed.removePrefix("--").contains(testOption)) {
                    eprintln(tr("Error: the '${unparsed}' option is not supported with bench subcommand",
                        "错误：bench 子命令不支持选项 '${unparsed}'"))
                    return false
                }
            }
        }

        testConfig.isBench = true
        testConfig.noCaptureOutput = true
        testConfig.nWorkers = None

        if (let (baselinePath, true) <- getArgValue(argMap, "--baseline-path")) {
            testConfig.baselinePath = baselinePath
        }

        doTest(unparseArgs, testConfig)
    }
}

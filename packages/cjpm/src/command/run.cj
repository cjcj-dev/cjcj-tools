// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.command

import std.collection.*
import cjpm.implement.*
import cjpm.util.tr
import cjpm.config.*

let RUN_SHORT_OPTION: String = "gV"
let RUN_LONG_OPTION: Array<String> = ["verbose", "skip-build", "name=", "build-args=", "run-args=", "target-dir=", "target=",
    "skip-script", "enable-features=", "no-feature-deduce", "wasm-threads"]

class RunCommand <: Handle {
    private let RUN_USAGE: String = """
Compile and run an executable product.

Usage:
  cjpm run [option]

Available options:
  -h, --help                  help for run
  --lang <auto|zh|en>         language of cjpm messages (default: auto)
  --name <value>              name of the executable product to run, default to 'main'
  --build-args <value>        the arguments to pass to the build process
  --skip-build                skip compile, only run the executable product
  --run-args <value>          the arguments to pass to the executable product
  --target-dir <value>        specify target directory
  --target <value>            run a wasm32-wasi or wasm32-js product via Node.js
  --wasm-threads              pass the Wasm threads feature to the target compiler
  --enable-features <value>   explicitly specify comma-separated list of features to be enabled
  --no-feature-deduce         disables auto-enabling of features, deduced from other options, machine properties, etc.
  -g                          enable debug version
  -V, --verbose               enable verbose
  --skip-script               disable script 'build.cj'
  -- <values>                 pass all arguments after '--' to the executable product."""

    private let RUN_USAGE_ZH: String = """
编译并运行可执行产物。

用法：
  cjpm run [选项]

可用选项：
  -h, --help                  显示 run 的帮助信息
  --lang <auto|zh|en>         cjpm 消息的语言（默认：auto）
  --name <value>              要运行的可执行产物名称，默认为 'main'
  --build-args <value>        传递给构建过程的参数
  --skip-build                跳过编译，只运行可执行产物
  --run-args <value>          传递给可执行产物的参数
  --target-dir <value>        指定目标目录
  --target <value>            通过 Node.js 运行 wasm32-wasi 或 wasm32-js 产物
  --wasm-threads              向目标编译器传递 Wasm 线程特性
  --enable-features <value>   显式指定要启用的特性列表，以逗号分隔
  --no-feature-deduce         禁止根据其他选项、机器属性等自动启用特性
  -g                          启用调试版本
  -V, --verbose               启用详细输出
  --skip-script               禁用脚本 'build.cj'
  -- <values>                 将 '--' 之后的所有参数传递给可执行产物。"""
  

    init(args: Array<String>) {
        this.cmdName = args[0]
        this.arguments = args[1..] // remove run itself
        this.shortOptionSpec = RUN_SHORT_OPTION
        this.longOptionSpecs = RUN_LONG_OPTION
    }

    public override func printPass(): Unit {
        print(tr("\ncjpm run finished\n", "\ncjpm run 运行结束\n"))
    }

    func handleUnparseArgs(unparseArgs: Array<String>): Bool {
        if (unparseArgs.isEmpty()) {
            return true
        }

        if (unparseArgs.contains("--name")) {
            eprintln(tr("Error: the '--name' option needs a value", "错误：选项 '--name' 需要一个值"))
            return false
        }

        if (unparseArgs.contains("--build-args")) {
            eprintln(tr("Error: the '--build-args' option needs a value", "错误：选项 '--build-args' 需要一个值"))
            return false
        }

        if (unparseArgs.contains("--run-args")) {
            eprintln(tr("Error: the '--run-args' option needs a value", "错误：选项 '--run-args' 需要一个值"))
            return false
        }

        if (unparseArgs.contains("--target-dir")) {
            eprintln(tr("Error: the '--target-dir' option needs a value", "错误：选项 '--target-dir' 需要一个值"))
            return false
        }

        if (unparseArgs.contains("--enable-features")) {
            if (state.isExperimental) {
                eprintln(tr("Error: the '--enable-features' option needs a value",
                    "错误：选项 '--enable-features' 需要一个值"))
                return false
            } else {
                eprintln(tr("Error: `--enable-features` is part of experimental Cangjie Multiplatform feature, " +
                    "please enable `experimental = true` in cjpm.toml of this project",
                    "错误：`--enable-features` 属于实验性的仓颉多平台特性，请在本项目的 cjpm.toml 中设置 `experimental = true`"))
                return false
            }
        }

        eprintln(tr("Error: unknown command '${unparseArgs[0]}' for cjpm run",
            "错误：cjpm run 不支持命令 '${unparseArgs[0]}'"))
        return false
    }

    public override func printHelp(): Unit {
        println(tr(RUN_USAGE, RUN_USAGE_ZH))
        return
    }

    public override func handleCommand(): Bool {
        let allArgs = this.arguments
        var beforeRunArgs: ArrayList<String> = ArrayList<String>()
        var afterRunArgs: ArrayList<String> = ArrayList<String>()
        var isInRange: Bool = false
        for (nowArg in allArgs) {
            if (nowArg == "--" && !isInRange) {
                isInRange = true
                continue    
            }

            if (!isInRange) {
                beforeRunArgs.add(nowArg)
            } else {
                afterRunArgs.add(nowArg)
            }
        }
        let (argMap, unparseArgs) = getParseOption(beforeRunArgs.toArray(), RUN_SHORT_OPTION, RUN_LONG_OPTION)

        if (!handleUnparseArgs(unparseArgs)) {
            return false
        }

        let runConfig = RunConfig()
        runConfig.isVerbose = getBoolOption(argMap, "-V", "--verbose")
        runConfig.isDebug = getBoolOption(argMap, "-g")
        runConfig.skipBuild = getBoolOption(argMap, "--skip-build")
        runConfig.buildArgs = getArgValue(argMap, "--build-args")[0]
        runConfig.runArgs = getArgValue(argMap, "--run-args")[0]
        let (val, succ) = getArgValue(argMap, "--enable-features")
        if (!state.isExperimental && succ) {
            eprintln(tr("Error: `--enable-features` is part of experimental Cangjie Multiplatform feature, " +
                "please enable `experimental = true` in cjpm.toml of this project",
                "错误：`--enable-features` 属于实验性的仓颉多平台特性，请在本项目的 cjpm.toml 中设置 `experimental = true`"))
            return false
        }
        runConfig.enableFeatures = val
        runConfig.newRunArgs = afterRunArgs
        runConfig.globalConfig.isSkipScript = getBoolOption(argMap, "--skip-script")
        runConfig.globalConfig.noFeatureDeduce = getBoolOption(argMap, "--no-feature-deduce")
        if (!state.isExperimental && runConfig.globalConfig.noFeatureDeduce) {
            eprintln(tr("Error: `--no-feature-deduce` is part of experimental Cangjie Multiplatform feature, " +
                "please enable `experimental = true` in cjpm.toml of this project",
                "错误：`--no-feature-deduce` 属于实验性的仓颉多平台特性，请在本项目的 cjpm.toml 中设置 `experimental = true`"))
            return false
        }

        let (runName, nameFlag) = getArgValue(argMap, "--name")
        if (nameFlag) {
            if (runName.isEmpty()) {
                eprintln(tr("Error: the name of the executable product can't be empty",
                    "错误：可执行产物的名称不能为空"))
                return false
            }
            if (!isValidExecutableName(runName)) {
                eprintln(tr("Error: the '--name' option expects a valid executable name, e.g. '${EXAMPLE_OUTPUT_NAME}'",
                    "错误：选项 '--name' 需要有效的可执行文件名，例如 '${EXAMPLE_OUTPUT_NAME}'"))
                return false
            }
            runConfig.name = runName
        }

        if (let Some(dir) <- handleTargetDirOption(argMap)) {
            runConfig.targetPath = dir
        } else {
            return false
        }

        let isCrossCompile = handleCrossTarget(argMap) ?? return false
        runConfig.wasmThreads = handleWasmThreads(argMap, isCrossCompile) ?? return false
        if (isCrossCompile) {
            if (!isWasmCrossCompile()) {
                eprintln(tr("Error: 'cjpm run --target' supports wasm32-wasi and wasm32-js targets, " +
                    "got '${crossCompileTarget}'",
                    "错误：'cjpm run --target' 仅支持 wasm32-wasi 和 wasm32-js 目标平台，实际为 '${crossCompileTarget}'"))
                return false
            }
            runConfig.target = crossCompileTarget
        }

        if (!execPreRun(runConfig)) {
            return false
        }

        return doRun(runConfig)
    }
}

func execPreRun(runConfig: RunConfig): Bool {
    if (runConfig.skipBuild) {
        return true
    }

    let buildOption = ArrayList<String>()
    buildOption.add("build")
    buildOption.add(all: extractOptionByString(runConfig.buildArgs))
    buildOption.add("-i")
    if (runConfig.isDebug) {
        buildOption.add("-g")
    }
    if (runConfig.isVerbose) {
        buildOption.add("-V")
    }
    if (!runConfig.enableFeatures.isEmpty()) {
        if (state.isExperimental) {
            buildOption.add("--enable-features=${runConfig.enableFeatures}")
        } else {
            eprintln(tr("Error: `--enable-features` is part of experimental Cangjie Multiplatform feature, " +
                "please enable `experimental = true` in cjpm.toml of this project",
                "错误：`--enable-features` 属于实验性的仓颉多平台特性，请在本项目的 cjpm.toml 中设置 `experimental = true`"))
            return false
        }
    }
    if (!runConfig.targetPath.isEmpty()) {
        buildOption.add("--target-dir=${runConfig.targetPath}")
    }
    if (!runConfig.target.isEmpty()) {
        buildOption.add("--target=${runConfig.target}")
    }
    if (runConfig.wasmThreads) {
        buildOption.add("--wasm-threads")
    }
    if (runConfig.globalConfig.isSkipScript) {
        buildOption.add("--skip-script")
    }
    if (runConfig.globalConfig.noFeatureDeduce) {
        buildOption.add("--no-feature-deduce")
    }

    let cmdHandler = CommandFactory().createCommandHandler(buildOption.toArray())
    if (hasHelpCommand(cmdHandler)) {
        return true
    }
    return cmdHandler.handleCommand()
}

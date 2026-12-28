// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.command

import std.collection.*
import std.convert.*
import std.regex.*
import cjpm.implement.*
import cjpm.util.tr
import cjpm.config.*

let BUILD_LONG_OPTION: Array<String> = ["verbose", "coverage", "output=", "target=", "enable-features=",
    "plugin-target=", "plugin=", "plugin-option=",
    "export-compile-commands=", "no-feature-deduce", "incremental", "target-dir=", "jobs=", "lint", "mock", "member=",
    "skip-script", "wasm-threads", "opt-level=", "override-compile-option=", "link-option=", "override-link-option=",
    "freestanding", "runtime-abi=", "target-features=", "wasm-async", "wasm-jspi", "wasm-stack-switching",
    "wasm-wide-arithmetic", "wasm-fp16", "wasm-wit=", "wasm-world=", "wasm-adapter=", "diff-opt", "pgo-gen=", "pgo-use="]
let BUILD_SHORT_OPTION: String = "Vo:gij:lm:"
let BUILD_USAGE: String = """
Compile a local module and all of its dependencies.

Usage:
  cjpm build [option]

Available options:
  -h, --help                    help for build
  --lang <auto|zh|en>           language of cjpm messages (default: auto)
  -i, --incremental             enable incremental compilation
  -j, --jobs <N>                the number of jobs to spawn in parallel during the build process
  -V, --verbose                 enable verbose
  -g                            enable compile debug version target
  --coverage                    enable coverage
  --cfg                         enable the customized option 'cfg'
  --enable-features <value>     explicitly specify comma-separated list of features to be enabled
  --no-feature-deduce           disables auto-enabling of features, deduced from other options, machine properties, etc.
  -m, --member <value>          specify a member module of the workspace
  --plugin <path>               load a compiler plugin (repeatable)
  --plugin-option <id:key=value>  set a compiler plugin option (repeatable)
  --plugin-target <native|wasm>  override the compiler plugin build target
  --target <value>              generate code for the given target platform
  --wasm-threads                pass the Wasm threads feature to the target compiler
  --freestanding                build without the implicit prelude and reflection metadata
  --runtime-abi=<value>         runtime ABI: legacy-c or cangjie
  --target-features=<value>     CPU features of the target, for example +sse4.2,-avx
  --wasm-async                  use the async component ABI (wasm32-wasip3 only)
  --wasm-jspi                   use JavaScript Promise Integration
  --wasm-stack-switching        use Wasm stack switching
  --wasm-wide-arithmetic        use Wasm wide arithmetic
  --wasm-fp16                   use Wasm half-precision instructions
  --wasm-wit=<value>            WIT file or directory of the component (wasm32-wasip2 and wasm32-wasip3)
  --wasm-world=<value>          WIT world of the component, requires --wasm-wit
  --wasm-adapter=<value>        Preview 1 adapter module of the component
  --diff-opt                    enable differential optimization
  --pgo-gen[=<value>]           instrument the product to generate a profile
  --pgo-use=<value>             optimize with the given profile
  --target-dir <value>          specify target directory
  -o, --output <value>          specify product name when compiling an executable file
  -l, --lint                    enable cjlint code check
  --mock                        enable support of mocking classes in tests
  --export-compile-commands <file>  write the selected compilation database after success
  --opt-level <level>           override optimization level (0, 1, 2, 3, s, z)
  --override-compile-option <value>  append extra compiler options to all packages
  --link-option <value>         append extra linker options to target link steps
  --override-link-option <value>  replace package/target linker options for target link steps
  --skip-script                 disable script 'build.cj'."""

let BUILD_USAGE_ZH: String = """
编译本地模块及其所有依赖。

用法：
  cjpm build [选项]

可用选项：
  -h, --help                    显示 build 的帮助信息
  --lang <auto|zh|en>           cjpm 消息的语言（默认：auto）
  -i, --incremental             启用增量编译
  -j, --jobs <N>                构建过程中并行执行的任务数
  -V, --verbose                 启用详细输出
  -g                            编译调试版本的目标产物
  --coverage                    启用覆盖率统计
  --cfg                         启用自定义选项 'cfg'
  --enable-features <value>     显式指定要启用的特性列表，以逗号分隔
  --no-feature-deduce           禁止根据其他选项、机器属性等自动启用特性
  -m, --member <value>          指定工作空间的成员模块
  --plugin <path>               加载编译器插件（可重复）
  --plugin-option <id:key=value>  设置编译器插件选项（可重复）
  --plugin-target <native|wasm>  覆盖编译器插件的构建目标
  --target <value>              为指定的目标平台生成代码
  --wasm-threads                向目标编译器传递 Wasm 线程特性
  --freestanding                构建时不使用隐式 prelude 和反射元数据
  --runtime-abi=<value>         运行时 ABI：legacy-c 或 cangjie
  --target-features=<value>     目标平台的 CPU 特性，例如 +sse4.2,-avx
  --wasm-async                  使用异步组件 ABI（仅限 wasm32-wasip3）
  --wasm-jspi                   使用 JavaScript Promise 集成
  --wasm-stack-switching        使用 Wasm 栈切换
  --wasm-wide-arithmetic        使用 Wasm 宽位算术
  --wasm-fp16                   使用 Wasm 半精度指令
  --wasm-wit=<value>            组件的 WIT 文件或目录（wasm32-wasip2 和 wasm32-wasip3）
  --wasm-world=<value>          组件的 WIT world，需要 --wasm-wit
  --wasm-adapter=<value>        组件的 Preview 1 适配器模块
  --diff-opt                    启用差分优化
  --pgo-gen[=<value>]           对产物插桩以生成性能剖析数据
  --pgo-use=<value>             使用指定的性能剖析数据进行优化
  --target-dir <value>          指定目标目录
  -o, --output <value>          编译可执行文件时指定产物名称
  -l, --lint                    启用 cjlint 代码检查
  --mock                        启用测试中的类 mock 支持
  --export-compile-commands <file>  构建成功后写入所选的编译数据库
  --opt-level <level>           覆盖优化级别（0、1、2、3、s、z）
  --override-compile-option <value>  为所有包追加编译选项
  --link-option <value>         为目标链接步骤追加链接选项
  --override-link-option <value>  替换目标链接步骤中的包/目标链接选项
  --skip-script                 禁用脚本 'build.cj'。"""
let REGEXP_OUTPUT_NAME = "^([a-zA-Z]+[-._a-zA-Z0-9]*)$"
@When[os == "Windows"]
let EXAMPLE_OUTPUT_NAME = "main.exe"
@When[os != "Windows"]
let EXAMPLE_OUTPUT_NAME = "main"

// BuildCommand represents the build command
class BuildCommand <: Handle {
    init(args: Array<String>) {
        this.cmdName = args[0]
        this.arguments = args[1..] // remove build itself
        this.shortOptionSpec = BUILD_SHORT_OPTION
        this.longOptionSpecs = BUILD_LONG_OPTION
    }

    public override func printHelp(): Unit {
        println(tr(BUILD_USAGE, BUILD_USAGE_ZH))
        return
    }

    // Check output name for the executable file.
    func outputNameCheck(name: String, buildConfig: BuildConfig): Bool {
        if (name.size == 0) {
            eprintln(tr("Error: the '--output' option needs a value", "错误：选项 '--output' 需要一个值"))
            return false
        }
        var matched = Regex(REGEXP_OUTPUT_NAME)
        match (matched.find(name)) {
            case Some(_) =>
                buildConfig.exeName = name
                return true
            case None => eprintln(tr("Error: the output name '${name}' is wrong, the example is '${EXAMPLE_OUTPUT_NAME}'",
                "错误：输出名称 '${name}' 不正确，示例：'${EXAMPLE_OUTPUT_NAME}'"))
        }
        return false
    }

    func handleOutputName(argMap: HashMap<String, String>, buildConfig: BuildConfig): Bool {
        let (newName, nameFlag) = getArgValue(argMap, "--output", "-o")
        if (nameFlag) {
            if (!outputNameCheck(newName, buildConfig)) {
                return false
            }
        }
        return true
    }

    func handleUnparseArgs(unparseArgs: Array<String>, buildConfig: BuildConfig): Bool {
        if (unparseArgs.isEmpty()) {
            return true
        }

        if (unparseArgs.contains("-j") || unparseArgs.contains("--jobs")) {
            eprintln(tr("Error: the '-j/--jobs' option requires a positive integer argument, " +
                "its valid range is (0, 2147483647]",
                "错误：选项 '-j/--jobs' 需要一个正整数参数，有效范围为 (0, 2147483647]"))
            return false
        }

        let options = ["-o", "--output", "--target", "--plugin-target", "--plugin", "--plugin-option",
            "--target-dir", "--export-compile-commands", "-m", "--member",
            "--opt-level", "--override-compile-option", "--link-option", "--override-link-option", "--runtime-abi", "--target-features",
            "--wasm-wit", "--wasm-world", "--wasm-adapter", "--pgo-use"]
        for (val in options) {
            if (unparseArgs.contains(val)) {
                eprintln(tr("Error: the '${val}' option needs a value", "错误：选项 '${val}' 需要一个值"))
                return false
            }
        }

        for (arg in unparseArgs) {
            if (!arg.startsWith("--")) {
                eprintln(tr("Error: unknown command '${arg}' for cjpm build",
                    "错误：cjpm build 不支持命令 '${arg}'"))
                return false
            }
            let option: String = arg[2..] // remove -- prefix
            if (!customizedOptionCheck(option, "")) {
                return false
            }
            buildConfig.customizedOption.add(option)
        }

        return true
    }

    public override func handleCommand(): Bool {
        if (this.arguments.size == 0) {
            let buildConfig = BuildConfig()
            buildConfig.globalConfig.resolveType = RESOLVE_BUILD
            buildConfig.globalConfig.isPureBuild = true
            return doTopLevelBuild(buildConfig)
        }

        let values = ArrayList<(String, String)>()
        let (argMap, unparseArgs) = getParseOption(this.arguments, BUILD_SHORT_OPTION, BUILD_LONG_OPTION, values: values)
        let buildConfig = BuildConfig()
        let (database, databaseSet) = getArgValue(argMap, "--export-compile-commands")
        if (databaseSet) {
            if (database.isEmpty()) { eprintln(tr("Error: empty compilation database path",
                "错误：编译数据库路径为空")); return false }
            buildConfig.exportCompileCommands = database
        }
        buildConfig.isVerbose = getBoolOption(argMap, "-V", "--verbose")
        buildConfig.isIncremental = getBoolOption(argMap, "-i", "--incremental")
        buildConfig.isCov = getBoolOption(argMap, "--coverage")
        buildConfig.isDebug = getBoolOption(argMap, "-g")
        buildConfig.isLint = getBoolOption(argMap, "-l", "--lint")
        buildConfig.mockSupported = getBoolOption(argMap, "--mock")
        buildConfig.globalConfig.isSkipScript = getBoolOption(argMap, "--skip-script")
        buildConfig.globalConfig.enabledFeatures = handleEnableFeaturesOption(argMap)
            .inspectErr { errs => for (err in errs) { eprintln(tr("Error: ${err}", "错误：${err}")) } }
            .ok ?? return false
        buildConfig.globalConfig.noFeatureDeduce = getBoolOption(argMap, "--no-feature-deduce")
        if (!handleOutputName(argMap, buildConfig)) {
            return false
        }

        if (let Some(dir) <- handleTargetDirOption(argMap)) {
            buildConfig.targetDir = dir
        } else {
            return false
        }

        if (!handlePluginTarget(argMap, buildConfig) || !handlePluginFlags(values, buildConfig)) { return false }
        buildConfig.isCrossCompile = handleCrossTarget(argMap) ?? return false
        buildConfig.wasmThreads = handleWasmThreads(argMap, buildConfig.isCrossCompile) ?? return false
        buildConfig.compilerFlags = handleCompilerFlags(argMap, buildConfig.isCrossCompile) ?? return false

        if (!handleParallelSize(argMap)) {
            return false
        }

        if (!handleOptLevelOption(argMap, buildConfig)) {
            return false
        }

        if (!handleOverrideCompileOption(argMap, buildConfig)) {
            return false
        }

        if (!handleLinkOption(argMap, buildConfig)) {
            return false
        }

        if (!handleOverrideLinkOption(argMap, buildConfig)) {
            return false
        }

        if (let Some(val) <- handleMemberOption(argMap)) {
            buildConfig.memberModule = val
        } else {
            return false
        }

        if (!handleUnparseArgs(unparseArgs, buildConfig)) {
            return false
        }

        buildConfig.globalConfig.isVerbose = buildConfig.isVerbose
        buildConfig.globalConfig.isDebug = buildConfig.isDebug
        buildConfig.globalConfig.isCross = buildConfig.isCrossCompile
        buildConfig.globalConfig.isIncremental = buildConfig.isIncremental
        buildConfig.globalConfig.resolveType = RESOLVE_BUILD
        buildConfig.globalConfig.isPureBuild = true

        return doTopLevelBuild(buildConfig)
    }
}

public func handleParallelSize(argMap: HashMap<String, String>): Bool {
    let (sizeStr, sizeFlag) = getArgValue(argMap, "-j", "--jobs")
    if (sizeFlag) {
        var size: Int32 = 0
        try {
            size = Int32.parse(sizeStr)
        } catch (e: Exception) {
            eprintln(tr("Error: the '-j/--jobs' option requires a positive integer argument, " +
                "its valid range is (0, 2147483647]",
                "错误：选项 '-j/--jobs' 需要一个正整数参数，有效范围为 (0, 2147483647]"))
            return false
        }

        if (size <= 0) {
            eprintln(tr("Error: the '-j/--jobs' option requires a positive integer argument, " +
                "its valid range is (0, 2147483647]",
                "错误：选项 '-j/--jobs' 需要一个正整数参数，有效范围为 (0, 2147483647]"))
            return false
        } else {
            let newSize = Int64(size)
            if (newSize > 2 * getCpus()) {
                println(
                    tr("Warning: the number of jobs '-j${newSize}' exceeds limit '${2 * getCpus()}', the number of jobs will be set to '-j${2 * getCpus()}'",
                        "警告：任务数 '-j${newSize}' 超过上限 '${2 * getCpus()}'，任务数将设置为 '-j${2 * getCpus()}'")
                )
                maxParallelSize = 2 * getCpus()
            } else {
                maxParallelSize = newSize
            }
            return true
        }
    }
    return true
}

public func handleOptLevelOption(argMap: HashMap<String, String>, buildConfig: BuildConfig): Bool {
    let (level, flag) = getArgValue(argMap, "--opt-level")
    if (!flag) {
        return true
    }
    match (level) {
        case "0" | "1" | "2" | "3" | "s" | "z" =>
            buildConfig.cliOptLevel = Some(level)
            return true
        case _ =>
            eprintln(tr("Error: the '--opt-level' option must be one of 0, 1, 2, 3, s, z",
                "错误：选项 '--opt-level' 的取值必须是 0、1、2、3、s、z 之一"))
            return false
    }
}

public func handleOverrideCompileOption(argMap: HashMap<String, String>, buildConfig: BuildConfig): Bool {
    let (raw, flag) = getArgValue(argMap, "--override-compile-option")
    if (!flag) {
        return true
    }
    if (!checkCliEnvVars(raw, "--override-compile-option")) {
        return false
    }
    let expanded = replaceEnvVars(raw)
    if (!safeCheck(expanded, "--override-compile-option")) {
        return false
    }
    buildConfig.cliOverrideCompileOption = fixCompileOption(expanded, "--override-compile-option")
    return true
}

public func handleLinkOption(argMap: HashMap<String, String>, buildConfig: BuildConfig): Bool {
    let (raw, flag) = getArgValue(argMap, "--link-option")
    if (!flag) {
        return true
    }
    if (!checkCliEnvVars(raw, "--link-option")) {
        return false
    }
    let expanded = replaceEnvVars(raw.replace(#"${ORIGIN}"#, "$ORIGIN"))
    if (!verifyLinkOption(expanded, "--link-option")) {
        return false
    }
    buildConfig.cliLinkOption = expanded
    return true
}

public func handleOverrideLinkOption(argMap: HashMap<String, String>, buildConfig: BuildConfig): Bool {
    let (raw, flag) = getArgValue(argMap, "--override-link-option")
    if (!flag) {
        return true
    }
    if (!checkCliEnvVars(raw, "--override-link-option")) {
        return false
    }
    let expanded = replaceEnvVars(raw.replace(#"${ORIGIN}"#, "$ORIGIN"))
    if (!verifyLinkOption(expanded, "--override-link-option")) {
        return false
    }
    buildConfig.cliOverrideLinkOption = Some(expanded)
    return true
}

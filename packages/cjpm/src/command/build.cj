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
import cjpm.config.*

let BUILD_LONG_OPTION: Array<String> = ["verbose", "coverage", "output=", "target=", "enable-features=",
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
  -i, --incremental             enable incremental compilation
  -j, --jobs <N>                the number of jobs to spawn in parallel during the build process
  -V, --verbose                 enable verbose
  -g                            enable compile debug version target
  --coverage                    enable coverage
  --cfg                         enable the customized option 'cfg'
  --enable-features <value>     explicitly specify comma-separated list of features to be enabled
  --no-feature-deduce           disables auto-enabling of features, deduced from other options, machine properties, etc.
  -m, --member <value>          specify a member module of the workspace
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
        println(BUILD_USAGE)
        return
    }

    // Check output name for the executable file.
    func outputNameCheck(name: String, buildConfig: BuildConfig): Bool {
        if (name.size == 0) {
            eprintln("Error: the '--output' option needs a value")
            return false
        }
        var matched = Regex(REGEXP_OUTPUT_NAME)
        match (matched.find(name)) {
            case Some(_) =>
                buildConfig.exeName = name
                return true
            case None => eprintln("Error: the output name '${name}' is wrong, the example is '${EXAMPLE_OUTPUT_NAME}'")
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
            eprintln("Error: the '-j/--jobs' option requires a positive integer argument, " +
                "its valid range is (0, 2147483647]")
            return false
        }

        let options = ["-o", "--output", "--target", "--target-dir", "--export-compile-commands", "-m", "--member",
            "--opt-level", "--override-compile-option", "--link-option", "--override-link-option", "--runtime-abi", "--target-features",
            "--wasm-wit", "--wasm-world", "--wasm-adapter", "--pgo-use"]
        for (val in options) {
            if (unparseArgs.contains(val)) {
                eprintln("Error: the '${val}' option needs a value")
                return false
            }
        }

        for (arg in unparseArgs) {
            if (!arg.startsWith("--")) {
                eprintln("Error: unknown command '${arg}' for cjpm build")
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

        let (argMap, unparseArgs) = getParseOption(this.arguments, BUILD_SHORT_OPTION, BUILD_LONG_OPTION)
        let buildConfig = BuildConfig()
        let (database, databaseSet) = getArgValue(argMap, "--export-compile-commands")
        if (databaseSet) {
            if (database.isEmpty()) { eprintln("Error: empty compilation database path"); return false }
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
            .inspectErr { errs => for (err in errs) { eprintln("Error: ${err}") } }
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
            eprintln("Error: the '-j/--jobs' option requires a positive integer argument, " +
                "its valid range is (0, 2147483647]")
            return false
        }

        if (size <= 0) {
            eprintln("Error: the '-j/--jobs' option requires a positive integer argument, " +
                "its valid range is (0, 2147483647]")
            return false
        } else {
            let newSize = Int64(size)
            if (newSize > 2 * getCpus()) {
                println(
                    "Warning: the number of jobs '-j${newSize}' exceeds limit '${2 * getCpus()}', the number of jobs will be set to '-j${2 * getCpus()}'"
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
            eprintln("Error: the '--opt-level' option must be one of 0, 1, 2, 3, s, z")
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

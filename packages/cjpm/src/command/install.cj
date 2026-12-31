// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.command

import std.collection.*
import std.fs.*
import std.regex.*
import cjpm.implement.*
import cjpm.util.tr
import cjpm.config.*

let INSTALL_USAGE: String = """
Install a Cangjie binary.

Usage:
  cjpm install [option] [name-version]

Arguments:
  name-version              select module with specified name and version from cangjie repository, e.g., aoo-1.0.0

Available option:
  -h, --help                help for install
  --lang <auto|zh|en>       language of cjpm messages (default: auto)
  -V, --verbose             enable verbose
  -m, --member <value>      specify a member module of the workspace
  -g                        enable install debug version target
  --path <value>            specify path of source module, default as current path
  --root <value>            specify path of installed binary
  --git <value>             specify url of installed git module
  --branch <value>          specify branch of installed git module
  --tag <value>             specify tag of installed git module
  --commit <value>          specify commit ID of installed git module
  -j, --jobs <N>            the number of jobs to spawn in parallel during the build process
  --cfg                     enable the customized option 'cfg'
  --target-dir <value>      specify target directory
  --name <value>            specify product name to install, default to install all products
  --skip-build              install binary in target directory directly without building
  --list                    list all installed modules and their versions
  --skip-script             disable script 'build.cj'."""

let INSTALL_USAGE_ZH: String = """
安装仓颉二进制。

用法：
  cjpm install [选项] [名称-版本]

参数：
  名称-版本                 从仓颉仓库中选择指定名称和版本的模块，例如 aoo-1.0.0

可用选项：
  -h, --help                显示 install 的帮助信息
  --lang <auto|zh|en>       cjpm 消息的语言（默认：auto）
  -V, --verbose             启用详细输出
  -m, --member <value>      指定工作空间的成员模块
  -g                        安装调试版本的目标产物
  --path <value>            指定源模块的路径，默认为当前路径
  --root <value>            指定二进制的安装路径
  --git <value>             指定要安装的 git 模块的 URL
  --branch <value>          指定要安装的 git 模块的分支
  --tag <value>             指定要安装的 git 模块的标签
  --commit <value>          指定要安装的 git 模块的提交 ID
  -j, --jobs <N>            构建过程中并行执行的任务数
  --cfg                     启用自定义选项 'cfg'
  --target-dir <value>      指定目标目录
  --name <value>            指定要安装的产物名称，默认安装所有产物
  --skip-build              不构建，直接安装目标目录中的二进制
  --list                    列出所有已安装的模块及其版本
  --skip-script             禁用脚本 'build.cj'。"""

let SKIP_BUILD_WARNING = "Warning: cannot skip building while installing binary from Git or repository, " +
    "--skip-build will be ignored"
let INSTALL_TYPE_CONFLICT = "Error: cjpm install can have at most one type of configuration " +
    "between name-version(from repository), --git(from git) and --path(local project)"
let INSTALL_TYPE_CONFLICT_ZH = "错误：cjpm install 只能在名称-版本（来自仓库）、--git（来自 git）和 --path（本地项目）中选择一种配置"
let INSTALL_SHORT_OPTION: String = "Vm:gj:"
let INSTALL_LONG_OPTION: Array<String> = ["verbose", "member=", "path=", "root=", "git=", "branch=", "tag=",
    "commit=", "jobs=", "target-dir=", "skip-build", "list", "name=", "skip-script"]

// UTF mode makes the Unicode space and Han properties apply to code points.
let INVALID_BINARY_NAME_CHAR = Regex("(*UTF)[/\\\\:：\\p{Zs}\\p{Han}]")

func isInstallBinaryName(name: String): Bool {
    // Workspace builds on Unix publish organization-qualified binaries.
    if (PATH_SPLIT_CHAR == "/" && name.contains("::")) {
        return isValidExecutableName(name)
    }
    if (name.isEmpty() || name == "." || name == ".." || INVALID_BINARY_NAME_CHAR.find(name).isSome()) {
        return false
    }
    return PATH_SPLIT_CHAR != "\\" || !name.endsWith(".")
}

class InstallCommand <: Handle {
    public var installConfig: InstallConfig = InstallConfig()

    init(args: Array<String>) {
        this.cmdName = args[0]
        this.arguments = args[1..]
        this.shortOptionSpec = INSTALL_SHORT_OPTION
        this.longOptionSpecs = INSTALL_LONG_OPTION
    }

    public override func printHelp(): Unit {
        println(tr(INSTALL_USAGE, INSTALL_USAGE_ZH))
        return
    }

    public override func printPass(): Unit {
        if (!this.installConfig.list) {
            println(tr("cjpm install success", "cjpm install 成功"))
        }
    }

    func handleUnparseArgs(unparseArgs: Array<String>): Bool {
        if (unparseArgs.isEmpty()) {
            return true
        }

        if (unparseArgs.contains("-j") || unparseArgs.contains("--jobs")) {
            eprintln(tr("Error: the '-j/--jobs' option requires a positive integer argument, " +
                "its valid range is (0, 2147483647]",
                "错误：选项 '-j/--jobs' 需要一个正整数参数，有效范围为 (0, 2147483647]"))
            return false
        }

        let options = ["--target-dir", "-m", "--member", "--path", "--root",
            "--git", "--branch", "--tag", "--commit", "--name"]
        for (val in options) {
            if (unparseArgs.contains(val)) {
                eprintln(tr("Error: the '${val}' option needs a value", "错误：选项 '${val}' 需要一个值"))
                return false
            }
        }

        for (arg in unparseArgs) {
            if (!arg.startsWith("--")) {
                if (handleNameVersion(this.installConfig, arg)) {
                    continue
                }
                return false
            }
            let option: String = arg[2..] // remove -- prefix
            if (!customizedOptionCheck(option, "")) {
                return false
            }
            this.installConfig.customizedOption.add(option)
        }

        return true
    }

    func handleRoot(argMap: HashMap<String, String>, unparseArgs: Array<String>): Bool {
        if (unparseArgs.contains("--root")) {
            eprintln(tr("Error: the '--root' option needs a value", "错误：选项 '--root' 需要一个值"))
            return false
        }
        let (rootPath, rootFlag) = getArgValue(argMap, "--root")
        if (rootFlag) {
            if (rootPath.isEmpty()) {
                eprintln(tr("Error: the '--root' option cannot be empty", "错误：选项 '--root' 不能为空"))
                return false
            }
            this.installConfig.root = rootPath
        } else {
            this.installConfig.root = Path(DEFAULT_CONFIG_LOCATION).join(".cjpm").toString()
        }
        return true
    }

    func handleArgs(argMap: HashMap<String, String>): Bool {
        let (path, pathFlag) = getArgValue(argMap, "--path")
        let (_, jobsFlag) = getArgValue(argMap, "-j", "--jobs")
        let (name, nameFlag) = getArgValue(argMap, "--name")
        if (nameFlag && !isInstallBinaryName(name)) {
            eprintln(tr("Error: the '--name' option expects a valid binary name", "错误：选项 '--name' 需要有效的二进制文件名"))
            return false
        }
        let (git, gitFlag) = getArgValue(argMap, "--git")
        let (branch, branchFlag) = getArgValue(argMap, "--branch")
        let (tag, tagFlag) = getArgValue(argMap, "--tag")
        let (commit, commitFlag) = getArgValue(argMap, "--commit")
        this.installConfig.skipBuild = getBoolOption(argMap, "--skip-build")
        this.installConfig.verbose = getBoolOption(argMap, "-V", "--verbose")
        this.installConfig.debug = getBoolOption(argMap, "-g")
        this.installConfig.globalConfig.isSkipScript = getBoolOption(argMap, "--skip-script")

        if (!handleInstallType(pathFlag, gitFlag)) {
            return false
        }

        if (!gitFlag && (branchFlag || tagFlag || commitFlag)) {
            eprintln(tr("Warning: --branch, --tag and --commit will be ignored without --git",
                "警告：未指定 --git 时，--branch、--tag 和 --commit 将被忽略"))
        }

        handleSkipBuild(jobsFlag)

        match (this.installConfig.installType) {
            case InstallType.Local => this.installConfig.localPath = path
            case InstallType.Git =>
                this.installConfig.gitConfig.url = git
                this.installConfig.gitConfig.branch = branch
                this.installConfig.gitConfig.tag = tag
                this.installConfig.gitConfig.commitId = commit
            case _ => ()
        }

        this.installConfig.installName = name

        return true
    }

    func handleInstallType(pathFlag: Bool, gitFlag: Bool): Bool {
        match (this.installConfig.installType) {
            case InstallType.Default =>
                if (pathFlag && gitFlag) {
                    eprintln(tr(INSTALL_TYPE_CONFLICT, INSTALL_TYPE_CONFLICT_ZH))
                    return false
                }
                if (gitFlag) {
                    this.installConfig.installType = InstallType.Git
                } else {
                    this.installConfig.installType = InstallType.Local
                }
            case InstallType.Repo =>
                if (pathFlag || gitFlag) {
                    eprintln(tr(INSTALL_TYPE_CONFLICT, INSTALL_TYPE_CONFLICT_ZH))
                    return false
                }
            case _ => ()
        }
        return true
    }

    func handleSkipBuild(jobsFlag: Bool): Unit {
        if (this.installConfig.skipBuild) {
            match (this.installConfig.installType) {
                case InstallType.Local =>
                    if (jobsFlag || !this.installConfig.customizedOption.isEmpty()) {
                        eprintln(tr("Warning: configuration of building will be ignored with --skip-build",
                            "警告：使用 --skip-build 时，构建配置将被忽略"))
                    }
                case InstallType.Default => ()
                case _ =>
                    eprintln(tr(SKIP_BUILD_WARNING,
                        "警告：从 Git 或仓库安装二进制时无法跳过构建，--skip-build 将被忽略"))
                    this.installConfig.skipBuild = false
            }
        }
    }

    public override func handleCommand(): Bool {
        let (argMap, unparseArgs) = getParseOption(this.arguments, INSTALL_SHORT_OPTION, INSTALL_LONG_OPTION)

        if (!handleRoot(argMap, unparseArgs)) {
            return false
        }

        if (getBoolOption(argMap, "--list")) {
            this.installConfig.list = true
            doInstallList(this.installConfig.root)
            return true
        }

        if (!handleUnparseArgs(unparseArgs)) {
            return false
        }

        if (!handleParallelSize(argMap)) {
            return false
        }

        if (let Some(val) <- handleMemberOption(argMap)) {
            this.installConfig.memberModule = val
        } else {
            return false
        }

        if (!handleArgs(argMap)) {
            return false
        }

        let (_, targetDirFlag) = getArgValue(argMap, "--target-dir")
        match (this.installConfig.installType) {
            case InstallType.Local =>
                if (let Some(dir) <- handleTargetDirOption(argMap)) {
                    this.installConfig.targetDir = dir
                } else {
                    return false
                }
            case InstallType.Git =>
                if (targetDirFlag) {
                    eprintln(tr("Warning: --target-dir will be ignored with --git",
                        "警告：使用 --git 时，--target-dir 将被忽略"))
                }
            case InstallType.Repo =>
                if (targetDirFlag) {
                    eprintln(tr("Warning: --target-dir will be ignored when installing central repository modules",
                        "警告：安装中心仓模块时，--target-dir 将被忽略"))
                }
            case _ => ()
        }

        return doInstall(this.installConfig)
    }
}

func handleNameVersion(installConfig: InstallConfig, arg: String): Bool {
    if (nameVersionCheck(arg)) {
        installConfig.artifacts.add(arg)
        installConfig.installType = InstallType.Repo
        return true
    }
    if (arg.contains("-")) {
        eprintln(tr("Error: repo argument ${arg} is wrong, the example is '${EXAMPLE_NAME_VERSION}'",
            "错误：仓库参数 ${arg} 不正确，示例：'${EXAMPLE_NAME_VERSION}'"))
        return false
    }
    eprintln(tr("Error: unknown command '${arg}' for cjpm install", "错误：cjpm install 不支持命令 '${arg}'"))
    return false
}

// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.command

import cjpm.implement.*
import cjpm.util.tr
import cjpm.config.*

let DEFAULT_INIT_TYPE: OutputType = Exe
let INIT_LONG_OPTION: Array<String> = ["name=", "path=", "type=", "workspace", "experimental"]
let INIT_USAGE: String = """
Initialize a new cangjie module.
This command creates "cjpm.toml" file, along with the necessary project directory "src".
If the '--workspace' option is specified, only the default configuration file for a workspace will be initialized.

Usage:
  cjpm init [option]

Available options:
  -h, --help                           help for init
  --lang <auto|zh|en>                  language of cjpm messages (default: auto)
  --workspace                          initialize a workspace's default configuration file
  --name <value>                       specify root package name, default as current directory name
  --path <value>                       specify path to create the module, default as current directory
  --type=<executable|static|dynamic>   define output type of current module
  --experimental                       initializes Cangjie Multiplatform project."""

let INIT_USAGE_ZH: String = """
初始化新的仓颉模块。
此命令会创建 "cjpm.toml" 文件以及所需的项目目录 "src"。
如果指定了 '--workspace' 选项，则只初始化工作空间的默认配置文件。

用法：
  cjpm init [选项]

可用选项：
  -h, --help                           显示 init 的帮助信息
  --lang <auto|zh|en>                  cjpm 消息的语言（默认：auto）
  --workspace                          初始化工作空间的默认配置文件
  --name <value>                       指定根包名，默认为当前目录名
  --path <value>                       指定创建模块的路径，默认为当前目录
  --type=<executable|static|dynamic>   定义当前模块的输出类型
  --experimental                       初始化仓颉多平台项目。"""

// InitCommand represents the init command
class InitCommand <: Handle {
    private var outputType: OutputType

    init(args: Array<String>) {
        this.cmdName = args[0]
        this.arguments = args[1..] // remove init itself
        this.longOptionSpecs = INIT_LONG_OPTION
        this.outputType = DEFAULT_INIT_TYPE
    }

    public override func printHelp(): Unit {
        println(tr(INIT_USAGE, INIT_USAGE_ZH))
        return
    }

    func handleUnparseArgs(unparseArgs: Array<String>): Bool {
        if (unparseArgs.isEmpty()) {
            return true
        }

        if (unparseArgs.contains("--name")) {
            eprintln(tr("Error: the '--name' option needs a value, e.g.: cjModDemo",
                "错误：选项 '--name' 需要一个值，例如：cjModDemo"))
            return false
        }

        if (unparseArgs.contains("--path")) {
            eprintln(tr("Error: the '--path' option needs a value, e.g.: ./cjModDemo/",
                "错误：选项 '--path' 需要一个值，例如：./cjModDemo/"))
            return false
        }

        eprintln(tr("Error: unknown command '${unparseArgs[0]}' for cjpm init",
            "错误：cjpm init 不支持命令 '${unparseArgs[0]}'"))
        return false
    }

    public override func handleCommand(): Bool {
        let (argMap, unparseArgs) = getParseOption(this.arguments, "", INIT_LONG_OPTION)

        var (rootPkgName, nameFlag) = getArgValue(argMap, "--name")
        if (nameFlag && rootPkgName.isEmpty()) {
            eprintln(tr("Error: the '--name' option needs a value, e.g.: cjModDemo",
                "错误：选项 '--name' 需要一个值，例如：cjModDemo"))
            return false
        }
        var (modulePath, modulePathFlag) = getArgValue(argMap, "--path")
        if (modulePathFlag && modulePath.isEmpty()) {
            eprintln(tr("Error: the '--path' option needs a value", "错误：选项 '--path' 需要一个值"))
            return false
        }

        let (newType, typeFlag) = getArgValue(argMap, "--type")
        if (typeFlag) {
            let outputType = OutputType.fromString(newType)
            if (!outputType.isValid) {
                eprintln(tr("Error: unknown command '--type=${outputType}' for cjpm init",
                    "错误：cjpm init 不支持命令 '--type=${outputType}'"))
                return false
            }
            this.outputType = outputType
        }

        let initExperimental: Bool = getBoolOption(argMap, "--experimental")
        let initWorkspace: Bool = getBoolOption(argMap, "--workspace")

        if (!handleUnparseArgs(unparseArgs)) {
            return false
        }

        return doInit(rootPkgName, modulePath, this.outputType, initExperimental, initWorkspace, typeFlag)
    }
}

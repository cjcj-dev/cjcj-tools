// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.command

import cjpm.util.tr
import std.collection.*
import cjpm.implement.*

public let CJPM_USAGE: String = """
Cangjie Project Manager

Usage:
  cjpm [subcommand] [option]

Available subcommands:
  init             Init a new cangjie module
  check            Check the dependencies
  update           Update cjpm.lock
  tree             Display the package dependencies in the source code
  map              Generate an agent-first codebase map (graph, cycles, symbols, hotspots)
  show             Show symbol definitions, signatures and callers
  build            Compile the current module
  run              Compile and run an executable product
  test             Unittest a local package or module
  bench            Run benchmarks in a local package or module
  clean            Clean up the target directory
  bundle           Make distributable tarball of current module
  publish          Publish a module to central repository
  install          Install a cangjie binary
  uninstall        Uninstall a cangjie binary

Available options:
  -h, --help            help for cjpm
  --lang <auto|zh|en>   language of cjpm messages (default: auto)
  -v, --version         version for cjpm

Use "cjpm [subcommand] --help" for more information about a command."""

public let CJPM_USAGE_ZH: String = """
仓颉项目管理工具

用法：
  cjpm [子命令] [选项]

可用子命令：
  init             初始化新的仓颉模块
  check            检查依赖
  update           更新 cjpm.lock
  tree             显示源码中的包依赖关系
  map              生成面向智能体的代码库拓扑图（依赖图、循环检测、符号索引与热点）
  show             显示符号定义、签名和调用位置
  build            编译当前模块
  run              编译并运行可执行产物
  test             对本地包或模块执行单元测试
  bench            运行本地包或模块的基准测试
  clean            清理目标目录
  bundle           为当前模块制作可分发的压缩包
  publish          将模块发布到中心仓
  install          安装仓颉二进制
  uninstall        卸载仓颉二进制

可用选项：
  -h, --help            显示 cjpm 的帮助信息
  --lang <auto|zh|en>   cjpm 消息的语言（默认：auto）
  -v, --version         显示 cjpm 的版本

使用 "cjpm [子命令] --help" 查看命令的详细信息。"""

public open class Handle {
    public var cmdName: String = ""
    public var arguments: Array<String> = Array<String>()
    public var shortOptionSpec: String = ""
    public var longOptionSpecs: Array<String> = Array<String>()

    public open func handleCommand(): Bool {
        return false
    }

    public open func isHelp(): Bool {
        if (this.arguments.isEmpty()) {
            return false
        }

        let helpLongOptionSpecs = ArrayList<String>()
        helpLongOptionSpecs.add(all: this.longOptionSpecs)
        helpLongOptionSpecs.add("help")

        // The option parser keeps parsing after "--", but those arguments belong
        // to the command being run rather than to cjpm. Restrict help detection
        // to the prefix before "--" so a pass-through "--help" cannot be
        // confused with a preceding option value such as "--run-args -h".
        let helpArguments = ArrayList<String>()
        for (arg in this.arguments) {
            if (arg == "--") {
                break
            }
            helpArguments.add(arg)
        }
        let (argMap, _) = getParseOption(
            helpArguments.toArray(), "${this.shortOptionSpec}h", helpLongOptionSpecs.toArray())
        return getBoolOption(argMap, "-h", "--help")
    }

    public open func printHelp(): Unit {
        return
    }

    public open func printError(): Unit {
        eprintln(tr("Error: cjpm ${cmdName} failed", "错误：cjpm ${cmdName} 失败"))
    }

    public open func printPass(): Unit {
        println(tr("cjpm ${cmdName} success", "cjpm ${cmdName} 成功"))
    }
}

// CpmCommand represents the base command when called without any subcommands
class CpmCommand <: Handle {
    private let CJPM_VERSION: String = "Cangjie Project Manager: 1.3.0-alpha.08"

    init(args: Array<String>) {
        this.arguments = args
    }

    public override func isHelp(): Bool {
        if (this.arguments.isEmpty()) {
            return false
        }
        return this.arguments[0] == "-h" || this.arguments[0] == "--help"
    }

    public override func printHelp(): Unit {
        println(tr(CJPM_USAGE, CJPM_USAGE_ZH))
        return
    }

    public override func printError(): Unit {
        eprintln(tr("Error: cjpm failed", "错误：cjpm 执行失败"))
    }

    public override func printPass(): Unit {
        return
    }

    func getVersion(): String {
        return CJPM_VERSION
    }

    public override func handleCommand(): Bool {
        if (this.arguments.size == 0) {
            println(tr(CJPM_USAGE, CJPM_USAGE_ZH))
            return true
        }

        let isVersion: Bool = (this.arguments[0] == "-v") || (this.arguments[0] == "--version")

        if (isVersion) {
            println(getVersion())
            if (this.arguments.size > 1) {
                eprintln(tr("Warning: cjpm doesn't do job in show usage mode",
                    "警告：显示用法时 cjpm 不会执行其他任务"))
            }
            return true
        }

        return checkExpandedCmd(ArrayList<String>(this.arguments))
    }
}

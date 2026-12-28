// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.command

import std.collection.*
import std.fs.*
import cjpm.implement.*
import cjpm.util.tr
import cjpm.config.*

let UNINSTALL_USAGE: String = """
Uninstall a Cangjie binary.

Usage:
  cjpm uninstall name [option]

Arguments:
  name                      select binary to uninstall

Available option:
  -h, --help                help for uninstall
  --lang <auto|zh|en>       language of cjpm messages (default: auto)
  --root <value>            specify path of uninstalled binary"""

let UNINSTALL_USAGE_ZH: String = """
卸载仓颉二进制。

用法：
  cjpm uninstall 名称 [选项]

参数：
  名称                      选择要卸载的二进制

可用选项：
  -h, --help                显示 uninstall 的帮助信息
  --lang <auto|zh|en>       cjpm 消息的语言（默认：auto）
  --root <value>            指定要卸载的二进制所在路径"""
let UNINSTALL_LONG_OPTION: Array<String> = ["root="]

class UninstallCommand <: Handle {
    private var uninstallList: ArrayList<String> = ArrayList<String>()
    private var root: String = Path(DEFAULT_CONFIG_LOCATION).join(".cjpm").toString()

    init(args: Array<String>) {
        this.cmdName = args[0]
        this.arguments = args[1..]
        this.longOptionSpecs = UNINSTALL_LONG_OPTION
    }

    public override func printHelp(): Unit {
        println(tr(UNINSTALL_USAGE, UNINSTALL_USAGE_ZH))
        return
    }

    func handleUnparseArgs(unparseArgs: Array<String>): Bool {
        if (unparseArgs.size == 0) {
            eprintln(tr("Error: need at least one binary to uninstall, but receive 0",
                "错误：至少需要指定一个要卸载的二进制，实际为 0 个"))
            return false
        }

        for (name in unparseArgs) {
            if (!isInstallBinaryName(name)) {
                eprintln(tr("Error: expected a valid binary name to uninstall", "错误：卸载时需要有效的二进制文件名"))
                return false
            }
        }
        uninstallList.add(all: unparseArgs)

        return true
    }

    func handleRoot(argMap: HashMap<String, String>): Bool {
        let (rootPath, rootFlag) = getArgValue(argMap, "--root")
        if (rootFlag) {
            if (rootPath.isEmpty()) {
                eprintln(tr("Error: the '--root' option cannot be empty", "错误：选项 '--root' 不能为空"))
                return false
            }
            root = rootPath
        }
        return true
    }

    public override func handleCommand(): Bool {
        let (argMap, unparseArgs) = getParseOption(this.arguments, "", UNINSTALL_LONG_OPTION)

        if (!handleRoot(argMap)) {
            return false
        }

        if (!handleUnparseArgs(unparseArgs)) {
            return false
        }

        return doUninstall(root, uninstallList)
    }
}

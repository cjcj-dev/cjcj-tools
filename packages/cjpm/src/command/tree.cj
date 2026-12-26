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

let TREE_LONG_OPTION: Array<String> = ["verbose", "depth=", "package=", "invert=", "target=", "no-tests",
    "skip-script"]
let TREE_SHORT_OPTION: String = "p:V"
let TREE_VALUE_OPTIONS = ["-p", "--depth", "--package", "--invert", "--target"]
let TREE_USAGE: String = """
Display a tree visualization of a dependency graph

Usage:
  cjpm tree [option]

Available options:
  -h, --help                  help for tree
  --lang <auto|zh|en>         language of cjpm messages (default: auto)
  -V, --verbose               enable verbose
  --depth <N>                 maximum display depth of the dependency tree
  -p, --package <value>       package to be used as the root of the tree
  --invert <value>            invert the tree direction and focus on the given package
  --target <value>            display dependencies for the given target platform
  --no-tests                  exclude the test-dependencies
  --skip-script               disable script 'build.cj'."""

let TREE_USAGE_ZH: String = """
以树形结构显示依赖关系图

用法：
  cjpm tree [选项]

可用选项：
  -h, --help                  显示 tree 的帮助信息
  --lang <auto|zh|en>         cjpm 消息的语言（默认：auto）
  -V, --verbose               启用详细输出
  --depth <N>                 依赖树的最大显示深度
  -p, --package <value>       作为依赖树根节点的包
  --invert <value>            反转依赖树方向，并以指定的包为中心
  --target <value>            显示指定目标平台的依赖
  --no-tests                  排除测试依赖 test-dependencies
  --skip-script               禁用脚本 'build.cj'。"""

class TreeCommand <: Handle {
    init(args: Array<String>) {
        this.cmdName = args[0]
        this.arguments = args[1..] // remove tree itself
        this.shortOptionSpec = TREE_SHORT_OPTION
        this.longOptionSpecs = TREE_LONG_OPTION
    }

    public override func printHelp(): Unit {
        println(tr(TREE_USAGE, TREE_USAGE_ZH))
        return
    }

    func handleDepth(argMap: HashMap<String, String>, treeConfig: TreeConfig): Bool {
        let (depthStr, depthFlag) = getArgValue(argMap, "--depth")
        if (!depthFlag) {
            return true
        }

        var depth: Int32
        try {
            depth = Int32.parse(depthStr)
        } catch (e: Exception) {
            eprintln(tr("Error: the 'depth' option requires a nonnegative integer argument, " +
                "its valid range is [0, 2147483647]",
                "错误：选项 'depth' 需要一个非负整数参数，有效范围为 [0, 2147483647]"))
            return false
        }

        if (depth < 0) {
            eprintln(tr("Error: the 'depth' option requires a nonnegative integer argument, " +
                "its valid range is [0, 2147483647]",
                "错误：选项 'depth' 需要一个非负整数参数，有效范围为 [0, 2147483647]"))
            return false
        } else {
            treeConfig.depth = depth
            return true
        }
    }

    public override func handleCommand(): Bool {
        let (argMap, unparseArgs) = getParseOption(this.arguments, TREE_SHORT_OPTION, TREE_LONG_OPTION)
        let treeConfig = TreeConfig()
        treeConfig.isVerbose = getBoolOption(argMap, "-V", "--verbose")
        treeConfig.noTest = getBoolOption(argMap, "--no-tests")
        treeConfig.defaultPkg = getArgValue(argMap, "-p", "--package")[0]
        treeConfig.invertPkg = getArgValue(argMap, "--invert")[0]

        if (!handleDepth(argMap, treeConfig)) {
            return false
        }

        let _ = handleCrossTarget(argMap) ?? return false

        if (unparseArgs.size != 0) {
            for (val in TREE_VALUE_OPTIONS) {
                if (unparseArgs.contains(val)) {
                    eprintln(tr("Error: the '${val}' option needs a value",
                        "错误：选项 '${val}' 需要一个值"))
                    return false
                }
            }
            eprintln(tr("Error: unknown command '${unparseArgs[0]}' for cjpm tree",
                "错误：cjpm tree 不支持命令 '${unparseArgs[0]}'"))
            return false
        }

        treeConfig.globalConfig.enabledFeatures = handleEnableFeaturesOption(argMap)
            .inspectErr { errs => for (err in errs) { eprintln(tr("Error: ${err}", "错误：${err}")) } }
            .ok ?? return false

        return doTree(treeConfig)
    }
}

// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.command

import cjpm.implement.*
import cjpm.util.tr
import cjpm.config.*

let CLEAN_SHORT_OPTION: String = "g"
let CLEAN_LONG_OPTION: Array<String> = ["target-dir=", "skip-script"]

// CleanCommand represents the clean command
class CleanCommand <: Handle {
    private let CLEAN_USAGE: String = """
Clean the files in the target directory.
Will not clean the configuration files "cjpm.toml" and "cjpm.lock" of the current module.

Usage:
  cjpm clean [option]

Available options:
  -g                     clean debug version in target directory
  --target-dir <value>   specify target directory
  -h, --help             help for clean
  --lang <auto|zh|en>    language of cjpm messages (default: auto)
  --skip-script          disable script 'build.cj'."""

    private let CLEAN_USAGE_ZH: String = """
清理目标目录中的文件。
不会清理当前模块的配置文件 "cjpm.toml" 和 "cjpm.lock"。

用法：
  cjpm clean [选项]

可用选项：
  -g                     清理目标目录中的调试版本
  --target-dir <value>   指定目标目录
  -h, --help             显示 clean 的帮助信息
  --lang <auto|zh|en>    cjpm 消息的语言（默认：auto）
  --skip-script          禁用脚本 'build.cj'。"""

    init(args: Array<String>) {
        this.cmdName = args[0]
        this.arguments = args[1..] // remove clean itself
        this.shortOptionSpec = CLEAN_SHORT_OPTION
        this.longOptionSpecs = CLEAN_LONG_OPTION
    }

    public override func printHelp(): Unit {
        println(tr(CLEAN_USAGE, CLEAN_USAGE_ZH))
        return
    }

    public override func handleCommand(): Bool {
        let (argMap, unparseArgs) = getParseOption(this.arguments, CLEAN_SHORT_OPTION, CLEAN_LONG_OPTION)

        if (unparseArgs.size != 0) {
            if (unparseArgs.contains("--target-dir")) {
                eprintln(tr("Error: the '--target-dir' option needs a value",
                    "错误：选项 '--target-dir' 需要一个值"))
                return false
            }
            eprintln(tr("Error: unknown command '${unparseArgs[0]}' for cjpm clean",
                "错误：cjpm clean 不支持命令 '${unparseArgs[0]}'"))
            return false
        }

        let isDebug: Bool = getBoolOption(argMap, "-g")

        if (let Some(dir) <- handleTargetDirOption(argMap)) {
            return doClean(DIR_CURRENT, dir, isDebug)
        } else {
            return false
        }
    }
}

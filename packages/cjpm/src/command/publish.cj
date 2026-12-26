// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.command

import cjpm.config.tr
import cjpm.implement.*

let PUBLISH_USAGE: String = """
Publish module to cangjie repository.

Usage:
  cjpm publish [option]

Available options:
  -h, --help              help for publish
  --lang <auto|zh|en>     language of cjpm messages (default: auto)
  -V, --verbose           enable verbose."""

let PUBLISH_USAGE_ZH: String = """
将模块发布到仓颉仓库。

用法：
  cjpm publish [选项]

可用选项：
  -h, --help              显示 publish 的帮助信息
  --lang <auto|zh|en>     cjpm 消息的语言（默认：auto）
  -V, --verbose           启用详细输出。"""

let PUBLISH_SHORT_OPTION: String = "V"
let PUBLISH_LONG_OPTION: Array<String> = ["verbose"]

class PublishCommand <: Handle {
    init(args: Array<String>) {
        this.cmdName = args[0]
        this.arguments = args[1..]
        this.shortOptionSpec = PUBLISH_SHORT_OPTION
        this.longOptionSpecs = PUBLISH_LONG_OPTION
    }

    public override func printHelp(): Unit {
        println(tr(PUBLISH_USAGE, PUBLISH_USAGE_ZH))
        return
    }

    public override func handleCommand(): Bool {
        let (argMap, unparsedArgs) = getParseOption(this.arguments, PUBLISH_SHORT_OPTION, PUBLISH_LONG_OPTION)

        if (unparsedArgs.size != 0) {
            eprintln(tr("Error: unknown command '${unparsedArgs[0]}' for cjpm publish",
                "错误：cjpm publish 不支持命令 '${unparsedArgs[0]}'"))
            return false
        }

        let isVerbose = getBoolOption(argMap, "-V", "--verbose")
        return doPublish(isVerbose)
    }
}

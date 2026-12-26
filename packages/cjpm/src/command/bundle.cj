// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.command

import cjpm.util.tr
import cjpm.config.*
import cjpm.implement.*

let BUNDLE_USAGE: String = """
Assemble local cjpm module into a distributable tarball

Usage:
  cjpm bundle [option]

Available options:
  -h, --help              help for bundle
  --lang <auto|zh|en>     language of cjpm messages (default: auto)
  -V, --verbose           enable verbose
  --skip-test             make tarball without running cjpm test
  --skip-lint             make tarball without running cjlint."""

let BUNDLE_USAGE_ZH: String = """
将本地 cjpm 模块打包为可分发的压缩包

用法：
  cjpm bundle [选项]

可用选项：
  -h, --help              显示 bundle 的帮助信息
  --lang <auto|zh|en>     cjpm 消息的语言（默认：auto）
  -V, --verbose           启用详细输出
  --skip-test             制作压缩包时不运行 cjpm test
  --skip-lint             制作压缩包时不运行 cjlint。"""

let BUNDLE_SHORT_OPTION: String = "V"
let BUNDLE_LONG_OPTION: Array<String> = ["verbose", "skip-test", "skip-lint"]

class BundleCommand <: Handle {
    init(args: Array<String>) {
        this.cmdName = args[0]
        this.arguments = args[1..]
        this.shortOptionSpec = BUNDLE_SHORT_OPTION
        this.longOptionSpecs = BUNDLE_LONG_OPTION
    }

    public override func printHelp(): Unit {
        println(tr(BUNDLE_USAGE, BUNDLE_USAGE_ZH))
        return
    }

    public override func handleCommand(): Bool {
        let (argMap, unparsedArgs) = getParseOption(this.arguments, BUNDLE_SHORT_OPTION, BUNDLE_LONG_OPTION)

        if (unparsedArgs.size != 0) {
            eprintln(tr("Error: unknown command '${unparsedArgs[0]}' for cjpm bundle",
                "错误：cjpm bundle 不支持命令 '${unparsedArgs[0]}'"))
            return false
        }

        let bundleConfig = BundleConfig()
        bundleConfig.isVerbose = getBoolOption(argMap, "-V", "--verbose")
        bundleConfig.isTest = !getBoolOption(argMap, "--skip-test")
        bundleConfig.isLint = !getBoolOption(argMap, "--skip-lint")
        return doBundle(bundleConfig)
    }
}

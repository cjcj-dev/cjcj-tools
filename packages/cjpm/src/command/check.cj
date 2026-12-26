// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.command

import cjpm.config.tr
import cjpm.implement.*

let CHECK_SHORT_OPTION: String = "m:"
let CHECK_LONG_OPTION: Array<String> = ["member=", "no-tests", "skip-script"]

class CheckCommand <: Handle {
    private let CHECK_USAGE: String = """
Check the dependencies of the current project.

Usage:
  cjpm check [option]

Available option:
  -m, --member <value>    specify a member module of the workspace
  -h, --help              help for check
  --lang <auto|zh|en>     language of cjpm messages (default: auto)
  --no-tests              exclude the test-dependencies
  --skip-script           disable script 'build.cj'."""

    private let CHECK_USAGE_ZH: String = """
检查当前项目的依赖。

用法：
  cjpm check [选项]

可用选项：
  -m, --member <value>    指定工作空间的成员模块
  -h, --help              显示 check 的帮助信息
  --lang <auto|zh|en>     cjpm 消息的语言（默认：auto）
  --no-tests              排除测试依赖 test-dependencies
  --skip-script           禁用脚本 'build.cj'。"""

    init(args: Array<String>) {
        this.cmdName = args[0]
        this.arguments = args[1..] // remove check itself
        this.shortOptionSpec = CHECK_SHORT_OPTION
        this.longOptionSpecs = CHECK_LONG_OPTION
    }

    public override func printHelp(): Unit {
        println(tr(CHECK_USAGE, CHECK_USAGE_ZH))
        return
    }

    public override func handleCommand(): Bool {
        let (parseFlag, memberModule, testCheck) = parseOptions(this.arguments)
        if (!parseFlag) {
            return false
        }
        return doCheck(memberModule, testCheck)
    }
}

func parseOptions(arguments: Array<String>): (Bool, String, Bool) {
    var memberModule = ""
    var testCheck = true
    let (argMap, unparseArgs) = getParseOption(arguments, CHECK_SHORT_OPTION, CHECK_LONG_OPTION)
    if (let Some(val) <- handleMemberOption(argMap)) {
        memberModule = val
    } else {
        return (false, memberModule, testCheck)
    }
    let options = ["-m", "--member"]
    for (val in options) {
        if (unparseArgs.contains(val)) {
            eprintln(tr("Error: the '${val}' option needs a value", "错误：选项 '${val}' 需要一个值"))
            return (false, memberModule, testCheck)
        }
    }
    if (unparseArgs.size != 0) {
        eprintln(tr("Error: unknown command '${unparseArgs[0]}' for cjpm check",
            "错误：cjpm check 不支持命令 '${unparseArgs[0]}'"))
        return (false, memberModule, testCheck)
    }
    testCheck = !getBoolOption(argMap, "--no-tests")
    return (true, memberModule, testCheck)
}

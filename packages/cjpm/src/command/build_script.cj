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

class ScriptArgs {
    ScriptArgs(let isDebug: Bool, let isVerbose: Bool, let isCross: Bool, let isSkip: Bool,
        let targetDir!: String = "") {}
}

var scriptConfig: ScriptConfig = ScriptConfig()

func getArgList(cmdName: String, args: Array<String>): (Bool, ScriptArgs) {
    var shortOption: String = ""
    var longOption: ArrayList<String> = ArrayList<String>(["skip-script"])

    if (DEBUG_CMD.contains(cmdName)) {
        shortOption = shortOption + "g"
    }

    if (VERBOSE_CMD.contains(cmdName)) {
        shortOption = shortOption + "V"
        longOption.add("verbose")
    }

    if (CROSS_CMD.contains(cmdName)) {
        longOption.add("target=")
    }

    if (TARGET_DIR_CMD.contains(cmdName)) {
        longOption.add("target-dir=")
    }

    let (argMap, unparseArgs) = getParseOption(args, shortOption, longOption.toArray())
    if (unparseArgs.contains("--target")) {
        eprintln(tr("Error: the '--target' option needs a value", "错误：选项 '--target' 需要一个值"))
        return (false, ScriptArgs(false, false, false, false))
    }

    let skip: Bool = getBoolOption(argMap, "--skip-script")
    if (skip) {
        return (true, ScriptArgs(false, false, false, true))
    }

    var cross: Bool = false
    if (let Some(val) <- handleCrossTarget(argMap)) {
        cross = val
    } else {
        return (false, ScriptArgs(false, false, false, false))
    }

    let debug: Bool = getBoolOption(argMap, "-g")
    let verbose: Bool = getBoolOption(argMap, "-V", "--verbose")

    let targetDir = argMap.get("--target-dir") ?? ""
    return (true, ScriptArgs(debug, verbose, cross, skip, targetDir: targetDir))
}

// Updating scripts and ordinary dependencies must use the same refreshed index.
// Run this even with --skip-script, before any pre-command script can resolve.
public func prepareCommand(cmdName: String, args: Array<String>): Bool {
    if (cmdName == "update") {
        return parseSkipScript(args) && updateIndex()
    }
    return true
}

public func runScriptPreCommand(cmdName: String, args: Array<String>): Bool {
    if (!BUILD_SCRIPT_CMD_PRE.contains(cmdName)) {
        return true
    }
    let (flag, scriptArgs) = getArgList(cmdName, args)
    if (!flag) {
        return false
    }
    if (scriptArgs.isSkip) {
        return true
    }
    scriptConfig = makeScriptConfig(DIR_CURRENT, scriptArgs.isDebug, scriptArgs.isVerbose, scriptArgs.isCross,
        cmdTargetDir: scriptArgs.targetDir) ?? return false
    return runScript(scriptConfig, Pre, cmdName)
}

public func runScriptPostCommand(cmdName: String): Bool {
    if (!BUILD_SCRIPT_CMD_POST.contains(cmdName)) {
        return true
    }
    return runScript(scriptConfig, Post, cmdName)
}

public func postCommandScript(): Bool {
    var restored = true
    for (bakScript in RELOCATED_SCRIPT_MAP) {
        // Return build.cj.bak to build.cj. One failure must not leave the other scripts renamed.
        try {
            rename(bakScript + ".bak", to: bakScript, overwrite: true)
        } catch (e: Exception) {
            eprintln(tr("${e.message}\nError: failed to restore build.cj, please check permission",
                "${e.message}\n错误：无法恢复 build.cj，请检查权限"))
            restored = false
        }
    }
    return restored
}

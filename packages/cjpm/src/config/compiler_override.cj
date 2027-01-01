// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.config

import std.collection.*
import std.env.*
import std.fs.*
import cjpm.util.{tr, takesRawValue}

const CJC_OPTION = "--cjc"

// The compiler selected by `--cjc`, `CJPM_CJC` or `CJC`; target packages are compiled with it.
public var compilerOverride: ?String = None
private var useHostCompiler = false

public func compileTool(): String {
    return if (useHostCompiler) { COMPILE_TOOL } else { compilerOverride ?? COMPILE_TOOL }
}

// Build scripts and their dependencies run on the host, so they keep using the `cjc` of the SDK in PATH.
// An SDK without one leaves the selected compiler as the only choice.
public func withHostCompiler(action: () -> Bool): Bool {
    if (useHostCompiler || compilerOverride.isNone() || !hasCompilerInPath()) {
        return action()
    }
    useHostCompiler = true
    try {
        return action()
    } finally {
        useHostCompiler = false
    }
}

private func hasCompilerInPath(): Bool {
    try {
        return execWithOutput(WHICH, ArrayList<String>([COMPILE_TOOL]))[0]
    } catch (_: Exception) {
        return false
    }
}

func overriddenCjcPath(): ?String {
    return if (useHostCompiler) { None } else { compilerOverride }
}

/**
 * Consume every `--cjc <path>` like '--lang': before or after the subcommand, but not after '--' and not
 * inside pass-through values. Returns None after reporting a missing or invalid path.
 */
public func extractCompilerOption(args: Array<String>): ?Array<String> {
    let rest = ArrayList<String>()
    var selected: ?String = None
    let options = args.iterator()
    while (let Some(arg) <- options.next()) {
        if (arg == "--") {
            rest.add(arg)
            for (remaining in options) { rest.add(remaining) }
            break
        }
        if (arg == CJC_OPTION) {
            if (let Some(nextArg) <- options.next()) {
                selected = nextArg
            } else {
                eprintln(tr("Error: the '--cjc' option needs the path of a compiler",
                    "错误：选项 '--cjc' 需要编译器路径"))
                return None
            }
            continue
        }
        if (arg.startsWith("${CJC_OPTION}=")) {
            selected = arg.removePrefix("${CJC_OPTION}=")
            continue
        }
        rest.add(arg)
        if (takesRawValue(arg) && (let Some(raw) <- options.next())) {
            rest.add(raw)
        }
    }
    if (!selectCompiler(selected)) {
        return None
    }
    return Some(rest.toArray())
}

// The command line wins over `CJPM_CJC`, which wins over `CJC`.
func selectCompiler(option: ?String): Bool {
    for ((source, value) in [(CJC_OPTION, option), ("CJPM_CJC", getVariable("CJPM_CJC")), ("CJC", getVariable("CJC"))]) {
        let path = value ?? continue
        if (path.isEmpty() && source != CJC_OPTION) {
            continue
        }
        // A bare `CJC=cjc` names the compiler in PATH, which is the default anyway.
        if (source == "CJC" && path == COMPILE_TOOL) {
            continue
        }
        // Symbolic links are kept: a compiler may depend on the name it is started with.
        let compiler = if (Path(path).isAbsolute()) {
            path
        } else {
            Path(getCanonicalPath(DIR_CURRENT)).join(path).normalize().toString()
        }
        if (!fileExists(compiler)) {
            eprintln(tr("Error: the compiler '${path}' given by '${source}' does not exist",
                "错误：'${source}' 指定的编译器 '${path}' 不存在"))
            return false
        }
        compilerOverride = compiler
        return true
    }
    compilerOverride = None
    return true
}

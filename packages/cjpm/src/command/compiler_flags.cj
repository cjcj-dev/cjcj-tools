// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.command

import std.collection.*
import std.fs.*
import cjpm.util.tr
import cjpm.config.*

let WASM_FEATURE_OPTIONS: Array<String> = ["--wasm-async", "--wasm-jspi", "--wasm-stack-switching",
    "--wasm-wide-arithmetic", "--wasm-fp16"]
let WASM_COMPONENT_OPTIONS: Array<String> = ["--wasm-wit", "--wasm-world", "--wasm-adapter"]

func compilerFlagError(message: String): ?ArrayList<String> {
    eprintln(tr("Error: ${message}", "错误：${message}"))
    None
}

// cjc runs in another directory for some targets, so an input path must not depend on the working directory.
func compilerInputPath(option: String, path: String): ?String {
    if (!exists(path)) {
        eprintln(tr("Error: the '${option}' path '${path}' does not exist",
            "错误：选项 '${option}' 的路径 '${path}' 不存在"))
        return None
    }
    canonicalize(path).toString()
}

// Collect the compiler options that cjpm checks against the target. The checks mirror those of cjc, so that a
// misuse is reported once instead of by every package.
func handleCompilerFlags(argMap: HashMap<String, String>, isCrossCompile: Bool): ?ArrayList<String> {
    let isWasm = isCrossCompile && isWasmCrossCompile()
    let isComponent = isCrossCompile && isWasmComponentTarget(crossCompileTarget)
    let flags = ArrayList<String>()

    if (argMap.contains("--freestanding")) {
        flags.add("--freestanding")
    }
    if (let Some(abi) <- argMap.get("--runtime-abi")) {
        if (abi != "legacy-c" && abi != "cangjie") {
            return compilerFlagError(tr("invalid '--runtime-abi' value '${abi}', expected 'legacy-c' or 'cangjie'",
                "'--runtime-abi' 的值 '${abi}' 无效，应为 'legacy-c' 或 'cangjie'"))
        }
        flags.add("--runtime-abi=${abi}")
    }
    if (let Some(features) <- argMap.get("--target-features")) {
        if (features.isEmpty()) {
            return compilerFlagError(tr("the '--target-features' option needs a value",
                "选项 '--target-features' 需要一个值"))
        }
        flags.add("--target-features=${features}")
    }

    for (option in WASM_FEATURE_OPTIONS where argMap.contains(option)) {
        if (!isWasm) {
            return compilerFlagError(tr("'${option}' requires a Wasm target",
                "'${option}' 需要 Wasm 目标平台"))
        }
        if (option == "--wasm-async" && !isWasmWasip3Target(crossCompileTarget)) {
            return compilerFlagError(tr("'--wasm-async' is only supported for wasm32-wasip3",
                "'--wasm-async' 仅支持 wasm32-wasip3"))
        }
        flags.add(option)
    }
    for (option in WASM_COMPONENT_OPTIONS) {
        let value = argMap.get(option) ?? continue
        if (!isComponent) {
            return compilerFlagError(tr("'${option}' requires a component target (wasm32-wasip2 or wasm32-wasip3)",
                "'${option}' 需要组件目标平台（wasm32-wasip2 或 wasm32-wasip3）"))
        }
        if (value.isEmpty()) {
            return compilerFlagError(tr("the '${option}' option needs a value",
                "选项 '${option}' 需要一个值"))
        }
        if (option == "--wasm-world") {
            if (!argMap.contains("--wasm-wit")) {
                return compilerFlagError(tr("'--wasm-world' requires '--wasm-wit'",
                    "'--wasm-world' 需要与 '--wasm-wit' 一起使用"))
            }
            flags.add("${option}=${value}")
        } else {
            flags.add("${option}=${compilerInputPath(option, value) ?? return None}")
        }
    }

    if (argMap.contains("--diff-opt")) {
        flags.add("--diff-opt")
    }
    if (let Some(path) <- argMap.get("--pgo-gen")) {
        if (isWasm) {
            return compilerFlagError(tr("'--pgo-gen' is not supported for Wasm targets",
                "Wasm 目标平台不支持 '--pgo-gen'"))
        }
        flags.add(if (path.isEmpty()) { "--pgo-gen" } else { "--pgo-gen=${path}" })
    }
    if (let Some(path) <- argMap.get("--pgo-use")) {
        if (path.isEmpty()) {
            return compilerFlagError(tr("the '--pgo-use' option needs a value",
                "选项 '--pgo-use' 需要一个值"))
        }
        flags.add("--pgo-use=${compilerInputPath("--pgo-use", path) ?? return None}")
    }
    flags
}

func handlePluginTarget(argMap: HashMap<String, String>, config: BuildConfig): Bool {
    if (let Some(target) <- argMap.get("--plugin-target")) {
        if (!validPluginTarget(target)) {
            eprintln(tr("Error: '--plugin-target' must be 'native' or 'wasm'",
                "错误：'--plugin-target' 必须为 'native' 或 'wasm'"))
            return false
        }
        config.pluginTarget = target
    }
    true
}

// Keep repeated compiler flags in command-line order. The ordinary option map retains only the last value.
func handlePluginFlags(values: ArrayList<(String, String)>, config: BuildConfig): Bool {
    for ((key, value) in values where key == "--plugin" || key == "--plugin-option") {
        if (value.isEmpty()) {
            eprintln(tr("Error: the '${key}' option needs a value", "错误：选项 '${key}' 需要一个值"))
            return false
        }
        let arg = if (key == "--plugin") { compilerInputPath(key, value) ?? return false } else { value }
        config.cliPluginFlags.add(all: [key, arg])
    }
    true
}

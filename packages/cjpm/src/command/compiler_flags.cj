// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.command

import std.collection.*
import std.fs.*
import cjpm.config.*

let WASM_FEATURE_OPTIONS: Array<String> = ["--wasm-async", "--wasm-jspi", "--wasm-stack-switching",
    "--wasm-wide-arithmetic", "--wasm-fp16"]
let WASM_COMPONENT_OPTIONS: Array<String> = ["--wasm-wit", "--wasm-world", "--wasm-adapter"]

func compilerFlagError(message: String): ?ArrayList<String> {
    eprintln("Error: ${message}")
    None
}

// cjc runs in another directory for some targets, so an input path must not depend on the working directory.
func compilerInputPath(option: String, path: String): ?String {
    if (!exists(path)) {
        eprintln("Error: the '${option}' path '${path}' does not exist")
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
            return compilerFlagError("invalid '--runtime-abi' value '${abi}', expected 'legacy-c' or 'cangjie'")
        }
        flags.add("--runtime-abi=${abi}")
    }
    if (let Some(features) <- argMap.get("--target-features")) {
        if (features.isEmpty()) {
            return compilerFlagError("the '--target-features' option needs a value")
        }
        flags.add("--target-features=${features}")
    }

    for (option in WASM_FEATURE_OPTIONS where argMap.contains(option)) {
        if (!isWasm) {
            return compilerFlagError("'${option}' requires a Wasm target")
        }
        if (option == "--wasm-async" && !isWasmWasip3Target(crossCompileTarget)) {
            return compilerFlagError("'--wasm-async' is only supported for wasm32-wasip3")
        }
        flags.add(option)
    }
    for (option in WASM_COMPONENT_OPTIONS) {
        let value = argMap.get(option) ?? continue
        if (!isComponent) {
            return compilerFlagError("'${option}' requires a component target (wasm32-wasip2 or wasm32-wasip3)")
        }
        if (value.isEmpty()) {
            return compilerFlagError("the '${option}' option needs a value")
        }
        if (option == "--wasm-world") {
            if (!argMap.contains("--wasm-wit")) {
                return compilerFlagError("'--wasm-world' requires '--wasm-wit'")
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
            return compilerFlagError("'--pgo-gen' is not supported for Wasm targets")
        }
        flags.add(if (path.isEmpty()) { "--pgo-gen" } else { "--pgo-gen=${path}" })
    }
    if (let Some(path) <- argMap.get("--pgo-use")) {
        if (path.isEmpty()) {
            return compilerFlagError("the '--pgo-use' option needs a value")
        }
        flags.add("--pgo-use=${compilerInputPath("--pgo-use", path) ?? return None}")
    }
    flags
}

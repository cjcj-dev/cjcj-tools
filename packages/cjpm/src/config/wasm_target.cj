// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.config

import cjpm.util.tr
import std.collection.*

// Manifest lookup, build scripts, compiler invocations and output directories share the same spelling.
public const WASM_WASI_TARGET: String = "wasm32-unknown-wasi"
public const WASM_WASIP2_TARGET: String = "wasm32-unknown-wasip2"
public const WASM_WASIP3_TARGET: String = "wasm32-unknown-wasip3"
public const WASM_JS_TARGET: String = "wasm32-js"

public const WASM_WASI_ALIASES: String = "wasm32-wasi, wasm32-wasip1, wasm32-unknown-wasi, wasm32-unknown-wasip1"
public const WASM_WASIP2_ALIASES: String = "wasm32-wasip2, wasm32-unknown-wasip2"
public const WASM_WASIP3_ALIASES: String = "wasm32-wasip3, wasm32-unknown-wasip3"
public const WASM_JS_ALIASES: String = "wasm32-js, wasm32-unknown-js"

let WASM_TARGETS: Array<String> = [WASM_WASI_TARGET, WASM_WASIP2_TARGET, WASM_WASIP3_TARGET, WASM_JS_TARGET]

public func canonicalWasmTarget(target: String): ?String {
    if (target == "wasm32-wasi" || target == "wasm32-wasip1" || target == "wasm32-unknown-wasi" ||
        target == "wasm32-unknown-wasip1") {
        return Some(WASM_WASI_TARGET)
    }
    if (target == "wasm32-wasip2" || target == WASM_WASIP2_TARGET) {
        return Some(WASM_WASIP2_TARGET)
    }
    if (target == "wasm32-wasip3" || target == WASM_WASIP3_TARGET) {
        return Some(WASM_WASIP3_TARGET)
    }
    if (target == "wasm32-js" || target == "wasm32-unknown-js") {
        return Some(WASM_JS_TARGET)
    }
    return None
}

public func isWasmWasiTarget(target: String): Bool {
    canonicalWasmTarget(target) == Some(WASM_WASI_TARGET)
}

public func isWasmWasip3Target(target: String): Bool {
    canonicalWasmTarget(target) == Some(WASM_WASIP3_TARGET)
}

// WASI Preview 2 and 3 products are components. Preview 1 and JavaScript products are core modules.
public func isWasmComponentTarget(target: String): Bool {
    canonicalWasmTarget(target) == Some(WASM_WASIP2_TARGET) || isWasmWasip3Target(target)
}

public func isWasmJsTarget(target: String): Bool {
    canonicalWasmTarget(target) == Some(WASM_JS_TARGET)
}

// True for any triple whose architecture is WebAssembly, supported or not.
public func isWasmFamilyTarget(target: String): Bool {
    let arch = target.split("-")[0]
    arch == "wasm32" || arch == "wasm64"
}

// True only for a supported Wasm target.
public func isWasmTarget(target: String): Bool {
    canonicalWasmTarget(target).isSome()
}

public func isWasmCrossCompile(): Bool {
    isWasmTarget(crossCompileTarget)
}

public func unsupportedWasmTargetMessage(target: String): String {
    tr("Error: the wasm target '${target}' is not supported, cjpm supports WASI Preview 1 " +
        "(${WASM_WASI_ALIASES}), WASI Preview 2 (${WASM_WASIP2_ALIASES}), " +
        "WASI Preview 3 (${WASM_WASIP3_ALIASES}) and JavaScript (${WASM_JS_ALIASES})",
        "错误：不支持 wasm 目标平台 '${target}'，cjpm 支持 WASI Preview 1（${WASM_WASI_ALIASES}）、WASI Preview 2（${WASM_WASIP2_ALIASES}）、WASI Preview 3（${WASM_WASIP3_ALIASES}）和 JavaScript（${WASM_JS_ALIASES}）")
}

public func wasmUnsupportedFeatureMessage(feature: String): String {
    tr("Error: ${feature} is not supported for the ${crossCompileTarget} target",
        "错误：目标平台 ${crossCompileTarget} 不支持 ${feature}")
}

func wasmTargetSectionsFor(targetConfigMap: HashMap<String, TargetConfig>, target: String): ArrayList<String> {
    let keys = ArrayList<String>()
    for ((targetName, _) in targetConfigMap) {
        if (canonicalWasmTarget(targetName) == Some(target)) {
            keys.add(targetName)
        }
    }
    keys
}

public func wasmSdkLayout(target: String): String {
    if (isWasmJsTarget(target)) {
        "wasm32_js_cjnative"
    } else if (isWasmWasip3Target(target)) {
        "wasm32_wasip3_cjnative"
    } else if (isWasmComponentTarget(target)) {
        "wasm32_wasip2_cjnative"
    } else {
        "wasm32_wasi_cjnative"
    }
}

// Re-key a single alias section to its canonical target. Two spellings for the same target are
// retained and rejected by checkWasmTargetSections.
public func canonicalizeWasmTargetKeys(targetConfigMap: HashMap<String, TargetConfig>): Unit {
    for (canonical in WASM_TARGETS) {
        let keys = wasmTargetSectionsFor(targetConfigMap, canonical)
        if (keys.size == 1 && keys[0] != canonical) {
            if (let Some(config) <- targetConfigMap.remove(keys[0])) {
                targetConfigMap.add(canonical, config)
            }
        }
    }
}

public func checkWasmTargetSections(targetConfigMap: HashMap<String, TargetConfig>, configFilePath: String): Bool {
    var valid = true
    for (canonical in WASM_TARGETS) {
        let keys = wasmTargetSectionsFor(targetConfigMap, canonical)
        if (keys.size <= 1) {
            continue
        }
        let names = ArrayList<String>()
        for (key in keys) {
            names.add("[target.${key}]")
        }
        eprintln(tr("Error: ${String.join(names.toArray(), delimiter: ", ")} in ${configFilePath} all configure " +
            "${canonical}; keep exactly one of these sections",
            "错误：${configFilePath} 中的 ${String.join(names.toArray(), delimiter: ", ")} 都在配置 ${canonical}，请只保留其中一个"))
        valid = false
    }
    valid
}

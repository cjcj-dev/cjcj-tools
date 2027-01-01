// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.fs.*

import cjpm.config.*

// These compiler options can consume a separate string that itself looks like a flag.
private let CJC_STRING_OPTIONS = HashSet<String>([
    "--diagnostic-format", "--backend", "--cfg", "--trimpath", "--mock", "-o", "--output", "--output-dir", "--output-javagen-dir", "--objc-interop-output-dir",
    "--runtime-abi", "--lto-staticlib-format", "--lto-keep-pkg-visibility", "--deserialize-chir-and-dump", "--chir-wfc",
    "--sanitizer-coverage-level", "--render-chir", "--int-overflow", "--opt-options", "--llc-options", "--link-option", "--link-options", "-L",
    "--library-path", "-l", "--library", "-B", "--toolchain", "--target", "--wasm-wit", "--wasm-world",
    "--wasm-adapter", "--wasm-js-asset", "--target-cpu", "--target-features", "--sysroot", "--output-type", "--compile-target",
    "--opt-pass-options", "--module-name", "-p", "--package", "--import-path", "--plugin", "--plugin-option", "--common-part-cjo",
    "--common-part-chir", "--save-temps", "--warn-off", "-Woff", "--warn-on", "-Won", "--error-count-limit",
    "-j", "--jobs", "--apc-split-num", "--sanitize", "--obf-sym-input-mapping", "--obf-sym-output-mapping",
    "--obf-apply-mapping-file", "--obf-sym-prefix", "--obf-config", "--obf-level", "--obf-seed", "--print-bchir",
    "--stack-trace-format", "--pgo-use", "--pgo-instr-use", "--runtime-config", "--lang"
])

func hasLtoCompileOption(option: String): Bool {
    let tokens = splitOptionTokens(option, shellComments: true)
    var i = 0
    while (i < tokens.size) {
        let token = tokens[i]
        if (token == "--lto=thin" || token == "--lto=full") {
            return true
        }
        if (token == "--lto" && i + 1 < tokens.size && (tokens[i + 1] == "thin" || tokens[i + 1] == "full")) {
            return true
        }
        i += if (CJC_STRING_OPTIONS.contains(token)) { 2 } else { 1 }
    }
    return false
}

func splitLinkOptionTokens(raw: String): ArrayList<String> {
    splitOptionTokens(raw) |> filter { token => !token.isEmpty() } |> collectArrayList
}

private func splitOptionTokens(raw: String, shellComments!: Bool = false): ArrayList<String> {
    let tokens = ArrayList<String>()
    let current = ArrayList<Rune>()
    var quoteChar: ?Rune = None
    var escaped = false
    var tokenStarted = false
    var inComment = false
    for (r in raw.runes()) {
        if (inComment) {
            inComment = r != r'\n'
            continue
        }
        if (escaped) {
            if (r == r'"' || r == r'\\') {
                current.add(r)
            } else {
                current.add(r'\\')
                current.add(r)
            }
            escaped = false
            continue
        }
        match (quoteChar) {
            case Some(q) =>
                if (q == r'"' && r == r'\\') {
                    escaped = true
                } else if (r == q) {
                    quoteChar = None
                } else {
                    current.add(r)
                }
            case None =>
                if (r == r' ' || r == r'\t' || r == r'\r' || r == r'\n') {
                    if (tokenStarted) {
                        tokens.add(String(current.toArray()))
                        current.clear()
                        tokenStarted = false
                    }
                } else if (shellComments && r == r'#' && !tokenStarted) {
                    inComment = true
                } else if (r == r'"' || r == r'\'') {
                    quoteChar = Some(r)
                    tokenStarted = true
                } else {
                    current.add(r)
                    tokenStarted = true
                }
        }
    }
    if (escaped) {
        current.add(r'\\')
    }
    if (tokenStarted) {
        tokens.add(String(current.toArray()))
    }
    return tokens
}

// Options whose value names a file. Its content is a build input as well as its path.
let COMPILER_INPUT_OPTIONS: Array<String> = ["--wasm-wit=", "--wasm-adapter=", "--pgo-use="]

func isWasmComponentOption(flag: String): Bool {
    flag == "--wasm-wit" || flag == "--wasm-world" || flag == "--wasm-adapter" ||
        flag.startsWith("--wasm-wit=") || flag.startsWith("--wasm-world=") || flag.startsWith("--wasm-adapter=")
}

func compilerFlagsForTarget(flags: Collection<String>, target: String, secondaryGuest!: Bool = false): ArrayList<String> {
    let isWasm = isWasmTarget(target)
    let isComponent = isWasmComponentTarget(target)
    let isWasip3 = isWasmWasip3Target(target)
    let items = flags.iterator() |> collectArray
    let filtered = ArrayList<String>()
    var i: Int64 = 0
    while (i < items.size) {
        let flag = items[i]
        if (flag == "--wasm-async" && !isWasip3) { i += 1; continue }
        if ((flag == "--wasm-jspi" || flag == "--wasm-stack-switching" ||
            flag == "--wasm-wide-arithmetic" || flag == "--wasm-fp16") && !isWasm) { i += 1; continue }
        if (isWasmComponentOption(flag) && !isComponent) {
            i += if (!flag.contains("=") && i + 1 < items.size) { 2 } else { 1 }
            continue
        }
        if ((flag == "--pgo-gen" || flag.startsWith("--pgo-gen=")) && isWasm) {
            i += if (flag == "--pgo-gen" && i + 1 < items.size && !items[i + 1].startsWith("-")) { 2 } else { 1 }
            continue
        }
        if (secondaryGuest) {
            if (flag == "--freestanding" || flag.startsWith("--runtime-abi=") ||
                flag.startsWith("--target-features=") || flag.startsWith("--pgo-use=")) {
                i += 1; continue
            }
            if (["--runtime-abi", "--target-features", "--pgo-use"].contains(flag)) {
                i += if (i + 1 < items.size) { 2 } else { 1 }
                continue
            }
        }
        filtered.add(flag)
        i += 1
    }
    filtered
}

func compilerInputCacheOptions(options: Collection<String>): ArrayList<String> {
    let res = ArrayList<String>()
    for (option in options) {
        for (prefix in COMPILER_INPUT_OPTIONS where option.startsWith(prefix)) {
            let path = Path(option[prefix.size..])
            if (let Some(hash) <- if (directoryExists(path.toString())) { hashWasmArtifactTree(path) } else { hashArtifactFile(path) }) {
                res.add("${option}:${hash}")
            }
        }
    }
    res
}

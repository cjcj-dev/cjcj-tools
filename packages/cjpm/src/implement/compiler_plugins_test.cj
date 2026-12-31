// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import cjpm.config.*
import std.collection.*
import std.env.getTempDirectory
import std.fs.*
import std.unittest.*
import std.unittest.testmacro.*

@Test
func pluginCacheTracksContentsAndOptions(): Unit {
    let scratch = Directory.createTemp(getTempDirectory())
    let file = scratch.join("p.wasm")
    try {
        let plugin = CompilerPluginConfig()
        plugin.artifact = "p.wasm"
        plugin.options["metrics"] = "true"
        func key(): String {
            let pkg = ResolveItem()
            pkg.modulePath = scratch.toString()
            pkg.compilerPlugins["alias"] = plugin
            if (!resolveCompilerPlugins(BuildConfig(), TomlInfo(), ArrayList([pkg]))) {
                throw Exception("plugin resolution failed")
            }
            pluginCacheKey(pkg)
        }
        File.writeTo(file, "ABC".toArray())
        let first = key()
        @Assert(!first.isEmpty())
        @Assert(key(), first)
        File.writeTo(file, "DEF".toArray())
        let second = key()
        @Assert(first != second)
        plugin.options["metrics"] = "false"
        @Assert(key() != second)
        plugin.options["metrics"] = "true"
        @Assert(key(), second)
        plugin.enabled = false
        remove(file)
        @Assert(key(), "")
    } finally {
        remove(scratch, recursive: true)
    }
}

@Test
func workspacePluginPathsOverridesAndOrdering(): Unit {
    let previous = COMMON_INFO
    let scratch = Directory.createTemp(getTempDirectory())
    try {
        let member = scratch.join("app")
        Directory.create(member)
        File.writeTo(scratch.join("root.wasm"), "root".toArray())
        File.writeTo(member.join("local.dylib"), "local".toArray())
        let config = BuildConfig()
        config.globalConfig.rootPath = scratch.toString()
        let workspace = TomlInfo(false, true)
        let root = CompilerPluginConfig()
        root.artifact = "root.wasm"
        root.options["k"] = "1"
        workspace.compilerPlugins["z"] = root
        workspace.compilerPlugins["a"] = CompilerPluginConfig()
        workspace.compilerPlugins["skip"] = CompilerPluginConfig()
        let local = CompilerPluginConfig()
        local.artifact = "local.dylib"
        let disabled = CompilerPluginConfig()
        disabled.enabled = false
        let pkg = ResolveItem()
        pkg.modulePath = member.toString()
        pkg.compilerPlugins["a"] = local
        pkg.compilerPlugins["skip"] = disabled
        let dep = ResolveItem()
        dep.modulePath = scratch.toString()
        COMMON_INFO = CommonInfo()
        COMMON_INFO.members.add(getCanonicalPath(pkg.modulePath))
        @Assert(resolveCompilerPlugins(config, workspace, ArrayList([pkg, dep])))
        @Assert(pkg.pluginArgs.toArray(), ["--plugin", getPath(pkg.modulePath, "local.dylib"),
            "--plugin", getPath(config.globalConfig.rootPath, "root.wasm"), "--plugin-option", "z:k=1"])
        @Assert(dep.pluginArgs.isEmpty())
    } finally {
        COMMON_INFO = previous
        remove(scratch, recursive: true)
    }
}

@Test
func pluginOutputOverridesConsumerTarget(): Unit {
    let previous = crossCompileTarget
    try {
        let toml = TomlInfo("author", CompilerPlugin, "1.2.0")
        let config = BuildConfig()
        crossCompileTarget = WASM_JS_TARGET
        @Assert(configurePluginTarget(toml, config))
        @Assert(!config.isCrossCompile)
        @Assert(crossCompileTarget.isEmpty())
        config.pluginTarget = "wasm"
        @Assert(configurePluginTarget(toml, config))
        @Assert(config.isCrossCompile)
        @Assert(crossCompileTarget, WASM_WASI_TARGET)
        crossCompileTarget = WASM_WASIP2_TARGET
        @Assert(configurePluginTarget(toml, config))
        @Assert(crossCompileTarget, WASM_WASIP2_TARGET)
        toml.pkg.pluginTarget = "wasm"
        config.pluginTarget = "native"
        @Assert(configurePluginTarget(toml, config))
        @Assert(!config.isCrossCompile)
    } finally {
        crossCompileTarget = previous
    }
}

@Test
func malformedPluginSidecarFallsBackToBinaryDigest(): Unit {
    let scratch = Directory.createTemp(getTempDirectory())
    let file = scratch.join("p.wasm")
    let sidecar = scratch.join("p.wasm.plugin.json")
    try {
        let payload = "PLUGIN-BINARY-PAYLOAD".toArray()
        File.writeTo(file, payload)
        let digest = pluginDigest(payload)

        func resolveOnce(): (Bool, Array<String>, Array<String>, String) {
            let plugin = CompilerPluginConfig()
            plugin.artifact = "p.wasm"
            plugin.options["mode"] = "strict"
            let pkg = ResolveItem()
            pkg.modulePath = scratch.toString()
            pkg.compilerPlugins["alias"] = plugin
            let ok = resolveCompilerPlugins(BuildConfig(), TomlInfo(), ArrayList([pkg]))
            (ok, pkg.pluginArgs.toArray(), pkg.pluginHashes.toArray(), pluginCacheKey(pkg))
        }

        let (okBase, argsBase, hashesBase, keyBase) = resolveOnce()
        @Assert(okBase)
        @Assert(argsBase, ["--plugin", file.toString(), "--plugin-option", "alias:mode=strict"])
        @Assert(hashesBase, [digest])

        // Corrupt, truncated, non-object, and wrong-typed sidecars must fall back cleanly.
        let malformedText = [
            "{truncated",
            "[1, 2, 3]",
            "null",
            "{\"sha256\": null, \"id\": \"custom\"}",
            "{\"sha256\": 12345, \"id\": \"custom\"}",
            "{\"sha256\": \"${digest}\", \"id\": 123}",
            "{\"sha256\": \"${digest}\", \"id\": null}"
        ]
        for (raw in malformedText) {
            File.writeTo(sidecar, raw.toArray())
            let (ok, args, hashes, key) = resolveOnce()
            @Assert(ok)
            @Assert(args, argsBase)
            @Assert(hashes, [digest])
            @Assert(key, keyBase)
        }

        // Invalid UTF-8 bytes in sidecar must also fall back cleanly.
        File.writeTo(sidecar, [0xFFu8, 0xFEu8, 0x80u8])
        let (okUtf8, argsUtf8, hashesUtf8, keyUtf8) = resolveOnce()
        @Assert(okUtf8)
        @Assert(argsUtf8, argsBase)
        @Assert(hashesUtf8, [digest])
        @Assert(keyUtf8, keyBase)

        // Positive control: valid sidecar with matching sha256 supplies its declared plugin id.
        File.writeTo(sidecar, "{\"sha256\": \"${digest}\", \"id\": \"custom-id\"}".toArray())
        let (okValid, argsValid, hashesValid, keyValid) = resolveOnce()
        @Assert(okValid)
        @Assert(argsValid, ["--plugin", file.toString(), "--plugin-option", "custom-id:mode=strict"])
        @Assert(hashesValid, [digest])
        @Assert(keyValid != keyBase)
    } finally {
        remove(scratch, recursive: true)
    }
}

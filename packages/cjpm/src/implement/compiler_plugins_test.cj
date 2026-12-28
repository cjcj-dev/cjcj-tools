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

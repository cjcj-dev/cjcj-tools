// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.config

import cjpm.toml.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.serialization.serialization.*

private func pluginManifest(source: String): TomlInfo {
    TomlInfo.deserialize(DataModel.fromToml(Decoder(source.toArray()).decode()))
}

private func invalidPluginManifest(source: String, field: String): Bool {
    try {
        let _ = pluginManifest(source)
        false
    } catch (e: Exception) {
        e.message.contains(field)
    }
}

@Test
func pluginSourcesAndDefaults(): Unit {
    let info = pluginManifest("""
[workspace]
members = ["app"]
[compiler-plugins]
local = { path = "../local" }
remote = { git = "https://example.org/router", tag = "v1", options = { flag = true }, target = "wasm", id = "router" }
portable = { wasm = "portable.wasm", enabled = false }
shared = { artifact = "libshared.so", apply-to = ["app", "model.*"] }
[compiler-plugins.branch]
git = "repo"
branch = "main"
[compiler-plugins.pinned]
git = "repo"
commitId = "1234567890abcdef1234567890abcdef12345678"
""")
    let plugins = info.compilerPlugins
    @Assert(info.isWorkSpaceConfig)
    @Assert(plugins.size, 6)
    @Assert(plugins["local"].source.path, Some("../local"))
    @Assert(plugins["local"].enabled)
    @Assert(plugins["local"].target.isNone())
    @Assert(plugins["local"].id.isNone())
    @Assert(plugins["remote"].source.git, Some("https://example.org/router"))
    @Assert(plugins["remote"].source.tag, Some("v1"))
    @Assert(plugins["remote"].target, Some("wasm"))
    @Assert(plugins["remote"].id, Some("router"))
    @Assert(plugins["branch"].source.branch, Some("main"))
    @Assert(plugins["pinned"].source.commitId, Some("1234567890abcdef1234567890abcdef12345678"))
    @Assert(plugins["portable"].artifact, Some("portable.wasm"))
    @Assert(!plugins["portable"].enabled)
    @Assert(plugins["portable"].arguments("portable.wasm", "portable").isEmpty())
    @Assert(plugins["shared"].artifact, Some("libshared.so"))
    @Assert(plugins["shared"].applyTo.size, 2)
}

@Test
func pluginArgumentsKeepStringBoundariesAndSortKeys(): Unit {
    let plugin = pluginManifest("""
[package]
name = "app"
[compiler-plugins.p]
artifact = "x.dll"
options = { z = false, count = -42, base = "/a b=c:d", on = true }
""").compilerPlugins["p"]
    let args = plugin.arguments("/some path/x.dll", "p")
    @Assert(args.toArray(), ["--plugin", "/some path/x.dll", "--plugin-option", "p:base=/a b=c:d",
        "--plugin-option", "p:count=-42", "--plugin-option", "p:on=true", "--plugin-option", "p:z=false"])
    plugin.id = "explicit"
    @Assert(plugin.arguments("x.dll", "pkg")[3], "explicit:base=/a b=c:d")
}

@Test
func pluginFiltersMatchModuleExactOrDottedPrefix(): Unit {
    let p = CompilerPluginConfig()
    @Assert(p.matches("app", "app.sub"))
    p.applyTo.add("app.model")
    @Assert(p.matches("app", "app.model"))
    @Assert(!p.matches("app", "app.model.sub"))
    p.applyTo.clear()
    p.applyTo.add("app.model.*")
    @Assert(p.matches("app", "app.model.sub.child"))
    @Assert(!p.matches("app", "app.model"))
    @Assert(!p.matches("app", "app.models.sub"))
    p.applyTo.add("app")
    @Assert(p.matches("app", "app.any"))
    @Assert(!p.matches("other", "other.any"))
    p.enabled = false
    @Assert(!p.matches("app", "app"))
}

@Test
func invalidPluginSourcesAndFieldsAreRejected(): Unit {
    for (entry in ["{}", "{ enabled = false }", "{ path = 'a', git = 'b' }", "{ git = 'b', artifact = 'x.so' }",
        "{ wasm = 'x.wasm', artifact = 'x.wasm' }", "{ path = 'a', branch = 'b' }",
        "{ git = 'a', branch = 'b', tag = 'c' }", "{ path = 1 }", "{ git = false }", "{ artifact = 'x.a' }",
        "{ wasm = 'x.so' }", "{ artifact = 'x.dll', target = 'native' }", "{ path = 'x', target = 'wasi' }",
        "{ path = 'x', enabled = 'true' }", "{ path = 'x', apply-to = 'app' }",
        "{ path = 'x', apply-to = [1] }", "{ path = 'x', id = 2 }", "{ path = 'x', unknown = true }",
        "{ path = 'x', options = 2 }", "{ path = 'x', options = { x = 1.5 } }",
        "{ path = 'x', options = { x = [1] } }", "{ path = 'x', options = { x = { nested = true } } }", "true"]) {
        @Assert(invalidPluginManifest("[compiler-plugins]\np = ${entry}", "compiler-plugins.p"))
    }
    @Assert(invalidPluginManifest("compiler-plugins = []", "compiler-plugins"))
}

@Test
func pluginPackageMetadataAndTargetValidation(): Unit {
    let base = "[package]\nname = 'sample'\noutput-type = 'compiler-plugin'\n"
    let pkg = pluginManifest(base).pkg
    @Assert(pkg.outputType, CompilerPlugin)
    @Assert(pkg.outputType.isValid)
    @Assert(pkg.pluginTarget, "native")
    @Assert(pkg.pluginId.isNone())
    let guest = pluginManifest(base + "plugin-target = 'wasm'\nplugin-id = 'org.sample'").pkg
    @Assert(guest.pluginTarget, "wasm")
    @Assert(guest.pluginId, Some("org.sample"))
    @Assert(Package.deserialize(guest.serialize()).pluginId, guest.pluginId)
    @Assert(invalidPluginManifest(base + "plugin-target = 'bad'", "plugin-target"))
    @Assert(invalidPluginManifest(base + "plugin-target = 1", "plugin-target"))
    @Assert(invalidPluginManifest(base + "plugin-id = false", "plugin-id"))
}

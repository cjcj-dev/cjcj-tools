// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.ArrayList
import std.unittest.*
import std.unittest.testmacro.*
import stdx.serialization.serialization.DataModel
import cjpm.config.*
import cjpm.toml.*

private const PIPELINE_DEFAULT = true

private func buildProfileToml(text: String): TomlInfo {
    TomlInfo.deserialize(DataModel.fromToml(Decoder(text.toArray()).decode()))
}

@Test
func pipelineDefaultsOnWithoutExperimentalProfile(): Unit {
    let config = BuildConfig()
    @Assert(config.isCompilePipelineParallel, PIPELINE_DEFAULT)
    @Assert(Profile().build.compilePipelineParallel, PIPELINE_DEFAULT)
    let toml = buildProfileToml("[package]\nname = \"demo\"\n")
    @Assert(!toml.profile.isExperimental)
    @Assert(toml.profile.build.compilePipelineParallel, PIPELINE_DEFAULT)
    configureCompilePipelineParallel(config, toml)
    @Assert(config.isCompilePipelineParallel, PIPELINE_DEFAULT && supportCompilePipelineParallel(targetConfigName))
}

@Test
func pipelineRequiresBooleanOptIn(): Unit {
    let config = BuildConfig()
    let enabled = buildProfileToml("[profile.build]\ncompile-pipeline-parallel = true\n")
    @Assert(enabled.profile.build.compilePipelineParallel)
    configureCompilePipelineParallel(config, enabled)
    @Assert(config.isCompilePipelineParallel, supportCompilePipelineParallel(targetConfigName))
    let invalid = buildProfileToml("[profile.build]\ncompile-pipeline-parallel = \"false\"\n")
    @Assert(!invalid.profile.build.compilePipelineParallel)
}

@Test
func pipelineRespectsExplicitOptOut(): Unit {
    let config = BuildConfig()
    let toml = buildProfileToml("[profile.build]\ncompile-pipeline-parallel = false\n")
    @Assert(!toml.profile.build.compilePipelineParallel)
    configureCompilePipelineParallel(config, toml)
    @Assert(!config.isCompilePipelineParallel)
}

@Test
func ltoDisablesPipeline(): Unit {
    let before = crossCompileTarget
    try {
        crossCompileTarget = "x86_64-unknown-linux-gnu"
        for (level in ["thin", "full"]) {
            let config = BuildConfig()
            let toml = buildProfileToml("[profile.build.lto]\nlevel = \"${level}\"\n")
            @Assert(configureLtoAndCombineBuild(config, toml))
            @Assert(config.isLto)
            configureCompilePipelineParallel(config, toml)
            @Assert(!config.isCompilePipelineParallel)
        }
    } finally {
        crossCompileTarget = before
    }
}

@Test
func compileOptionsWithLtoDisablePipeline(): Unit {
    let config = BuildConfig()
    let root = buildProfileToml("[package]\nname = \"demo\"\ncompile-option = \"--lto=thin\"\n")
    configureCompilePipelineParallel(config, root)
    @Assert(!config.isCompilePipelineParallel)

    let overrideToml = buildProfileToml("[package]\nname = \"demo\"\noverride-compile-option = \"--lto=full\"\n")
    // Dependency resolution copies the root override to the effective build configuration.
    config.globalConfig.overrideCompileOption = overrideToml.pkg.overrideCompileOption
    configureCompilePipelineParallel(config, overrideToml)
    @Assert(!config.isCompilePipelineParallel)

    config.globalConfig.overrideCompileOption = ""
    config.globalConfig.nativeOverrideOption = "--lto full"
    configureCompilePipelineParallel(config, overrideToml)
    @Assert(!config.isCompilePipelineParallel)
}

@Test
func ltoCompileOptionMatchesFlagsAndValues(): Unit {
    for (option in ["--lto=thin", "--lto=full", "-O2 --lto thin", "--lto full -g",
        "--lto=\"thin\"", "--lto\t'full'", "# skip --lto=full\n--lto=thin"]) {
        @Assert(hasLtoCompileOption(option))
    }
    for (option in ["", "--lto", "--lto=off", "--lto=\"\" thin", "--lto=thin-extra",
        "--lto-staticlib-format=thin", "--cfg=feature=--lto=thin", "--cfg=\"value --lto=thin\"",
        "--link-options=--lto=thin", "--link-options \"--lto=thin\"", "--trimpath --lto=thin",
        "-O2 # --lto=thin", "--cfg=\"# --lto=thin\""]) {
        @Assert(!hasLtoCompileOption(option))
    }
}

@Test
func unsupportedTargetsUseRegularCompilationEvenWithOptIn(): Unit {
    let before = crossCompileTarget
    try {
        let config = BuildConfig()
        config.isCrossCompile = true
        let toml = buildProfileToml("[profile.build]\ncompile-pipeline-parallel = true\n")
        for (target in [WASM_WASI_TARGET, WASM_JS_TARGET, WASM_WASIP2_TARGET, WASM_WASIP3_TARGET, "aarch64-apple-ios17.0",
            "aarch64-apple-darwin", "x86_64-apple-darwin", "aarch64-apple-macos14.0",
            "aarch64-linux-ohos", "aarch64-linux-android29"]) {
            crossCompileTarget = target
            configureCompilePipelineParallel(config, toml)
            @Assert(!config.isCompilePipelineParallel)
        }
    } finally {
        crossCompileTarget = before
    }
}

@Test
func onlyCjcJobOptionsOverrideProfileJobs(): Unit {
    for (option in ["-j", "-j12", "-j=12", "--jobs", "--jobs=12"]) {
        let args = ArrayList<String>([option])
        specifyCjcJobs(args, Specific(3))
        @Assert(args.toArray(), [option])
    }
    for (option in ["-json", "-jfoo", "-j=", "-j1x", "--jobs=", "--jobs=x"]) {
        let args = ArrayList<String>([option])
        specifyCjcJobs(args, Specific(3))
        @Assert(args.toArray(), ["-j3", option])
    }
}

@Test
func retiredHeuristicOptionDoesNotOverrideCjcJobs(): Unit {
    let legacy = "[profile.build]\nenable-heuristic-parallelism = true\n"
    for ((options, expected) in [("", 0), ("cjc-jobs = 3\n", 3)]) {
        let config = BuildConfig()
        @Assert(checkBuildConfiguration(buildProfileToml(legacy + options), config))
        let jobs = match (config.cjcJobs) {
            case Default => 0
            case Specific(value) => value
        }
        @Assert(jobs, expected)
    }
}

@Test
func asNeededWrapsOnlyNonEmptyOhosPackageOptions(): Unit {
    let args = ArrayList<String>(["-L", "libs", "-ldep"])
    for (target in ["aarch64-linux-ohos", "x86_64-linux-ohos"]) {
        @Assert(wrapLinkAsNeeded(args, target).toArray(),
            ["--link-options=--as-needed", "-L", "libs", "-ldep", "--link-options=--no-as-needed"])
        @Assert(wrapLinkAsNeeded(ArrayList<String>(), target).isEmpty())
    }
    for (target in ["x86_64-unknown-linux-gnu", "wasm32-js", "broken-ohos"]) {
        @Assert(wrapLinkAsNeeded(args, target).toArray(), args.toArray())
    }
}

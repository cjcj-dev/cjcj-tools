// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.unittest.*
import std.unittest.testmacro.*
import stdx.serialization.serialization.DataModel
import cjpm.config.*
import cjpm.toml.*

private func buildProfileToml(text: String): TomlInfo {
    TomlInfo.deserialize(DataModel.fromToml(Decoder(text.toArray()).decode()))
}

@Test
func pipelineDefaultsOnWithoutExperimentalProfile(): Unit {
    let config = BuildConfig()
    @Assert(config.isCompilePipelineParallel)
    @Assert(Profile().build.compilePipelineParallel)
    let toml = buildProfileToml("[package]\nname = \"demo\"\n")
    @Assert(!toml.profile.isExperimental)
    @Assert(toml.profile.build.compilePipelineParallel)
    configureCompilePipelineParallel(config, toml)
    @Assert(config.isCompilePipelineParallel, supportCompilePipelineParallel())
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
func wasmBuildsUseRegularCompilation(): Unit {
    let before = crossCompileTarget
    try {
        let config = BuildConfig()
        config.isCrossCompile = true
        for (target in [WASM_WASI_TARGET, WASM_JS_TARGET]) {
            crossCompileTarget = target
            configureCompilePipelineParallel(config, TomlInfo())
            @Assert(!config.isCompilePipelineParallel)
        }
    } finally {
        crossCompileTarget = before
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

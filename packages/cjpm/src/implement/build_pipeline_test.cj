// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.fs.Path
import std.unittest.*
import std.unittest.testmacro.*
import stdx.serialization.serialization.*
import cjpm.config.*
import cjpm.util.DAG

private func pipelinePackage(name: String, output: OutputType, multiplatform!: Bool = false): ResolveItem {
    let item = ResolveItem()
    item.fullName = name
    item.rootPkgName = name
    item.outputType = output
    item.hasProdFiles = true
    if (multiplatform) {
        let sources = DAG<String, CJMPPackageInfo>.builder()
        sources.add("native", data: CJMPPackageInfo(Path("native"), Path("."), HashSet<Feature>(), true))
        item.packagePath = CJMPSource.deserialize(DataModelStruct()
            .add(field("isMultiplatform", true))
            .add(field("sources", sources.finish())))
    } else {
        item.packagePath = CJMPSource(".", ".")
    }
    item
}

private func pipelineTasks(dep: ResolveItem, root: ResolveItem, tests!: Bool = false,
    config!: BuildConfig = BuildConfig()):
    (ArrayList<CompileTask>, ArrayList<CompileTask>) {
    root.requires.add(dep.fullName)
    config.packageList = PackageList([dep, root])
    config.requiredForTests = tests
    config.isCompilePipelineParallel = true
    config.globalConfig.isAnalysisCompilePerformance = true
    let products = HashMap<String, HashMap<String, TaskId>>()
    let upstream = createPackageCompileTasks(dep, config, products)
    (upstream, createPackageCompileTasks(root, config, products))
}

@Test
func packageCompileOptionWithLtoKeepsOtherPackagesSplit(): Unit {
    let leaf = pipelinePackage("dep", Dynamic)
    leaf.compileOption = "--lto=thin"
    let (dep, root) = pipelineTasks(leaf, pipelinePackage("app", Exe))
    @Assert(dep.size, 1)
    @Assert(dep[0].outputType, Dynamic)
    @Assert(appendCompilerOptions(dep[0]).contains("--lto"))
    @Assert(root.size, 2)
    @Assert(root[0].outputType, Obj)
    @Assert(root[1].requireTasks.contains(dep[0].id))
}

@Test
func rawLtoUsesEffectiveCompilerArguments(): Unit {
    let leaf = pipelinePackage("ltoprobe", Dynamic)
    for (option in ["-O2 --dy-std --lto=full", "--lto thin", "--lto=\"thin\"", "--lto full"]) {
        leaf.compileOption = option
        let (tasks, _) = pipelineTasks(leaf, pipelinePackage("app", Exe))
        @Assert(tasks.size, 1)
        let args = appendCompilerOptions(tasks[0])
        @Assert(args.contains("--lto"))
        @Assert(args.contains(if (option.contains("thin")) { "thin" } else { "full" }))
        @Assert(args.contains("--output-type=dylib"))
        @Assert(!args.contains("--output-type=obj"))
        @Assert(!args.contains("--compile-target=dylib"))
    }
}

@Test
func nativeLtoOverrideDoesNotDisableTargetSplit(): Unit {
    let config = BuildConfig()
    config.globalConfig.nativeDir = "target/native"
    config.globalConfig.nativeOverrideOption = "--lto full"
    let leaf = pipelinePackage("dep", Dynamic)
    leaf.nativePlatform = true
    leaf.targetPlatform = false
    let (dep, root) = pipelineTasks(leaf, pipelinePackage("app", Exe), config: config)
    @Assert(dep.size, 1)
    @Assert(dep[0].outputType, Dynamic)
    @Assert(root.size, 2)
}

@Test
func rawLtoOverrideCanRestoreSplitCompilation(): Unit {
    let config = BuildConfig()
    config.globalConfig.overrideCompileOption = "--lto=none"
    let leaf = pipelinePackage("dep", Dynamic)
    leaf.compileOption = "--lto full"
    let (dep, root) = pipelineTasks(leaf, pipelinePackage("app", Exe), config: config)
    @Assert(dep.size, 2)
    @Assert(root.size, 2)
    @Assert(dep[0].outputType, Obj)
    @Assert(!appendCompilerOptions(dep[0]).contains("--lto"))
    @Assert(!appendCompilerOptions(root[0]).contains("--lto"))
}

@Test
func rawLtoValueCanFollowCustomizedFlag(): Unit {
    let config = BuildConfig()
    config.customizedOption.add("enable_lto")
    let leaf = pipelinePackage("dep", Dynamic)
    leaf.customizedOption.add("enable_lto", "--lto")
    leaf.compileOption = "thin -O2"
    let (dep, root) = pipelineTasks(leaf, pipelinePackage("app", Exe), config: config)
    @Assert(dep.size, 1)
    @Assert(dep[0].outputType, Dynamic)
    @Assert(root.size, 2)
}

@Test
func compileOverrideWithLtoKeepsPackagesWhole(): Unit {
    let config = BuildConfig()
    config.globalConfig.overrideCompileOption = "--lto=full"
    let (dep, root) = pipelineTasks(pipelinePackage("dep", Dynamic), pipelinePackage("app", Exe), config: config)
    @Assert(dep.size, 1)
    @Assert(dep[0].outputType, Dynamic)
    @Assert(root.size, 1)
    @Assert(root[0].outputType, Exe)
}

@Test
func onlySelectedCustomizedLtoOptionDisablesPackageSplit(): Unit {
    let config = BuildConfig()
    let leaf = pipelinePackage("dep", Dynamic)
    leaf.customizedOption.add("enable_lto", "--lto thin")
    let (unselected, _) = pipelineTasks(leaf, pipelinePackage("app", Exe), config: config)
    @Assert(unselected.size, 2)

    config.customizedOption.add("enable_lto")
    let (dep, root) = pipelineTasks(leaf, pipelinePackage("app", Exe), config: config)
    @Assert(dep.size, 1)
    @Assert(dep[0].outputType, Dynamic)
    @Assert(root.size, 2)
}

@Test
func splitLinkUsesMultiplatformCompileProduct(): Unit {
    let (dep, root) = pipelineTasks(pipelinePackage("dep", Dynamic, multiplatform: true), pipelinePackage("app", Exe))
    @Assert(dep.size, 1)
    @Assert(root.size, 2)
    @Assert(root[1].requireTasks.contains(dep[0].id))
    @Assert(!root[1].requiresOnlyTypeInfo)
    @Assert(root[0].shouldProfileCompilation)
    @Assert(!root[1].shouldProfileCompilation)
    // cjcj accepts obj output as stable: no experimental mode is injected.
    state.setObjOutputRequiresExperimental(false)
    try {
        for (task in root) {
            @Assert(!appendCommandOptions(task).contains("--experimental"))
        }
    } finally { state.setObjOutputRequiresExperimental(None) }
    @Assert(getTypeCommand(root[0]).contains("--profile-compile-time"))
    @Assert(!getTypeCommand(root[1]).contains("--profile-compile-time"))
    @Assert(!getTypeCommand(root[1]).contains("--profile-compile-memory"))
}

@Test
func multiplatformConsumerWaitsForSplitDynamicLink(): Unit {
    let (dep, root) = pipelineTasks(pipelinePackage("dep", Dynamic), pipelinePackage("app", Exe, multiplatform: true))
    @Assert(dep.size, 2)
    @Assert(root.size, 1)
    @Assert(root[0].requireTasks.contains(dep[1].id))
    @Assert(!root[0].requireTasks.contains(dep[0].id))
}

@Test
func testLinkUsesExecutableCoercedToStatic(): Unit {
    let (dep, root) = pipelineTasks(pipelinePackage("dep", Exe), pipelinePackage("app", Dynamic), tests: true)
    @Assert(dep.size, 1)
    @Assert(dep[0].outputType, Static)
    @Assert(root.size, 2)
    @Assert(root[1].requireTasks.contains(dep[0].id))
}

@Test
func upstreamCompilerGetsExperimentalForBothSplitStages(): Unit {
    let (dep, root) = pipelineTasks(pipelinePackage("dep", Dynamic, multiplatform: true), pipelinePackage("app", Exe))
    @Assert(root[0].outputType, Obj)
    @Assert(root[1].outputType != Obj)
    state.setObjOutputRequiresExperimental(true)
    try {
        @Assert(appendCommandOptions(root[0]).contains("--experimental"))
        @Assert(appendCommandOptions(root[1]).contains("--experimental"))
        @Assert(!appendCommandOptions(dep[0]).contains("--experimental"))
    } finally { state.setObjOutputRequiresExperimental(None) }
}

@Test
func objOutputGateProbeRecognizesUpstreamDiagnostic(): Unit {
    // Captured from upstream cjc 1.2.0-alpha and cjcj 0.0.2 for `cjc --output-type=obj`.
    @Assert(objOutputGateReported("\u{1b}[31merror\u{1b}[0m: --output-type=obj is an experimental feature. " +
        "\"--experimental\" option is required to enable experimental features.\n"))
    @Assert(!objOutputGateReported("error: expected at least one source code file when compiling source code\n"))
    @Assert(!objOutputGateReported(""))
}

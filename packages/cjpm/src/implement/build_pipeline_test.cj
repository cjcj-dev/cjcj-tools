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

private func pipelineTasks(dep: ResolveItem, root: ResolveItem, tests!: Bool = false):
    (ArrayList<CompileTask>, ArrayList<CompileTask>) {
    root.requires.add(dep.fullName)
    let config = BuildConfig()
    config.packageList = PackageList([dep, root])
    config.requiredForTests = tests
    config.isCompilePipelineParallel = true
    config.globalConfig.isAnalysisCompilePerformance = true
    let products = HashMap<String, HashMap<String, TaskId>>()
    let upstream = createPackageCompileTasks(dep, config, products)
    (upstream, createPackageCompileTasks(root, config, products))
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
func upstreamCompilerGetsExperimentalOnlyForObjectOutput(): Unit {
    let (_, root) = pipelineTasks(pipelinePackage("dep", Dynamic, multiplatform: true), pipelinePackage("app", Exe))
    @Assert(root[0].outputType, Obj)
    @Assert(root[1].outputType != Obj)
    state.setObjOutputRequiresExperimental(true)
    try {
        @Assert(appendCommandOptions(root[0]).contains("--experimental"))
        @Assert(!appendCommandOptions(root[1]).contains("--experimental"))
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

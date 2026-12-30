// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.collection.concurrent.LinkedBlockingQueue
import std.sync.AtomicInt64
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

@Test
func failedDeferredMonitorSpawnJoinsWorkers(): Unit {
    let attempts = AtomicInt64(0)
    let started = LinkedBlockingQueue<Bool>()
    let secondWorker = LinkedBlockingQueue<Bool>()
    let run = spawn { =>
        rebuildWithMonitors(Path("unused-monitor-test-cache")) { body =>
            if (attempts.fetchAdd(1) == 0) {
                let monitor = spawn { => body() }
                started.add(true)
                let _ = secondWorker.remove()
                monitor
            } else {
                let _ = started.remove()
                secondWorker.add(true)
                throw SpawnException("injected monitor failure")
            }
        }
    }
    @Assert(run.get(Duration.second * 10), Fatal)
    @Assert(attempts.load(), 2)
}

@Test
func wasmPluginUsesHostMacroAndGuestArchive(): Unit {
    let generator = pipelinePackage("generator", Dynamic)
    generator.isMacroPackage = true
    let lib = pipelinePackage("lib", Static)
    let plugin = pipelinePackage("guest", Exe)
    plugin.pluginTarget = Some("wasm")
    plugin.requires.add(all: ["generator", "lib"])
    let config = BuildConfig()
    config.globalConfig.originDir = "target"
    let module = ModuleResolve(resolves: ArrayList([generator, lib, plugin]))
    config.packageList = PackageList(module.resolves)
    let (tasks, _) = createCompileTasksFromResolves(module, config)
    @Assert(tasks.size, 4)
    @Assert(tasks[0].target, targetConfigName)
    @Assert(tasks[1].target, targetConfigName)
    @Assert(tasks[2].target, WASM_WASI_TARGET)
    @Assert(tasks[3].target, WASM_WASI_TARGET)
    @Assert(tasks[3].requireTasks.contains(tasks[0].id))
    @Assert(!tasks[3].requireTasks.contains(tasks[1].id))
    @Assert(tasks[3].requireTasks.contains(tasks[2].id))
}

@Test
func nativePluginDoesNotOverrideGuestTarget(): Unit {
    let shared = pipelinePackage("shared", Dynamic)
    shared.pluginTarget = Some("native")
    let guest = pipelinePackage("guest", Exe)
    guest.pluginTarget = Some("wasm")
    guest.requires.add("shared")
    let config = BuildConfig()
    config.globalConfig.originDir = "target"
    config.globalConfig.nativeDir = "target/release"
    config.globalConfig.targetDir = "target/release"
    let module = ModuleResolve(resolves: ArrayList([shared, guest]))
    config.packageList = PackageList(module.resolves)
    let (tasks, _) = createCompileTasksFromResolves(module, config)
    let seen = HashSet<TaskId>()
    for (task in tasks) {
        @Assert(seen.add(task.id))
    }
    let sharedHost = tasks.iterator().filter { t => t.fullName == "shared" && t.target == targetConfigName } |> collectArray
    let sharedGuest = tasks.iterator().filter { t => t.fullName == "shared" && t.target == WASM_WASI_TARGET } |> collectArray
    let guestTasks = tasks.iterator().filter { t => t.fullName == "guest" } |> collectArray
    @Assert(sharedHost.size >= 1)
    @Assert(sharedHost.iterator().all { t => !t.isCrossCompile })
    @Assert(sharedGuest.size, 1)
    @Assert(sharedGuest[0].isCrossCompile)
    @Assert(sharedGuest[0].targetPath != config.globalConfig.originDir)
    @Assert(guestTasks.size, 1)
    @Assert(guestTasks[0].target, WASM_WASI_TARGET)
    @Assert(guestTasks[0].requireTasks.contains(sharedGuest[0].id))
    for (hostTask in sharedHost) {
        @Assert(!guestTasks[0].requireTasks.contains(hostTask.id))
    }
}

@Test
func nativePluginWithNativeAndTargetPlatformEmitsNoDuplicateTaskId(): Unit {
    let plugin = pipelinePackage("native_plugin", Dynamic)
    plugin.pluginTarget = Some("native")
    plugin.nativePlatform = true
    plugin.targetPlatform = true
    let config = BuildConfig()
    config.isCrossCompile = true
    config.isCompilePipelineParallel = false
    config.globalConfig.originDir = "target"
    config.globalConfig.nativeDir = "target/release"
    config.globalConfig.targetDir = "target/aarch64-linux-ohos/release"
    config.packageList = PackageList([plugin])
    let products = HashMap<String, HashMap<String, TaskId>>()
    let tasks = createPackageCompileTasks(plugin, config, products)
    let seen = HashSet<TaskId>()
    for (task in tasks) {
        @Assert(seen.add(task.id))
    }
    @Assert(tasks.size, 1)
    @Assert(tasks[0].target, targetConfigName)
    @Assert(!tasks[0].isCrossCompile)

    // Also verify with pipeline parallelism enabled: Compile + Link, still zero duplicate TaskIds.
    config.isCompilePipelineParallel = true
    let splitProducts = HashMap<String, HashMap<String, TaskId>>()
    let splitTasks = createPackageCompileTasks(plugin, config, splitProducts)
    let splitSeen = HashSet<TaskId>()
    for (task in splitTasks) {
        @Assert(splitSeen.add(task.id))
        @Assert(task.target, targetConfigName)
        @Assert(!task.isCrossCompile)
    }
    @Assert(splitTasks.size, 2)
}

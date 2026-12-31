// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.collection.concurrent.LinkedBlockingQueue
import std.env.*
import std.fs.*
import std.sync.*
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
func splitObjectNameMatchesCompilerArtifactAndLinkInput(): Unit {
    let (tasks, _) = pipelineTasks(pipelinePackage("org::lib", Dynamic), pipelinePackage("app", Exe))
    @Assert(tasks.size, 2)
    let compile = tasks[0]
    let expectedPath = Path(compile.targetPath).join("lib@org.o").toString()
    @Assert(getOutput(compile), Some("lib@org.o"))
    @Assert(createArtifactGroup(compile).primary.path, expectedPath)
    @Assert(tasks[1].prevStageObj, Some(expectedPath))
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

private func triggerBuildTestError(n: Int64): Int64 {
    if (n == -1) { return 0 }
    return 1 + triggerBuildTestError(n + 1)
}

@Test
func rebuilderCancelsCleanlyOnWorkerError(): Unit {
    let attempts = AtomicInt64(0)
    let run = spawn { =>
        rebuildWithMonitors(Path("unused-error-test-cache")) { _ =>
            attempts.fetchAdd(1)
            let _ = triggerBuildTestError(0)
            spawn { => () }
        }
    }
    @Assert(run.get(Duration.second * 10), Fatal)
    @Assert(attempts.load() >= 1)
}

@Test
func wasmPluginHostBuildDoesNotWriteToOriginDir(): Unit {
    let plugin = pipelinePackage("guest_plug", Exe)
    plugin.pluginTarget = Some("wasm")
    plugin.nativePlatform = true
    plugin.targetPlatform = true
    let config = BuildConfig()
    config.isCrossCompile = true
    config.globalConfig.originDir = "target"
    config.globalConfig.nativeDir = "target/release"
    config.globalConfig.targetDir = "target/wasm32-unknown-wasi/release"
    config.packageList = PackageList([plugin])
    let products = HashMap<String, HashMap<String, TaskId>>()
    let tasks = createPackageCompileTasks(plugin, config, products)
    let hostTasks = tasks.iterator().filter { t => t.target == targetConfigName } |> collectArray
    let wasmTasks = tasks.iterator().filter { t => t.target == WASM_WASI_TARGET } |> collectArray
    @Assert(hostTasks.size >= 1)
    @Assert(wasmTasks.size, 1)
    for (t in hostTasks) {
        @Assert(t.targetPath != config.globalConfig.originDir)
        @Assert(!t.isPluginOutput)
    }
    @Assert(wasmTasks[0].targetPath, config.globalConfig.originDir)
    @Assert(wasmTasks[0].isPluginOutput)
}

@Test
func nativePluginTransitiveDepsReceiveHostTasksInCrossCompile(): Unit {
    let leaf = pipelinePackage("leaf", Static)
    let helper = pipelinePackage("helper", Static)
    helper.requires.add("leaf")
    let plugin = pipelinePackage("native_plug", Dynamic)
    plugin.pluginTarget = Some("native")
    plugin.requires.add("helper")
    let app = pipelinePackage("app", Exe)
    app.requires.add("helper")
    let config = BuildConfig()
    config.isCrossCompile = true
    let savedCross = crossCompileTarget
    crossCompileTarget = "aarch64-linux-ohos"
    try {
        config.isCompilePipelineParallel = false
        config.globalConfig.originDir = "target"
        config.globalConfig.nativeDir = "target/release"
        config.globalConfig.targetDir = "target/aarch64-linux-ohos/release"
        let module = ModuleResolve(resolves: ArrayList([leaf, helper, plugin, app]))
        config.packageList = PackageList(module.resolves)
        let (tasks, _) = createCompileTasksFromResolves(module, config)
        let leafHost = tasks.iterator().filter { t => t.fullName == "leaf" && t.target == targetConfigName } |> collectArray
        let helperHost = tasks.iterator().filter { t => t.fullName == "helper" && t.target == targetConfigName } |> collectArray
        let plugHost = tasks.iterator().filter { t => t.fullName == "native_plug" && t.target == targetConfigName } |> collectArray
        @Assert(leafHost.size, 1)
        @Assert(helperHost.size, 1)
        @Assert(plugHost.size, 1)
        @Assert(helperHost[0].requireTasks.contains(leafHost[0].id))
        @Assert(plugHost[0].requireTasks.contains(helperHost[0].id))

        // Also verify pipeline-parallel mode wires Monitor for static compile and Compile for dynamic link.
        config.isCompilePipelineParallel = true
        let (splitTasks, _) = createCompileTasksFromResolves(module, config)
        let splitHelperHost = splitTasks.iterator().filter { t => t.fullName == "helper" && t.target == targetConfigName } |> collectArray
        let splitPlugHost = splitTasks.iterator().filter { t => t.fullName == "native_plug" && t.target == targetConfigName } |> collectArray
        @Assert(splitHelperHost.size, 1)
        @Assert(splitPlugHost.size, 2)
        @Assert(splitHelperHost[0].requireTasks.contains(TaskId.Monitor("leaf", targetConfigName, false, false, "")))
        @Assert(splitPlugHost[1].requireTasks.contains(splitHelperHost[0].id))
    } finally {
        crossCompileTarget = savedCross
    }
}

@Test
func guestTasksUsePerTargetOptionsAndFilterWasip3Flags(): Unit {
    let shared = pipelinePackage("shared", Static)
    shared.hasTargetOptions = true
    shared.baseCompileOption = "-O1"
    shared.compileOption = "-O1 --host-only"
    shared.targetCompileOptions[WASM_WASI_TARGET] = "-O1 --guest-flag"
    shared.baseLinkOption = "--base-link"
    shared.linkOption = "--base-link --host-link"
    shared.targetLinkOptions[WASM_WASI_TARGET] = "--base-link --guest-link"

    let guest = pipelinePackage("guest", Exe)
    guest.pluginTarget = Some("wasm")
    guest.requires.add("shared")

    let app = pipelinePackage("app", Exe)
    app.requires.add("shared")

    let config = BuildConfig()
    config.isCrossCompile = true
    let savedCross = crossCompileTarget
    crossCompileTarget = WASM_WASIP3_TARGET
    try {
        config.compilerFlags = ArrayList<String>(["--wasm-async", "--wasm-wit=/tmp/a.wit", "--wasm-wide-arithmetic"])
        config.globalConfig.originDir = "target"
        config.globalConfig.nativeDir = "target/release"
        config.globalConfig.targetDir = "target/wasm32-wasip3/release"
        let module = ModuleResolve(resolves: ArrayList([shared, guest, app]))
        config.packageList = PackageList(module.resolves)
        let (tasks, _) = createCompileTasksFromResolves(module, config)
        let guestTask = (tasks.iterator().filter { t => t.fullName == "guest" } |> collectArray)[0]
        let appTask = (tasks.iterator().filter { t => t.fullName == "app" } |> collectArray)[0]
        let sharedWasi = (tasks.iterator().filter { t => t.fullName == "shared" && t.target == WASM_WASI_TARGET } |> collectArray)[0]
        @Assert(guestTask.target, WASM_WASI_TARGET)
        @Assert(!guestTask.compilerFlags.contains("--wasm-async"))
        @Assert(!guestTask.compilerFlags.contains("--wasm-wit=/tmp/a.wit"))
        @Assert(guestTask.compilerFlags.contains("--wasm-wide-arithmetic"))
        @Assert(appTask.target, WASM_WASIP3_TARGET)
        @Assert(appTask.compilerFlags.contains("--wasm-async"))
        @Assert(sharedWasi.compileOption, "-O1 --guest-flag")
        @Assert(sharedWasi.linkOption, "--base-link --guest-link")
    } finally {
        crossCompileTarget = savedCross
    }
}

@Test
func compilerPluginOutputsUseCheckContentsAndRejectObsoleteCheckExistsCache(): Unit {
    @Assert(verifyPluginArtifactCheckKindAndLegacyRejection(Exe, WASM_WASI_TARGET))
    @Assert(verifyPluginArtifactCheckKindAndLegacyRejection(Dynamic, targetConfigName))
}

@Test
func macroSubpackageInsidePluginModuleGetsDynamicAndCompileMacro(): Unit {
    let macroSub = pipelinePackage("myplug.macros", CompilerPlugin)
    macroSub.rootPkgName = "myplug"
    macroSub.isMacroPackage = true
    macroSub.pluginTarget = Some("wasm")
    let rootPlug = pipelinePackage("myplug", CompilerPlugin)
    rootPlug.pluginTarget = Some("wasm")
    rootPlug.requires.add("myplug.macros")

    let dm = DepModel(GlobalConfig())
    dm.packageDepMap["myplug.macros"] = macroSub
    dm.packageDepMap["myplug"] = rootPlug
    dm.readyPkgs = ArrayList<String>(["myplug.macros", "myplug"])
    let config = BuildConfig()
    let toml = TomlInfo()
    let resolved = prepareResolvedPackages(config, toml, dm, true).getOrThrow()
    let macroResolved = resolved.resolves[0]
    @Assert(macroResolved.outputType, Dynamic)
    @Assert(macroResolved.pluginTarget.isNone())
    let macroTask = CompileTask(
        id: TaskId.Compile("myplug.macros", targetConfigName, false, false, Dynamic, ""),
        fullName: "myplug.macros",
        filename: "myplug.macros",
        outputType: Dynamic,
        target: targetConfigName,
        isMacro: true
    )
    @Assert(getTypeCommand(macroTask).contains("--compile-macro"))
}

@Test
func failedConsumerInvalidatedAndTransitiveArchiveTrackedInCache(): Unit {
    let tmpBase = Path(getVariable("TMPDIR") ?? "/tmp")
    let root = Directory.createTemp(tmpBase)
    try {
        @Assert(verifyFailedConsumerInvalidationAndTransitiveHash(root))
    } finally {
        remove(root, recursive: true)
    }
}

@Test
func gitRefResolutionSeparatesBranchFromAnnotatedTagAndPeelsCommit(): Unit {
    let tmpBase = Path(getVariable("TMPDIR") ?? "/tmp")
    let root = Directory.createTemp(tmpBase)
    try {
        let repo = root.join("repo").toString()
        let checkout = root.join("checkout").toString()
        Directory.create(repo, recursive: true)
        @Assert(execWithOutput("git", ArrayList<String>(["-C", repo, "init", "-q"]))[0])
        @Assert(execWithOutput("git", ArrayList<String>(["-C", repo, "config", "user.email", "t@t"]))[0])
        @Assert(execWithOutput("git", ArrayList<String>(["-C", repo, "config", "user.name", "t"]))[0])
        File.writeTo(Path(repo).join("a.txt"), "v1".toArray())
        @Assert(execWithOutput("git", ArrayList<String>(["-C", repo, "add", "a.txt"]))[0])
        @Assert(execWithOutput("git", ArrayList<String>(["-C", repo, "commit", "-q", "-m", "c1"]))[0])
        let c1 = execWithOutput("git", ArrayList<String>(["-C", repo, "rev-parse", "HEAD"]))[1].trimAscii()
        @Assert(execWithOutput("git", ArrayList<String>(["-C", repo, "tag", "-a", "v1", "-m", "annotated v1"]))[0])
        File.writeTo(Path(repo).join("a.txt"), "v2".toArray())
        @Assert(execWithOutput("git", ArrayList<String>(["-C", repo, "commit", "-q", "-a", "-m", "c2"]))[0])
        let c2 = execWithOutput("git", ArrayList<String>(["-C", repo, "rev-parse", "HEAD"]))[1].trimAscii()
        @Assert(execWithOutput("git", ArrayList<String>(["-C", repo, "branch", "v1", c2]))[0])

        let cli = GitCli()
        // Same short name 'v1' exists as both branch (c2) and annotated tag (peels to c1).
        @Assert(cli.getCommitHashFromName(repo, Some("v1"), None), Some(c2))
        @Assert(cli.getCommitHashFromName(repo, None, Some("v1")), Some(c1))

        // Cloning with peeled commit c1 must stay valid across clearMismatchedCheckout.
        Directory.create(checkout, recursive: true)
        @Assert(cli.clone(repo, checkout, c1))
        @Assert(cli.clearMismatchedCheckout(Path(checkout), repo, c1))
        @Assert(exists(Path(checkout).join("a.txt")))
    } finally {
        remove(root, recursive: true)
    }
}

@Test
func targetOptionsExpandEnvVarsOriginFixOptionsAndPackageConfiguration(): Unit {
    let envKey = "CJPM_W3_TEST_FLAG"
    setVariable(envKey, "w3val")
    try {
        let toml = TomlInfo()
        toml.isPkgConfig = true
        toml.pkg.name = "demo"
        toml.pkg.cjcVersion = "1.1.0"
        toml.pkg.version = "0.1.0"
        toml.pkg.outputType = Static
        toml.pkg.compileOption = #"--cfg base=${CJPM_W3_TEST_FLAG}"#
        toml.pkg.linkOption = #"-rpath=${ORIGIN}/lib -L${CJPM_W3_TEST_FLAG}"#
        let wasiCfg = TargetConfig()
        wasiCfg.commonTargetInfo.compileOption = #"--cfg guest=${CJPM_W3_TEST_FLAG}"#
        wasiCfg.commonTargetInfo.linkOption = #"-rpath=${ORIGIN}/wasi"#
        toml.targetConfigMap[WASM_WASI_TARGET] = wasiCfg
        let pkgCfg = PackageConfiguration()
        pkgCfg.compileOption = "--cfg pkgcfg=1"
        toml.pkg.packageConfiguration["demo"] = pkgCfg

        toml.collectTargetOptions(false)
        toml.replaceJsonEnvVars()
        @Assert(toml.pkg.baseCompileOption, "--cfg base=w3val")
        @Assert(toml.pkg.baseLinkOption, #"-rpath=$ORIGIN/lib -Lw3val"#)
        @Assert(toml.pkg.targetCompileOptions[WASM_WASI_TARGET], "--cfg base=w3val --cfg guest=w3val")
        @Assert(toml.pkg.targetLinkOptions[WASM_WASI_TARGET], #"-rpath=$ORIGIN/lib -Lw3val -rpath=$ORIGIN/wasi"#)

        let dm = DepModel(GlobalConfig())
        let item = ResolveItem(toml)
        item.fullName = "demo"
        item.nativeCompileOption = "--cfg host=1"
        dm.packageDepMap["demo"] = item
        @Assert(dm.processPackageConfiguration(toml.pkg))
        @Assert(item.baseCompileOption.contains("--cfg pkgcfg=1"))
        @Assert(item.targetCompileOptions[WASM_WASI_TARGET].contains("--cfg pkgcfg=1"))
        @Assert(item.nativeCompileOption.contains("--cfg pkgcfg=1"))
    } finally {
        removeVariable(envKey)
    }
}

@Test
func nativeBuildMacroDependingOnWasmPluginSubpackageGetsHostProducer(): Unit {
    let util = pipelinePackage("plug.util", Static)
    util.rootPkgName = "plug"
    util.pluginTarget = Some("wasm")
    let mac = pipelinePackage("plug.macros", Dynamic)
    mac.rootPkgName = "plug"
    mac.isMacroPackage = true
    mac.requires.add("plug.util")
    let root = pipelinePackage("plug", Exe)
    root.pluginTarget = Some("wasm")
    root.requires.add(all: ["plug.macros", "plug.util"])

    let config = BuildConfig()
    config.isCrossCompile = false
    config.isCompilePipelineParallel = false
    config.globalConfig.originDir = "target"
    config.globalConfig.nativeDir = "target/release"
    config.globalConfig.targetDir = "target/release"
    let module = ModuleResolve(resolves: ArrayList([util, mac, root]))
    config.packageList = PackageList(module.resolves)
    let (tasks, _) = createCompileTasksFromResolves(module, config)

    let utilHost = tasks.iterator().filter { t => t.fullName == "plug.util" && t.target == targetConfigName } |> collectArray
    let utilWasm = tasks.iterator().filter { t => t.fullName == "plug.util" && t.target == WASM_WASI_TARGET } |> collectArray
    let macTasks = tasks.iterator().filter { t => t.fullName == "plug.macros" } |> collectArray
    let rootTasks = tasks.iterator().filter { t => t.fullName == "plug" } |> collectArray
    @Assert(utilHost.size, 1)
    @Assert(utilWasm.size, 1)
    @Assert(macTasks.size, 1)
    @Assert(rootTasks.size, 1)
    @Assert(macTasks[0].requireTasks.contains(utilHost[0].id))
    @Assert(!macTasks[0].requireTasks.contains(utilWasm[0].id))
    @Assert(rootTasks[0].requireTasks.contains(macTasks[0].id))
    @Assert(rootTasks[0].requireTasks.contains(utilWasm[0].id))
}

@Test
func secondaryGuestStripsPrimaryFlagsSeparatedPairsAndComponentThreads(): Unit {
    // 1. Separated pairs and primary-target-only flags are stripped cleanly without leaking values.
    let rawFlags = ArrayList<String>([
        "--wasm-async",
        "--wasm-wit", "/tmp/iface.wit",
        "--wasm-world", "my-world",
        "--wasm-adapter", "/tmp/adapter.wasm",
        "--target-features", "+avx2",
        "--target-features=+sse4.2",
        "--freestanding",
        "--runtime-abi", "legacy-c",
        "--runtime-abi=cangjie",
        "--pgo-use", "/tmp/prof.data",
        "--pgo-use=/tmp/prof2.data",
        "--pgo-gen=/tmp/out",
        "--wasm-wide-arithmetic"
    ])
    let guestFiltered = compilerFlagsForTarget(rawFlags, WASM_WASI_TARGET, secondaryGuest: true)
    @Assert(guestFiltered.size, 1)
    @Assert(guestFiltered[0], "--wasm-wide-arithmetic")

    // 2. --wasm-threads is emitted on WASI P1, but suppressed on component targets (P2/P3).
    let p1Task = CompileTask(
        id: TaskId.Compile("p1", WASM_WASI_TARGET, false, false, Exe, ""),
        targetPath: "target",
        fullName: "p1",
        filename: "p1",
        outputType: Exe,
        target: WASM_WASI_TARGET,
        isCrossCompile: true,
        wasmThreads: true
    )
    let p2Task = p1Task.copy(
        id: TaskId.Compile("p2", WASM_WASIP2_TARGET, false, false, Exe, ""),
        fullName: "p2",
        filename: "p2",
        target: WASM_WASIP2_TARGET
    )
    let p3Task = p1Task.copy(
        id: TaskId.Compile("p3", WASM_WASIP3_TARGET, false, false, Exe, ""),
        fullName: "p3",
        filename: "p3",
        target: WASM_WASIP3_TARGET
    )
    @Assert(appendCommandOptions(p1Task).contains("--wasm-threads"))
    @Assert(!appendCommandOptions(p2Task).contains("--wasm-threads"))
    @Assert(!appendCommandOptions(p3Task).contains("--wasm-threads"))

    // 3. Static library on component target strips separated --wasm-wit pair too.
    let staticComp = CompileTask(
        id: TaskId.Compile("lib", WASM_WASIP2_TARGET, false, false, Static, ""),
        targetPath: "target",
        fullName: "lib",
        filename: "lib",
        outputType: Static,
        target: WASM_WASIP2_TARGET,
        isCrossCompile: true,
        compilerFlags: ArrayList<String>(["--wasm-wit", "/tmp/a.wit", "--wasm-wide-arithmetic"])
    )
    let staticOpts = appendCommandOptions(staticComp)
    @Assert(!staticOpts.contains("--wasm-wit"))
    @Assert(!staticOpts.contains("/tmp/a.wit"))
    @Assert(staticOpts.contains("--wasm-wide-arithmetic"))
}

@Test
func taskIdsPreserveDirectoryDelimitersAndLegacyForms(): Unit {
    for (id in [TaskId.ReadPackageSource("pkg", "src|extra~dir"),
        TaskId.Compile("pkg", "native", true, false, Static, "|src|"),
        TaskId.Compile("pkg", "", false, false, Exe, ""),
        TaskId.Link("pkg", "native", false, true, Exe, "src|extra"),
        TaskId.Monitor("pkg", "native", true, true, "a||b"),
        TaskId.ReadCompilerOptions("compile~pkg|native|true|false|static|src|extra"),
        TaskId.BuildScriptCompile]) {
        @Expect(TaskId.deserialize(id.serialize()), id)
    }
    for (legacy in ["read~pkg", "compile~pkg|native|true|false|static", "link~pkg|native|false|true|executable",
        "monitor~pkg|native|true|true"]) {
        @Expect(TaskId.fromString(legacy).toString(), legacy + "|")
    }
}

@Test
func malformedTaskIdsReportDataModelErrors(): Unit {
    for (text in ["read", "read~", "~pkg", "options~", "compile~pkg|native|true|false", "monitor~pkg|native|true",
        "link~pkg|native|true|false", "monitor~pkg|native|bad|false"]) {
        var rejected = false
        try { TaskId.fromString(text) } catch (_: DataModelException) { rejected = true }
        @Expect(rejected)
    }
}

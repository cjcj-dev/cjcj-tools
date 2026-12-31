// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.collection.concurrent.*
import std.convert.*
import std.deriving.Derive
import std.env.getVariable
import std.env.getVariables
import std.fs.*
import std.regex.Regex
import std.sort.sort
import std.sync.*
import std.time.*

import stdx.serialization.serialization.*
import stdx.encoding.json.*

import cjpm.config.*
import cjpm.util.*
import cjpm.watcher.CjoPublicationWatcher

private type MonitorChannel = LinkedBlockingQueue<(MonitorNotification, String)>

enum MonitorNotification {
    | Failed
    | FoundCjoFile
}

/**
 * Self-sufficient compilation unit. 
 * Stores all of the information for constructing a single `cjc` call
 */
public struct CompileTask {
    public CompileTask(
        public let id!: TaskId,
        // The directory, of current `target`
        public let targetDir!: String = "",
        // The value of `--target-dir`: where to dump the compilation result (depends on many factors)
        public let targetPath!: String = "", 
        // The value of `-p`: The location of package files of current source set
        public let packagePath!: String = "", 
        // Is this a product source set (`--output-type` can be of binary)
        public let product!: Bool = false, 
        // Source set directory without the module path prefix. Uniquely identifies source set
        public let sourceSetDir!: String = "", 
        // The feature set header of the package
        public let sourceSetFeatures!: HashSet<Feature> = HashSet(), 
        // e.g. for `cjpm.config` the value would be `cjpm`
        public let rootPkgName!: String = "", 
        // Full package name, e.g. `cjpm.config`
        public let fullName!: String = "", 
        // The expected name of output file without extension
        public let filename!: String = "", 
        // The value of `--output-type`
        public let outputType!: OutputType = Unknown(""), 
        // The target triple passed to `--target` for compilation/cross-compilation
        public let target!: String = "", 
        // `true` if value stored in `target` field is different from host
        public let isCrossCompile!: Bool = false, 
        // A set of option fields from `cjpm.toml` of a module, specialized for this particular package
        public let compileOption!: String = "", 
        public let overrideOption!: String = "", 
        public let optLevel!: ?String = None,
        public let linkOption!: String = "", 
        public let customizedOption!: ArrayList<String> = ArrayList(), 
        // Stores names of all subpackages of a module to combine them into a single compilation unit
        public let subPkgSet!: HashSet<String> = HashSet(), 
        // LTO/combine flags for this task; see lto_combine_mode.cj
        public let combineFlags!: CompileTaskCombineFlags = CompileTaskCombineFlags(),
        // Package is being compiled by `cjpm test`
        public let requiredForTests!: Bool = false, 
        // Include some declarations from testfiles `*_test.cj` of a package.
        public let exportForTests!: Bool = false, 
        // Incoming edges of dependency graph
        public let requireTasks!: HashSet<TaskId> = HashSet(), 
        // All features, asked by different modules of this package. Required for proper selection of product source set
        public let allEnabledFeatures!: HashSet<Feature> = HashSet(), 
        // Mappings from `[[feature]]` array of tables from `cjpm.toml`. Used to provide correct `*.cjo` files in `--import-path`
        public let featureMapping!: FeatureDeducer = FeatureDeducer.empty, 
        // Does this compiler call support AnalysisCompilePerformance
        public let isAnalysisCompilePerformance!: Bool = false, 
        // `true` if:
        //  - this is a parent package of some subpackage
        //  - requiredForTests
        public let hasSubPkgs!: Bool = false, 
        // Is this compilation task for debug build
        public let isDebug!: Bool = false,
        // Compile package with support of `coverage`
        public let isCov!: Bool = false,
        // Compile package with support of `mock`
        public let mockSupported!: Bool = false,
        // Is package a macro package
        public let isMacro!: Bool = false, 
        // Locations of `*.chir` and `*.cjo` of each source set, the current one depends on
        // 0 - CHIR file with declarations to be merged for multiplatform build
        // 1 - The value of `--common-part-cjo` for multiplatform build
        public let prevStageArtifacts!: Array<(String, String)> = Array(), 
        // Whether the source code location is spread between multiple [[source-set]] src-dir
        public let isMultiplatform!: Bool = false, 
        // A list of `-Woff` compiler options
        public let supressed!: ArrayList<String> = ArrayList<String>(),
        // The directory, where `outLogFile` and `errLogFile` are stored
        public let logPath!: String = "",
        // A file for verbose output of `cjpm` when compiling task
        public let outLogFile!: String = "", 
        // A joined file containing `stderr` of a compiler together with `cjpm` errors
        public let errLogFile!: String = "",
        // The value of `--compile-target`
  	    public let compileTargetOutput!: ?OutputType = None,
        // The *.o/obj file generated by a ObjOnly task, as the input of a Link task
  	    public let prevStageObj!: ?String = None,
        // Whether this task requests only `*.cjo` from its Compile dependencies
        public let requiresOnlyTypeInfo!: Bool = false,
        // Package-relative files supplied to the wasm32-js adapter.
        public let wasmJsAssets!: ArrayList<String> = ArrayList(),
        public let wasmThreads!: Bool = false,
        public let compilerFlags!: ArrayList<String> = ArrayList(),
        public let isPluginOutput!: Bool = false,
        public let modulePath!: String = "",
        public let packageVersion!: String = ""
    ) { }

    prop shouldProfileCompilation: Bool {
        get() { isAnalysisCompilePerformance && prevStageObj.isNone() }
    }

    public func copy(
        id!: ?TaskId = None,
        targetDir!: ?String = None,
        targetPath!: ?String = None,
        packagePath!: ?String = None,
        product!: ?Bool = None,
        sourceSetDir!: ?String = None,
        sourceSetFeatures!: ?HashSet<Feature> = None,
        rootPkgName!: ?String = None,
        fullName!: ?String = None,
        filename!: ?String = None,
        outputType!: ?OutputType = None,
        target!: ?String = None,
        isCrossCompile!: ?Bool = None,
        compileOption!: ?String = None,
        overrideOption!: ?String = None,
        optLevel!: ??String = None<?String>,
        linkOption!: ?String = None,
        customizedOption!: ?ArrayList<String> = None,
        subPkgSet!: ?HashSet<String> = None,
        combineFlags!: ?CompileTaskCombineFlags = None,
        requiredForTests!: ?Bool = None,
        exportForTests!: ?Bool = None,
        requireTasks!: ?HashSet<TaskId> = None,
        allEnabledFeatures!: ?HashSet<Feature> = None,
        featureMapping!: ?FeatureDeducer = None,
        isAnalysisCompilePerformance!: ?Bool = None,
        hasSubPkgs!: ?Bool = None,
        isDebug!: ?Bool = None,
        isCov!: ?Bool = None,
        mockSupported!: ?Bool = None,
        isMacro!: ?Bool = None,
        prevStageArtifacts!: ?Array<(String, String)> = None,
        isMultiplatform!: ?Bool = None,
        supressed!: ?ArrayList<String> = None,
        logPath!: ?String = None,
        outLogFile!: ?String = None,
        errLogFile!: ?String = None,
        compileTargetOutput!: ??OutputType = None<?OutputType>,
        prevStageObj!: ??String = None<?String>,
        requiresOnlyTypeInfo!: ?Bool = None,
        wasmJsAssets!: ?ArrayList<String> = None,
        wasmThreads!: ?Bool = None,
        compilerFlags!: ?ArrayList<String> = None,
        isPluginOutput!: ?Bool = None,
        modulePath!: ?String = None,
        packageVersion!: ?String = None
    ): CompileTask {
        CompileTask(
            id: id ?? this.id,
            targetDir: targetDir ?? this.targetDir,
            targetPath: targetPath ?? this.targetPath,
            packagePath: packagePath ?? this.packagePath,
            product: product ?? this.product,
            sourceSetDir: sourceSetDir ?? this.sourceSetDir,
            sourceSetFeatures: sourceSetFeatures ?? this.sourceSetFeatures,
            rootPkgName: rootPkgName ?? this.rootPkgName,
            fullName: fullName ?? this.fullName,
            filename: filename ?? this.filename,
            outputType: outputType ?? this.outputType,
            target: target ?? this.target,
            isCrossCompile: isCrossCompile ?? this.isCrossCompile,
            compileOption: compileOption ?? this.compileOption,
            overrideOption: overrideOption ?? this.overrideOption,
            optLevel: optLevel ?? this.optLevel,
            linkOption: linkOption ?? this.linkOption,
            customizedOption: customizedOption ?? this.customizedOption,
            subPkgSet: subPkgSet ?? this.subPkgSet,
            combineFlags: combineFlags ?? this.combineFlags,
            requiredForTests: requiredForTests ?? this.requiredForTests,
            exportForTests: exportForTests ?? this.exportForTests,
            requireTasks: requireTasks ?? this.requireTasks,
            allEnabledFeatures: allEnabledFeatures ?? this.allEnabledFeatures,
            featureMapping: featureMapping ?? this.featureMapping,
            isAnalysisCompilePerformance: isAnalysisCompilePerformance ?? this.isAnalysisCompilePerformance,
            hasSubPkgs: hasSubPkgs ?? this.hasSubPkgs,
            isDebug: isDebug ?? this.isDebug,
            isCov: isCov ?? this.isCov,
            mockSupported: mockSupported ?? this.mockSupported,
            isMacro: isMacro ?? this.isMacro,
            prevStageArtifacts: prevStageArtifacts ?? this.prevStageArtifacts,
            isMultiplatform: isMultiplatform ?? this.isMultiplatform,
            supressed: supressed ?? this.supressed,
            logPath: logPath ?? this.logPath,
            outLogFile: outLogFile ?? this.outLogFile,
            errLogFile: errLogFile ?? this.errLogFile,
            compileTargetOutput: compileTargetOutput ?? this.compileTargetOutput,
            prevStageObj: prevStageObj ?? this.prevStageObj,
            requiresOnlyTypeInfo: requiresOnlyTypeInfo ?? this.requiresOnlyTypeInfo,
            wasmJsAssets: wasmJsAssets ?? this.wasmJsAssets,
            wasmThreads: wasmThreads ?? this.wasmThreads,
            compilerFlags: compilerFlags ?? this.compilerFlags,
            isPluginOutput: isPluginOutput ?? this.isPluginOutput,
            modulePath: modulePath ?? this.modulePath,
            packageVersion: packageVersion ?? this.packageVersion
        )
    }
}

func parallelBuild(module: ModuleResolve, buildConfig: BuildConfig): Bool {
    let engine = initializeEngine(buildConfig)
    let (compileTasksData, typeInfoOnlyDeps) = createCompileTasksFromResolves(
        module, buildConfig
    )

    registerCompileTasks(
        compileTasksData, typeInfoOnlyDeps, buildConfig, engine
    )
    
    engine.askAll()

    let result = executeWithFileWatcher(engine.publicationChannels) { =>
        engine.execute()
    }

    if (!buildConfig.exportCompileCommands.isEmpty()) {
        // Export every selected compile task, including cache hits, using the
        // compiler argument builder. Runtime scheduler -j admission is not
        // a semantic input and is deliberately not part of the database.
        for (task in compileTasksData) {
            let args = constructCjcInvocation(task, buildConfig)
            recordCompileCommand(task, args, buildConfig)
        }
    }

    buildConfig.rebuildList = collectRebuildList(engine)

    if (!buildConfig.rebuildList.isEmpty()) {
        buildConfig.isRebuild = true
    }

    return match(result) {
        case Rebuild | Cached => true
        case Fatal => false
    }
}

private func executeWithFileWatcher<T>(channels: HashMap<String, MonitorChannel>, body: () -> T): T {
    if (channels.isEmpty()) { return body() }
    let watcher = CjoPublicationWatcher(channels.keys().toArray(), { path =>
        channels[path].add((MonitorNotification.FoundCjoFile, "watcher"))
    }, { =>
        for (channel in channels.values()) { channel.add((MonitorNotification.Failed, "watcher")) }
    })
    let cjoWatcherFuture = spawn { => watcher.run() }
    let result = try {
        body()
    } finally {
        watcher.stop()
        try { let _ = cjoWatcherFuture.get() } finally { watcher.clean() }
    }

    result
}

private func initializeEngine(buildConfig: BuildConfig): IncrementalEngine {
    IncrementalEngine(
        cacheLocation: Path(buildConfig.globalConfig.targetDir).join(INCREMENTAL_CACHE),
        config: EngineConfig(
            incremental: buildConfig.isIncremental,
            verbose: buildConfig.globalConfig.isVerbose,
            jobs: maxParallelSize
        )
    )
}

private func pluginGuestTarget(item: ResolveItem): String {
    if (isWasmWasiTarget(crossCompileTarget) || crossCompileTarget == WASM_WASIP2_TARGET) {
        crossCompileTarget
    } else { item.pluginWasiTarget }
}

// Resolves are producer-first. Walk back from each guest before registering
// tasks so shared and transitive source dependencies get one producer per ABI.
private func pluginDependencyTargets(module: ModuleResolve, config: BuildConfig): HashMap<String, HashSet<String>> {
    let targets = HashMap<String, HashSet<String>>()
    for (i in (module.resolves.size - 1)..=0 : -1) {
        let item = module.resolves[i]
        if (config.packageList.isMacro(item.fullName)) { continue }
        let required = targets.get(item.fullName) ?? HashSet<String>()
        if (item.pluginTarget == Some("wasm")) { required.add(pluginGuestTarget(item)) }
        if (required.isEmpty()) { continue }
        let dependencies = item.requires.iterator() |> concat(item.superPkgCfg?.subPkgSet ?? HashSet<String>())
        for (name in dependencies where !config.packageList.isMacro(name)) {
            if (!targets.contains(name)) { targets[name] = HashSet<String>() }
            targets[name].add(all: required)
        }
    }
    targets
}

// Propagate host requirements transitively from all host consumers so shared or
// Wasm-plugin subpackages depended on by macros or host packages get a host producer.
private func pluginHostDependencies(module: ModuleResolve, config: BuildConfig): HashSet<String> {
    let required = HashSet<String>()
    for (i in (module.resolves.size - 1)..=0 : -1) {
        let item = module.resolves[i]
        let isHostConsumer = item.pluginTarget == Some("native") || config.packageList.isMacro(item.fullName) ||
            (!config.isCrossCompile && item.pluginTarget != Some("wasm"))
        if (!isHostConsumer && !required.contains(item.fullName)) { continue }
        required.add(item.fullName)
        let dependencies = item.requires.iterator() |> concat(item.superPkgCfg?.subPkgSet ?? HashSet<String>())
        for (name in dependencies) {
            required.add(name)
        }
    }
    required
}

func createCompileTasksFromResolves(
    module: ModuleResolve,
    buildConfig: BuildConfig
): (ArrayList<CompileTask>, HashSet<TaskId>) {
    // The `--output-type` for `exe` files is set to `staticlib` when compiling it via `cjpm test`
    // So the output type has to be a part of task identifier
    let productTasks = HashMap<String, HashMap<String, TaskId>>()
    let guestTargets = pluginDependencyTargets(module, buildConfig)
    let hostDeps = pluginHostDependencies(module, buildConfig)
    let selectedProducers = HashSet<String>()
    for (r in module.resolves where r.hasProdFiles) {
        selectedProducers.add(r.fullName)
    }
    module.resolves.iterator().fold((ArrayList<CompileTask>(), HashSet<TaskId>())) { acc, r: ResolveItem =>
        if (!r.hasProdFiles) {
            return acc
        }
        let (compileTasksData, typeInfoOnlyDeps) = acc
        let compileTasks = createPackageCompileTasks(r, buildConfig, productTasks,
            guestTargets: guestTargets.get(r.fullName) ?? HashSet<String>(),
            needsHost: hostDeps.contains(r.fullName) && (buildConfig.isCrossCompile || r.pluginTarget == Some("wasm")),
            selectedProducers: selectedProducers)
        for (compileTask in compileTasks) {
            for (depTaskId in compileTask.requireTasks
                where compileTask.requiresOnlyTypeInfo && depTaskId.hasTypeInfo 
            ) {
                typeInfoOnlyDeps.add(depTaskId)
            }
            compileTasksData.add(compileTask)
        }
        acc
    }
}

private func registerCompileTasks(
    compileTasksData: ArrayList<CompileTask>,
    typeInfoOnlyDeps: HashSet<TaskId>,
    buildConfig: BuildConfig,
    engine: IncrementalEngine
): Unit {
    let mappedTaskIds = HashMap<TaskId, TaskId>()
    let sdkByTarget = HashMap<String, Array<String>>()

    // When switcing between `isCompilePipelineParralel` and regular modes
    // we need `Compile` task to return the same hash as `Monitor`
    // This allows us to not recompile other modules
    func extractCjo(compileTask: CompileTask): Unit {
        let task = engine.taskContext.taskStorage[compileTask.id]
        match (task) {
            case t: Task<ArtifactGroup> =>
                let mapped = t.map { ag: ArtifactGroup => ag.cjo }
                mappedTaskIds.add(compileTask.id, mapped.id)
            case _ => ()
        }
    }

    for (compileTask in compileTasksData) {
        registerReadSourceTask(engine, compileTask)
        let target = compileTask.target
        if (isWasmTarget(target) && !sdkByTarget.contains(target)) {
            sdkByTarget[target] = getWasmSdkCacheOptions(target)
        }
        registerReadCompilerOptionsTask(engine, compileTask, buildConfig, sdkByTarget.get(target) ?? [])

        let taskDeps = if (!buildConfig.isCompilePipelineParallel && compileTask.requiresOnlyTypeInfo) {
            let mappedDepTasks = ArrayList<TaskId>()
            for (depId in compileTask.requireTasks) {
                if (let Some(mappedId) <- mappedTaskIds.get(depId)) {
                    mappedDepTasks.add(mappedId)
                } else {
                    mappedDepTasks.add(depId)
                }
            }
            mappedDepTasks.toArray()
        } else {
            compileTask.requireTasks.toArray()
        }

        let invocationDeps = ArrayList<TaskId>(taskDeps)
        invocationDeps.add(TaskId.ReadCompilerOptions(compileTask.id.toString()))
        registerCompilerCallTaskWithDeps(engine, compileTask, invocationDeps.toArray(), buildConfig)

        let monitorId = TaskId.Monitor(
            compileTask.fullName, 
            compileTask.target, 
            compileTask.isDebug, 
            compileTask.mockSupported, 
            compileTask.sourceSetDir
        )

        // Only the compile stage publishes a CJO. A split link shares its package name.
        if (compileTask.id.hasTypeInfo && typeInfoOnlyDeps.contains(monitorId)) {
            registerMonitorTask(engine, compileTask, monitorId)
        }

        // Macro consumers execute the library even when other imports need only a CJO.
        if (!buildConfig.isCompilePipelineParallel && !compileTask.isMacro && typeInfoOnlyDeps.contains(compileTask.id)) {
            extractCjo(compileTask)
        }
    }
}

private func collectRebuildList(engine: IncrementalEngine): HashSet<String> {
    engine.rebuiltTasks.iterator().filterMap { it: TaskId =>
        match (it) {
            case Compile(fullName, _, _, _, _, _) => fullName
            case _ => None
        }
    } |> collectHashSet
}

private func createArtifactGroup(compileTask: CompileTask): ArtifactGroup {
    func cjo(): Artifact { 
        Artifact(Path(compileTask.targetPath).join("${swapOrgName(compileTask.fullName)}.cjo").toString(), CheckContents)
    }
    func artifact(name: String, checkKind: ArtifactCheckKind): Artifact { 
        Artifact(Path(compileTask.targetPath).join(name).toString(), checkKind) 
    }
    func wasmJsProduct(name: String, archive!: Bool = false): ArtifactGroup {
        let stem = if (archive) { name } else { name.removeSuffix(".wasm") }
        let files = ArrayList<Artifact>([
            artifact("${name}.wasm-js-exports", CheckContents),
            artifact("${stem}.providers", CheckOptionalTree)
        ])
        if (archive) {
            // Asset edits can leave both the archive and its declarations unchanged.
            for (asset in compileTask.wasmJsAssets) {
                files.add(Artifact(Path(compileTask.modulePath).join(asset).toString(), CheckContents))
            }
        } else {
            files.add(artifact("${stem}.mjs", CheckContents))
            files.add(artifact("${stem}.d.mts", CheckContents))
        }
        ArtifactGroup(artifact(name, CheckContents), cjo(), additional: files.toArray())
    }

    match (compileTask.outputType) {
        case Static => 
            let name = if (compileTask.combineFlags.isLto && !isIosLtoCombineLinkTask(compileTask)) {
                makeLtoName(compileTask.filename)
            } else {
                makeCangjieStaticlibName(compileTask.filename)
            }
            if (isWasmJsTarget(compileTask.target)) {
                return wasmJsProduct(name, archive: true)
            }
            ArtifactGroup(artifact(name, CheckContents), cjo())
        case Dynamic =>
            let name = if (compileTask.isMacro) { 
                makeTargetMacroName(compileTask.filename, compileTask.target) 
            } else {
                makeTargetDylibName(compileTask.filename, compileTask.target)
            }
            if (isWasmJsTarget(compileTask.target)) {
                return wasmJsProduct(name)
            }
            ArtifactGroup(artifact(name, CheckContents), cjo())
        case Exe => 
            let name = makeTargetExeName(compileTask.filename, compileTask.target)
            if (isWasmJsTarget(compileTask.target)) {
                return wasmJsProduct(name)
            }
            ArtifactGroup(artifact(name, CheckContents), cjo())
        case Chir => 
            let name = "${swapOrgName(compileTask.fullName)}.chir"
            ArtifactGroup(artifact(name, CheckContents), cjo())
        case Obj => 
            let name = getOutput(compileTask).getOrThrow()
            ArtifactGroup(artifact(name, CheckContents), cjo())
        case CompilerPlugin | Unknown(_) => ArtifactGroup(Artifact("", CheckExists), cjo())
    }
}

// Create task which computes the hash of source files in the directory without `*_test.cj` files
private func registerReadSourceTask(engine: IncrementalEngine, compileTask: CompileTask): Unit {
    let id = TaskId.ReadPackageSource(compileTask.fullName, compileTask.sourceSetDir)
    // In case of macro package cross compilation this task can be added twice
    if (engine.taskContext.taskStorage.contains(id)) {
        return
    }
    engine.taskContext.createTask(
        id: id,
        dependencies: [],
        comp: { => PackageSource(Path(compileTask.packagePath)) },
        cache: engine.cache
    )
}

// Create task which stores the hash code of compiler options, which are not affecting the stored location of the binary
private func registerReadCompilerOptionsTask(engine: IncrementalEngine, compileTask: CompileTask,
    buildConfig: BuildConfig, wasmSdkInputs: Array<String>): Unit {
    let id = TaskId.ReadCompilerOptions(compileTask.id.toString())

    if (engine.taskContext.taskStorage.contains(id)) {
        return
    }

    // Compile and split-link phases have different options and their own input.
    // Keep test exports, subpackage handling and link flags exactly as emitted.
    let comp: () -> CompilerOptions = { =>
        let res = appendCommandOptions(compileTask)
        res.add(all: compilerInputCacheOptions(res))
        if (let Some(pkg) <- buildConfig.resolveItemMap.get(compileTask.fullName) && !pkg.pluginArgs.isEmpty()) {
            res.add("cjpm-plugins:${pluginCacheKey(pkg)}")
        }
        res.add(all: appendCompilerOptions(compileTask))
        if (!compileTask.linkOption.isEmpty() && compileTask.outputType != Obj &&
            (compileTask.outputType != Static || compileTask.requiredForTests)) {
            res.add(all: linkInputCacheOptions(compileTask.linkOption, buildConfig.globalConfig.rootPath,
                compileTask.modulePath))
        }
        res.add(all: externalDependencyCacheOptions(compileTask, buildConfig))
        if (isWasmTarget(compileTask.target)) {
            res.add(all: wasmSdkInputs)
            res.add(compileTask.modulePath)
            res.add(compileTask.packageVersion)
            res.add(all: wasmAssetCacheOptions(compileTask.modulePath, compileTask.wasmJsAssets))
        }
        if (isWasmJsTarget(compileTask.target) && (compileTask.outputType == Exe || compileTask.outputType == Dynamic)) {
            // Assets from linked archives can change while their .cjo files stay identical.
            let assets = wasmDependencyAssetCacheOptions(getDepSet(compileTask, buildConfig), buildConfig.resolveItemMap)
            res.add("cjpm-wasm-js-dependency-assets:${unorderedHash(assets)}")
        }
        CompilerOptions.fromArgs(res)
    }
    engine.taskContext.createTask(
        id: id,
        dependencies: [],
        comp: comp,
        cache: engine.cache
    )
}

// Create task of compiler call, which returns the locations of expected to be produced artifacts
private func registerCompilerCallTaskWithDeps(engine: IncrementalEngine, compileTask: CompileTask, deps: Array<TaskId>, buildConfig: BuildConfig) {
    let id = compileTask.id
    let artifacts = createArtifactGroup(compileTask)
    
    let comp: () -> ArtifactGroup = { => 
        if (!createDirectory(compileTask.targetPath)) {
            throw Exception(tr("Failed to create directory: `${compileTask.targetPath}`",
                "创建目录失败：`${compileTask.targetPath}`"))
        }
        if (!createDirectory(compileTask.logPath)) {
            throw Exception(tr("Failed to create directory: `${compileTask.logPath}`",
                "创建目录失败：`${compileTask.logPath}`"))
        }
        let cjcCall = constructCjcInvocation(compileTask, buildConfig)
        let envBuilder = EnvironmentBuilder()
        envBuilder.prepend(LD_PATH, buildConfig.globalConfig.ldPath)
        if (!callCompiler(compileTask, cjcCall, envBuilder, buildConfig)) {
            throw Exception(tr("Failed to run task: `${compileTask.id}`", "运行任务失败：`${compileTask.id}`"))
        }
        artifacts
    }
    let task = engine.taskContext.createTask(
        id: id,
        dependencies: deps,
        comp: comp,
        cache: engine.cache,
        validateCached: { cached => cached.matchesSchema(artifacts) }
    )
    task.logFiles = (compileTask.outLogFile, compileTask.errLogFile)
}

// Create monitor task that receives notification from compile task
private func registerMonitorTask(engine: IncrementalEngine, compileTask: CompileTask, monitorId: TaskId) {
    let upstreamId = compileTask.id

    let cjoPath = Path(compileTask.targetPath).join("${swapOrgName(compileTask.fullName)}.cjo").toString()
    let channel = MonitorChannel()
    engine.monitorChannels.add(upstreamId, channel)
    engine.monitorTasks.add(upstreamId, monitorId)
    engine.publicationChannels.add("${cjoPath}.flag", channel)
    
    let (outLogFile, errLogFile) = getLogFile(compileTask.logPath, monitorId)
    
    let comp: () -> Artifact = { => 
        if (!createDirectory(compileTask.logPath)) {
            throw Exception(tr("Failed to create directory: `${compileTask.logPath}`",
                "创建目录失败：`${compileTask.logPath}`"))
        }

        let monitorDiagnosticsEnabled = engine.config.verbose || getVariable("CJPM_WAIT_DEPS_DIAG").isSome()
        
        if (!engine.dirtyTasks.contains(upstreamId)) {
            if (monitorDiagnosticsEnabled) {
                let msg = "[Monitor] derived from cached result for ${cjoPath}\n"
                createAndWriteFile(outLogFile, msg)
            }
            return Artifact(cjoPath, CheckContents)
        }

        let (result, source) = channel.remove()
        if (let Some(_) <- getVariable("CJPM_WAIT_DEPS_DIAG")) {
            eprintln("[CJPM_MONITOR] source=${source} path=${cjoPath}")
        }
        match (result) {
            case FoundCjoFile =>
                if (monitorDiagnosticsEnabled) {
                    let msg = "[Monitor] received 'FoundCjoFile' notification for ${cjoPath}\n"
                    createAndWriteFile(outLogFile, msg)
                }
            case Failed =>
                if (monitorDiagnosticsEnabled) {
                    let msg = "[Monitor] received 'Failed' notification for ${cjoPath}\n"
                    createAndWriteFile(errLogFile, msg)
                }
                throw Exception()
        }
        Artifact(cjoPath, CheckContents)
    }

    let task = engine.taskContext.createTask(
        id: monitorId,
        dependencies: [upstreamId],
        comp: comp,
        cache: engine.cache
    )
    task.logFiles = (outLogFile, errLogFile)
}

// Standard compilation database, from selected tasks (never history/log scraping).
private func recordCompileCommand(task: CompileTask, args: ArrayList<String>, config: BuildConfig): Unit {
    if (config.exportCompileCommands.isEmpty() || task.prevStageObj.isSome()) { return }
    let arguments = ArrayList<JsonValue>([JsonString(state.cjcPath)])
    for (arg in args) { arguments.add(JsonString(arg)) }
    let directory = if (isWasmJsTarget(task.target)) { task.modulePath } else { canonicalize(".").toString() }
    synchronized(config.compileCommandsMutex) {
        for (file in PackageSource(Path(task.packagePath)).files()) {
            let row = JsonObject()
            row.put("directory", JsonString(directory))
            row.put("file", JsonString(file.path.toString()))
            row.put("arguments", JsonArray(arguments))
            if (let Some(output) <- getOutput(task)) {
                row.put("output", JsonString(Path(task.targetPath).join(output).toString()))
            }
            config.compileCommands[task.id.toString() + "|" + file.path.toString()] = row.toString()
        }
    }
}

// TASK OUTPUTS
private struct PackageSource <: Serializable<PackageSource> {
    PackageSource(
        let dirpath: Path
    ) { }

    public func files(): Array<FileInfo> {
        return Directory.readFrom(dirpath).iterator()
            .filter { it => it.isRegular() && it.name.endsWith(".cj") && !it.name.endsWith("_test.cj") }
            .map { it => FileInfo(canonicalize(it.path)) } |> collectArray
    }

    public func serialize(): DataModel {
        dirpath.toString().serialize()
    }

    public static func deserialize(dm: DataModel): PackageSource {
        let dmstr = dm as DataModelString ?? throw DataModelException("this data is not DataModelString")
        PackageSource(Path(dmstr.getValue()))
    }
}
extend PackageSource <: SerializableIncData<PackageSource> {
    public func incHash(): ?Hash {
        if (exists(dirpath) && FileInfo(canonicalize(dirpath)).isDirectory()) {
            return Directory.readFrom(dirpath).iterator()
                .filter { it => it.isRegular() &&
                    it.name.endsWith(".cj") &&
                    !it.name.endsWith("_test.cj")
                }
                .map { it =>
                    let name = it.name
                    let source = String.fromUtf8(File.readFrom(it.path))
                    "${name.size}:${name}${source.size}:${source}"
                } |>
                unorderedHash
        }
        return None
    }
}

func pluginCacheKey(pkg: ResolveItem): String {
    if (pkg.pluginArgs.isEmpty()) { return "" }
    let inputs = pkg.pluginArgs.clone()
    inputs.add(all: pkg.pluginHashes)
    return CompilerOptions.fromArgs(inputs).optionsHash.toString()
}

private struct CompilerOptions <: Serializable<CompilerOptions> {
    CompilerOptions(
        let optionsHash: Hash
    ) {}
    public func serialize(): DataModel {
        optionsHash.serialize()
    }

    public static func deserialize(dm: DataModel): CompilerOptions {
        let dmint = dm as DataModelInt ?? throw DataModelException("this data is not DataModelInt")
        CompilerOptions(dmint.getValue())
    }

    static func fromArgs(options: ArrayList<String>): CompilerOptions {
        // Preserve argv boundaries: ["a b"] and ["a", "b"] are distinct inputs.
        let encoded = options.iterator() |> map { arg: String => "${arg.size}:${arg}" } |> collectString(delimiter: "")
        CompilerOptions(encoded.hashCode())
    }
}

extend CompilerOptions <: SerializableIncData<CompilerOptions> {
    public func incHash(): ?Hash {
        return optionsHash
    }
}

@Derive[Equatable]
private enum ArtifactCheckKind <: ToString & Serializable<ArtifactCheckKind> {
    | CheckExists
    | CheckContents
    | CheckOptionalTree

    public func toString(): String {
        match (this) {
            case CheckExists => "check-exists"
            case CheckContents => "check-contents"
            case CheckOptionalTree => "check-optional-tree"
        }
    }

    public func serialize(): DataModel {
        DataModelString(this.toString())
    }

    static func fromString(value: String): ArtifactCheckKind {
        match (value) {
            case "check-exists" => CheckExists
            case "check-contents" => CheckContents
            case "check-optional-tree" => CheckOptionalTree
            case _ => throw Exception("Unknown kind of aftifact checking: `${value}`")
        }
    }

    public static func deserialize(dm: DataModel): ArtifactCheckKind {
        let dmstr = match (dm) {
            case dmstr: DataModelString => dmstr
            case _ => throw DataModelException("this is not DataModelString")
        }
        fromString(dmstr.getValue())
    }
}

func hashArtifactFile(path: Path): ?Hash {
    try {
        let file = FileInfo(canonicalize(path))
        if (!file.isRegular()) {
            return None
        }
        var hasher = DefaultHasher()
        try (input = File(file.path, OpenMode.Read)) {
            let buffer = Array<Byte>(65536, repeat: 0)
            while (true) {
                let count = input.read(buffer)
                if (count == 0) { break }
                for (byte in buffer[..count]) { hasher.write(byte) }
            }
        }
        hasher.finish()
    } catch (_: Exception) {
        None
    }
}

private func getWasmSdkCacheOptions(target: String): Array<String> {
    let inputs = ArrayList<String>([state.cjcPath, state.cjcInfo.version])
    let compiler = FileInfo(canonicalize(Path(state.cjcPath)))
    inputs.add("${compiler.size}:${compiler.lastModificationTime.hashCode()}")
    let home = Path(resolveCangjieHome() ?? return inputs.toArray())
    let layout = wasmSdkLayout(target)
    for (base in ["modules", "lib", "runtime/lib"]) {
        let dir = home.join(base).join(layout)
        if (let Some(stamp) <- wasmSdkFileStamps(dir)) {
            inputs.add("${dir}:${stamp}")
        }
    }
    let templates = home.join("templates/wasm")
    if (isWasmJsTarget(target) && let Some(hash) <- hashWasmArtifactTree(templates, ignoreUnreadable: true)) {
        inputs.add("${templates}:${hash}")
    }
    return inputs.toArray()
}

private func wasmSdkFileStamps(dir: Path): ?Hash {
    try {
        let stamps = ArrayList<String>()
        for (item in Directory.readFrom(dir)) {
            let stamp = try {
                if (item.isDirectory() && !item.isSymbolicLink()) {
                    wasmSdkFileStamps(item.path)?.toString() ?? "unreadable"
                } else {
                    let entry = FileInfo(canonicalize(item.path))
                    "${entry.path}:${entry.size}:${entry.lastModificationTime.hashCode()}"
                }
            } catch (_: Exception) {
                "unreadable"
            }
            stamps.add("${item.name.size}:${item.name}:${stamp}")
        }
        Some(stamps |> unorderedHash)
    } catch (_: Exception) {
        None
    }
}

func hashWasmArtifactTree(path: Path, ignoreUnreadable!: Bool = false): ?Hash {
    try {
        let hashes = ArrayList<String>()
        for (item in Directory.readFrom(path)) {
            let hash = if (item.isDirectory() && !item.isSymbolicLink()) {
                hashWasmArtifactTree(item.path, ignoreUnreadable: ignoreUnreadable)
            } else {
                hashArtifactFile(item.path)
            }
            if (hash.isNone() && !ignoreUnreadable) {
                return None
            }
            hashes.add("${item.name.size}:${item.name}:${hash?.toString() ?? "unreadable"}")
        }
        Some(hashes |> unorderedHash)
    } catch (_: Exception) {
        None
    }
}

func hashWasmJsTestProduct(module: String): ?Hash {
    let wasm = hashArtifactFile(Path(module)) ?? return None
    let adapter = hashArtifactFile(Path(wasmJsAdapterPath(module))) ?? return None
    let providers = Artifact(module.removeSuffix(".wasm") + ".providers", CheckOptionalTree).incHash() ?? return None
    let exports = hashArtifactFile(Path(module + ".wasm-js-exports")) ?? return None
    let declarations = hashArtifactFile(Path(module.removeSuffix(".wasm") + ".d.mts")) ?? return None
    "${wasm}:${adapter}:${providers}:${exports}:${declarations}".hashCode()
}

@Derive[ToString]
private struct Artifact <: Serializable<Artifact> {
    private static let PATH_FIELD = "path"
    private static let CHECK_KIND_FIELD = "checkKind"
    Artifact(
        let path: String,
        let checkKind: ArtifactCheckKind
    ) { }

    func matchesSchema(expected: Artifact): Bool {
        path == expected.path && checkKind == expected.checkKind
    }

    public func serialize(): DataModel {
        DataModelStruct()
            .add(field(PATH_FIELD, path))
            .add(field(CHECK_KIND_FIELD, checkKind))
    }

    public static func deserialize(dm: DataModel): Artifact {
        var dms = match (dm) {
            case data: DataModelStruct => data
            case _ => throw DataModelException("this data is not DataModelStruct")
        }
        let path = String.deserialize(dms.get(PATH_FIELD))
        let checkKind = ArtifactCheckKind.deserialize(dms.get(CHECK_KIND_FIELD))
        Artifact(path, checkKind)
    }
}

extend Artifact <: SerializableIncData<Artifact> {
    public func incHash(): ?Hash {
        match (checkKind) {
            case CheckExists =>
                if (!exists(path)) { return None } else { return 0 }
            case CheckContents => hashArtifactFile(Path(path))
            case CheckOptionalTree =>
                try {
                    if (exists(path)) { hashWasmArtifactTree(Path(path)) } else { Some(0) }
                } catch (_: Exception) {
                    None
                }
        }
    }
}

@Derive[ToString]
private struct ArtifactGroup <: Serializable<ArtifactGroup> {
    ArtifactGroup(
        let primary: Artifact,
        let cjo: Artifact,
        let additional!: Array<Artifact> = []
    ) { }

    func matchesSchema(expected: ArtifactGroup): Bool {
        if (!primary.matchesSchema(expected.primary) || !cjo.matchesSchema(expected.cjo) ||
            additional.size != expected.additional.size) {
            return false
        }
        for (i in 0..additional.size) {
            if (!additional[i].matchesSchema(expected.additional[i])) { return false }
        }
        true
    }

    public func serialize(): DataModel {
        DataModelStruct().add(field("artifactsV2", [primary, cjo].concat(additional)))
    }

    public static func deserialize(dm: DataModel): ArtifactGroup {
        // Legacy arrays omit required companions. Reject only this cache entry.
        let group = dm as DataModelStruct ?? throw DataModelException("obsolete artifact group")
        let arr = Array<Artifact>.deserialize(group.get("artifactsV2"))
        if (arr.size < 2) { throw DataModelException("incomplete artifact group") }
        ArtifactGroup(arr[0], arr[1], additional: arr[2..])
    }
}

extend ArtifactGroup <: SerializableIncData<ArtifactGroup> {
    public func incHash(): ?Hash {
        let primaryHash = primary.incHash()
        let cjoHash = cjo.incHash()
        match ((primaryHash, cjoHash)) {
            case (Some(ph), Some(ch)) =>
                let hashes = ArrayList<Hash>([
                    "primary:${primary.path}:${ph}".hashCode(),
                    "cjo:${cjo.path}:${ch}".hashCode()
                ])
                for (artifact in additional) {
                    let hash = artifact.incHash() ?? return None
                    hashes.add("additional:${artifact.path}:${hash}".hashCode())
                }
                hashes |> unorderedHash
            case _ => None
        }
    }
}

@Derive[Hashable, Equatable]
public enum TaskId <: Serializable<TaskId> & ToString {
    // fullname, sourceSetDir
    | ReadPackageSource(String, String)
    // Serialized Compile/Link task ID: one option input per actual invocation.
    | ReadCompilerOptions(String)
    // fullName, target, debug, mock, outputType, sourceSetDir - Compile task (produces .cjo or .o depending on outputType)
    | Compile(String, String, Bool, Bool, OutputType, String)
    // fullName, target, debug, mock, outputType, sourceSetDir - Link task (links .o files into final binary)
    | Link(String, String, Bool, Bool, OutputType, String)
    // fullName, target, debug, mock, sourceSetDir - Monitor task that watches for .cjo file
    | Monitor(String, String, Bool, Bool, String)
    | Generated(UInt64)
    | BuildScriptCompile
    | Unknown(String)

    public func toString(): String {
        match (this) {
            case ReadPackageSource(fullName, sourceSetDir) => "read~${fullName}|${sourceSetDir}"
            case ReadCompilerOptions(invocation) => "options~${invocation}"
            case Compile(fullName, target, debug, mock, outputType, sourceSetDir) => "compile~${fullName}|${target}|${debug}|${mock}|${outputType}|${sourceSetDir}"
            case Link(fullName, target, debug, mock, outputType, sourceSetDir) => "link~${fullName}|${target}|${debug}|${mock}|${outputType}|${sourceSetDir}"
            case Monitor(fullName, target, debug, mock, sourceSetDir) => "monitor~${fullName}|${target}|${debug}|${mock}|${sourceSetDir}"
            case Generated(i) => "${i}~"
            case BuildScriptCompile => "build-script~"
            case Unknown(s) => s
        }
    }

    public prop isMonitor: Bool {
        get() {
            match (this) {
                case Monitor(_, _, _, _, _) => true
                case _ => false
            }
        }
    }

    public prop isGenerated: Bool {
        get() {
            match (this) {
                case Generated(_) => true
                case _ => false
            }
        }
    }

    public prop isDerived: Bool {
        get() {
            isMonitor || isGenerated
        }
    }

    public prop hasTypeInfo: Bool {
        get() {
            match (this) {
                case Compile(_, _, _, _, _, _) => true
                case Monitor(_, _, _, _, _) => true
                 // Although returns `cjo`, 
                 // link command is always made together with `Compile`
                 // for the purposes of this `prop` to be used
                 // we can consider `Link` to not return any cjo
                case Link(_, _, _, _, _, _) => false
                case _ => false
            }
        }
    }

    public func serialize(): DataModel {
        match (this) {
            case Generated(_) => throw Exception("Generated task IDs should not be serialized")
            case _ => DataModelString(this.toString())
        }
    }

    static func fromString(value: String): TaskId {
        let parts = value.split("~", 2, removeEmpty: false)
        if (parts.size != 2 || parts[0].isEmpty()) { throw DataModelException("Missing task ID tag or separator") }

        // Legacy entries omit the directory. When present it owns the
        // entire remainder, including any further '|' or '~' characters.
        func fields(required: Int64): Array<String> {
            let values = parts[1].split("|", required + 1, removeEmpty: false)
            // An unset native target is encoded as an empty field.
            if (values.size < required || values[0].isEmpty()) {
                throw DataModelException("Missing field in ${parts[0]} task ID")
            }
            values
        }
        func flag(text: String): Bool {
            Bool.tryParse(text) ?? throw DataModelException("Invalid flag in ${parts[0]} task ID")
        }

        match (parts[0]) {
            case "read" =>
                let values = fields(1)
                TaskId.ReadPackageSource(values[0], values.get(1) ?? "")
            // Older package-wide option IDs remain readable but do not match
            // the new invocation-specific IDs, so their dependents rebuild.
            case "options" =>
                if (parts[1].isEmpty()) { throw DataModelException("Missing compiler options task ID") }
                TaskId.ReadCompilerOptions(parts[1])
            case "compile" | "link" =>
                let values = fields(5)
                let debug = flag(values[2])
                let mock = flag(values[3])
                let output = OutputType.fromString(values[4])
                let dir = values.get(5) ?? ""
                if (parts[0] == "compile") {
                    TaskId.Compile(values[0], values[1], debug, mock, output, dir)
                } else {
                    TaskId.Link(values[0], values[1], debug, mock, output, dir)
                }
            case "build-script" => TaskId.BuildScriptCompile
            case "monitor" =>
                let values = fields(4)
                TaskId.Monitor(values[0], values[1], flag(values[2]), flag(values[3]), values.get(4) ?? "")
            case _ => Unknown(value)
        }
    }

    public static func deserialize(dm: DataModel): TaskId {
        let dmstr = match (dm) {
            case dmstr: DataModelString => dmstr
            case _ => throw DataModelException("this data is not DataModelString")
        }
        fromString(dmstr.getValue())
    }
}

// TASKS
private class TaskContext {
    private var finalizedChecker: () -> Unit = { => }
    private var idCounter: UInt64 = 0

    public TaskContext(
        let taskGraphBuilder!: DAGBuilder<TaskId, Unit>,
        let taskStorage!: HashMap<TaskId, ErasedTask>,
        private let cache!: IncrementalCache
    ) { }

    public func setFinalizedChecker(checkFn: () -> Unit): Unit {
        this.finalizedChecker = checkFn
    }

    public func freshId(): TaskId {
        let result = idCounter
        idCounter += 1
        return TaskId.Generated(result)
    }

    public func checkFinalized(): Unit {
        finalizedChecker()
    }

    func createTask<R>(id!: TaskId, dependencies!: Array<TaskId>, comp!: () -> R, cache!: ?IncrementalCache = None,
        validateCached!: (R) -> Bool = { _ => true }): Task<R>
        where R <: SerializableIncData<R>
    {
        checkFinalized()
        taskGraphBuilder.add(id, incoming: dependencies, data: ())
        let out = Task(id, cache, this, comp, validateCached)
        taskStorage.add(id, out)
        out
    }
}

private abstract class ErasedTask {
    var _value: Option<IncData> = None
    var logFiles: ?(String, String) = None

    ErasedTask(
        let id: TaskId,
        let cache: ?IncrementalCache
    ) { }

    public prop isPersistent: Bool {
        get() {
            cache.isSome()
        }
    }

    protected func compute(): Unit
    protected func cleanCompute(): Unit
    protected func asDataModel(): DataModel
    protected func tryComputedHash(): ?Hash
    protected func computedHash(): Hash
    protected func readValidCachedValue(): Bool
}

private class Task<T> <: ErasedTask where T <: SerializableIncData<T> {
    private let computation: Option<() -> T>
    private let context: TaskContext
    private let validateCached: (T) -> Bool

    init(id: TaskId, cache: ?IncrementalCache, context: TaskContext, comp: () -> T, validateCached: (T) -> Bool) {
        super(id, cache)
        this.computation = comp
        this.context = context
        this.validateCached = validateCached
    }

    mut prop value: Option<T> {
        get() {
            if (let Some(incData) <- _value) {
                match (incData) {
                    case v: T => v
                    case _ => throw DataMistypeException(id)
                }
            } else {
                Option<T>.None
            }
        }
        set(newval) {
            if (let Some(v) <- newval) {
                this._value = v
            } else { this._value = None }
        }
    }

    protected func tryComputedHash(): ?Hash {
        if (let Some(res) <- value) {
            let hash = try { res.incHash() } catch (_: Exception) { throw NotComputedInputException(id) }
            return hash
        } else { throw NotComputedInputException(id) }
    }

    protected func computedHash(): Hash {
        tryComputedHash() ?? throw MissingArtifactException(id)
    }

    protected func asDataModel(): DataModel {
        if (let Some(res) <- value) {
            let dm = try { res.serialize() } catch (_: Exception) { throw NotComputedInputException(id) }
            return dm
        } else { throw NotComputedInputException(id) }
    }

    protected func compute(): Unit {
        if (this.value.isNone()) {
            cleanCompute()
        }
    }

    protected func cleanCompute(): Unit {
        if (let Some(comp) <- computation) {
            this.value = try {
                comp()
            } catch (e: Exception) {
                throw TaskComputeException(id, e)
            }
        }
    }

    protected func readValidCachedValue(): Bool {
        if (let Some(cache) <- cache) {
            if (let Some(dm) <- cache.readValue(id)) {
                try {
                    let result = T.deserialize(dm)
                    if (validateCached(result) && let Some(storedHash) <- cache.readOutputHash(id) && result.incHash() == storedHash) {
                        this.value = result
                        return true
                    }
                } catch(e: Exception) { }
            }
        }
        return false
    }

    public func map<U>(transform: (T) -> U): Task<U> where U <: SerializableIncData<U> {
        context.createTask(
            id: context.freshId(),
            dependencies: [id],
            comp: { => transform(value ?? throw NotComputedInputException(id)) },
            cache: None
        )
    }
}

private func linkConsumesTransitiveArchives(id: TaskId, taskStorage: ReadOnlyMap<TaskId, ErasedTask>): Bool {
    match (id) {
        case Link(_, _, _, _, _, _) => true
        // Split compilation keeps the final output type in its ID, but only Link needs archives.
        case Compile(name, target, debug, mock, outputType, suffix) =>
            (outputType == Exe || outputType == Dynamic) &&
                !taskStorage.contains(TaskId.Link(name, target, debug, mock, outputType, suffix))
        case _ => false
    }
}

private func isTransitiveArchiveProducer(id: TaskId): Bool {
    match (id) {
        case Compile(_, _, _, _, _, _) | Link(_, _, _, _, _, _) => true
        case _ => false
    }
}

private func persistentDependencies(id: TaskId, graph: DAG<TaskId, Unit>,
    taskStorage: ReadOnlyMap<TaskId, ErasedTask>): Array<TaskId> {
    let direct = graph.incoming(id)
    if (!linkConsumesTransitiveArchives(id, taskStorage)) {
        return direct
    }
    let deps = ArrayList<TaskId>(direct)
    for (dependency in graph.incomingClosure([id]).toposort
        where dependency != id && isTransitiveArchiveProducer(dependency) && !direct.contains(dependency)) {
        deps.add(dependency)
    }
    deps.toArray()
}

// INCREMENTAL ENGINE
class EngineConfig {
    public EngineConfig(
        public let incremental!: Bool = true,
        public let cutoff!: Bool = true,
        public let jobs!: ?Int64 = None,
        public let verbose!: Bool = false
    ) { }
}

private class IncrementalEngine {
    // Both indexes belong to this build and are complete before any workers start.
    let monitorChannels = HashMap<TaskId, MonitorChannel>()
    let monitorTasks = HashMap<TaskId, TaskId>()
    let publicationChannels = HashMap<String, MonitorChannel>()
    let dirtyTasks = HashSet<TaskId>()
    let rebuiltTasks = HashSet<TaskId>()
    let cache: IncrementalCache
    let taskContext: TaskContext
    let config: EngineConfig

    private var finalized = false
    private var askAllFlag = false

    init(
        cacheLocation!: Path,
        config!: EngineConfig = EngineConfig()
    ) {
        let storage = HashMap<TaskId, ErasedTask>()
        this.config = config
        this.cache = IncrementalCache(
            cacheLocation: cacheLocation,
            isPersistent: { id => storage.get(id)?.isPersistent ?? false }
        )
        this.taskContext = TaskContext(
            taskGraphBuilder: DAG<TaskId, Unit>.builder(),
            taskStorage: storage,
            cache: cache
        )
        this.taskContext.setFinalizedChecker { 
            if (this.finalized) {
                throw FinalizedBuildException()
            }
        }
    }

    func askAll(): Unit {
        taskContext.checkFinalized()
        askAllFlag = true
    }

    private func processAskedTasks() {
        let graph = taskContext.taskGraphBuilder.finish()

        for (id in graph.roots where !dirtyTasks.contains(id)) {
            assertion { !id.isMonitor && !id.isGenerated }
            let input = taskContext.taskStorage.get(id) ?? throw TaskNotFoundException(id)
            input.compute()
            if (let newHash <- input.computedHash() && cache.readOutputHash(id) != newHash) {
                cache.update(id, 0, newHash, input.asDataModel())
            }
        }

        for (id in graph.toposort where !dirtyTasks.contains(id)) {
            var isClean = config.incremental
            let dependencies = graph.incoming(id)
            let areDepsClean = dependencies |> all { it => !dirtyTasks.contains(it) }
            if (areDepsClean && id.isDerived) {
                let derived = taskContext.taskStorage[id]
                derived.compute()
                let newInputCache = if (id.isMonitor) {
                    cache.forceComputeDepHash([])
                } else { cache.forceComputeDepHash(dependencies) }
                cache.update(id, newInputCache, derived.computedHash(), derived.asDataModel())
                continue
            }
            isClean &&= areDepsClean
            let hashDeps = persistentDependencies(id, graph, taskContext.taskStorage)
            isClean &&= cache.computeDependenciesHash(hashDeps) == cache.readInputHash(id)
            isClean &&= taskContext.taskStorage[id].readValidCachedValue()

            if (!isClean) {
                dirtyTasks.add(id)
            }
        }

    }

    // `dirtyGraph` - a subgraph of `graph` of tasks to be executed
    // `graph` - a whole graph of tasks. Provided for proper incrementality and cache updates
    private func executeSubgraph(dirtyGraph: DAG<TaskId, Unit>, graph: DAG<TaskId, Unit>): TaskResult {
        taskContext.checkFinalized()

        let rebuilder = Rebuilder(
            jobs: config.jobs,
            verbose: config.verbose,
            monitorChannels: monitorChannels,
            monitorTasks: monitorTasks,
            taskStorage: taskContext.taskStorage,
            dirtyGraph: dirtyGraph,
            taskGraph: graph,
            cache: cache,
            cutoff: config.cutoff,
            incremental: config.incremental
        )

        let result = rebuilder.rebuild()
        rebuiltTasks.add(all: rebuilder.getRebuiltTasks())

        // Invalidate failed or cancelled consumers before persisting the cache so
        // stale outputs on disk cannot pass the next incremental build.
        for (id in dirtyGraph.toposort where rebuilder.isFailedOrIncomplete(id)) {
            cache.remove(id)
        }

        cache.storeCache()

        finalized = true
        return result
    }

    func execute(): TaskResult {
        if (askAllFlag && !config.incremental) {
            let graph = taskContext.taskGraphBuilder.finish()
            dirtyTasks.add(all: graph.toposort)
            executeSubgraph(graph, graph)
        } else {
            processAskedTasks()
            let graph = taskContext.taskGraphBuilder.finish()
            let dirtyGraph = graph.filterGraph { it: TaskId, _ => dirtyTasks.contains(it) }
            executeSubgraph(dirtyGraph, graph)
        }
    }
}

// Returns an array of compiler calls, which are required to compile a package
func createPackageCompileTasks(r: ResolveItem, buildConfig: BuildConfig,
    productTasks: HashMap<String, HashMap<String, TaskId>>,
    guestTargets!: HashSet<String> = HashSet(),
    needsHost!: Bool = false,
    selectedProducers!: HashSet<String> = HashSet()): ArrayList<CompileTask> {
    // Common to all tasks, but needs to be embedded in CompileTask struct
    let isDebug = buildConfig.isDebug
    let isCov = buildConfig.isCov
    let requiredForTests = buildConfig.requiredForTests
    let mockSupported = buildConfig.mockSupported

    // Common to all tasks, needed to compile the package
    let fullName = r.fullName
    let rootPkgName = r.rootPkgName
    let isMultiplatform = r.packagePath.isMultiplatform
    let customizedOption = constructCustomizedOption(r, buildConfig)
    let hasSubPkgs = buildConfig.hasSubPkgs.contains(fullName)
    let exportForTests = requiredForTests && r.hasTestFiles
    let isMacro = buildConfig.packageList.isMacro(fullName)
    let isAnalysisCompilePerformance = buildConfig.globalConfig.isAnalysisCompilePerformance

    let allEnabledFeatures = r.featureDeducer
        .addFeature(r.features)
        .collect()
    let featureMapping = r.featureDeducer.cleanFeatures() // leaving only mapping to apply them to source set features

    let productSuffixes = buildConfig.packageList.productSuffixes
    let buildLtoCombineMode = resolveLtoCombineBuildMode(buildConfig)

    // Specific to the `--target` platform
    // `isNativeForCross == true` - package needs to be compiled with `host` target to be used by or is a `macro package` 
    func createForTarget(isNativeForCross!: Bool = false, guestTarget!: ?String = None): ArrayList<CompileTask> {
        let host = guestTarget.isNone() && (isNativeForCross || r.pluginTarget == Some("native"))
        let isCrossCompile = !host && (buildConfig.isCrossCompile || guestTarget.isSome())
        let target = if (isCrossCompile) { guestTarget ?? crossCompileTarget } else { targetConfigName }
        let targetDir = if (host) {
            buildConfig.globalConfig.nativeDir
        } else if (guestTarget.isSome() && (!buildConfig.isCrossCompile || target != crossCompileTarget)) {
            profileDirectory(Path(buildConfig.globalConfig.originDir).join(target), isDebug, mockSupported)
        } else { buildConfig.globalConfig.targetDir }
        let isWasm = isWasmTarget(target)
        let targetProducts = productTasks.get(target) ?? HashMap<String, TaskId>()
        productTasks.add(target, targetProducts)
        let hostProducts = productTasks.get(targetConfigName) ?? HashMap<String, TaskId>()

        let useNativeConfig = isNativeForCross || (host && buildConfig.isCrossCompile)
        let compileOption = if (useNativeConfig) {
            r.nativeCompileOption
        } else if (let Some(gt) <- guestTarget) {
            if (r.hasTargetOptions) {
                r.targetCompileOptions.get(gt) ?? r.baseCompileOption
            } else { r.compileOption }
        } else { r.compileOption }

        let overrideOption = if (useNativeConfig) {
            buildConfig.globalConfig.nativeOverrideOption
        } else { buildConfig.globalConfig.overrideCompileOption }

        // Wasm static libraries publish CJOs, but this switch also splits products
        // into object + link jobs. The JS link then loses @JSExport metadata.
        // Check per task as a native build can include a Wasm plugin guest.
        let pipelineParallel = buildConfig.isCompilePipelineParallel && !isWasm &&
            !hasLtoCompileOption(compileOption) && !hasLtoCompileOption(overrideOption) &&
            !customizedOption.iterator().any { option => hasLtoCompileOption(option) }

        let linkOption = if (useNativeConfig) {
            r.nativeLinkOption
        } else if (let Some(gt) <- guestTarget) {
            let guestBaseLink = if (r.hasTargetOptions) {
                r.targetLinkOptions.get(gt) ?? r.baseLinkOption
            } else { r.linkOption }
            let baseLinkOption = buildConfig.cliOverrideLinkOption ?? guestBaseLink
            combineOptionString(baseLinkOption, buildConfig.cliLinkOption)
        } else if (isMacro) {
            r.linkOption
        } else {
            let baseLinkOption = buildConfig.cliOverrideLinkOption ?? r.linkOption
            combineOptionString(baseLinkOption, buildConfig.cliLinkOption)
        }

        let sourceSetDAG = r.packagePath.sourceSets
        let srcDirToTaskId = HashMap<String, TaskId>()
        let srcDirToTargetPath = HashMap<String, String>()

        // Multiplatform packages need an arbitrary number of `cjc` calls
        // Non-multiplatform packages consist of single `sourceSetEntry`
        func createForSingleSourceSet(sourceSetEntry: CJMPPackageInfo): ArrayList<CompileTask> {
            let packagePath = sourceSetEntry.srcDir.toString()
            let product = sourceSetEntry.product
            let sourceSetDir = sourceSetEntry.outputSuffix.toString()
            let sourceSetFeatures = sourceSetEntry.features

            let subPkgSet = r.superPkgCfg?.subPkgSet ?? HashSet<String>()
            // Centralized LTO/combine flag derivation (see lto_combine_mode.cj).
            let combineFlags = resolveCompileTaskCombineFlags(
                buildConfig, fullName, product, r.superPkgCfg.isSome(), target, isNativeForCross)

            let supressed = ArrayList<String>()

            let outputType = if (!product) {
                OutputType.Chir
            } else if (r.outputType == Exe && requiredForTests) {
                // to be included in tests as a dependency, the package should be compiled as a library anyway
                // unused main function related warnings should also be suppressed in this scenario
                supressed.add("-Woff=unused-main")
                OutputType.Static
            } else if (isWasm) {
                wasmOutputType(r, buildConfig)
            } else { r.outputType }

            let isSplittable = compileTaskIsSplittable(
                combineFlags, product, isMultiplatform, pipelineParallel, isMacro, outputType)

            let requiresOnlyTypeInfo = compileTaskRequiresOnlyTypeInfo(combineFlags, outputType, isSplittable)

            let taskId = TaskId.Compile(fullName, target, isDebug, mockSupported, outputType, sourceSetDir)

            let matchesPluginAbi = (r.pluginTarget == Some("wasm") && isWasm) ||
                (r.pluginTarget == Some("native") && host)
            let pluginOutput = r.isPluginRoot() && product && !requiredForTests && matchesPluginAbi
            let filename = if (pluginOutput) {
                fullName
            } else if (outputType == Exe && buildConfig.packageList.exe.size <= 1 && !COMMON_INFO.inWorkspace) {
                buildConfig.exeName
            } else { fullName }

            let targetPath = if (pluginOutput) {
                buildConfig.globalConfig.originDir
            } else if (outputType == Exe) {
                Path(targetDir).join(BIN).join(sourceSetDir).toString()
            } else {
                Path(targetDir).join(swapOrgName(rootPkgName)).join(sourceSetDir).toString()
            }
            let logPath = Path(targetDir).join(".build-logs").join(swapOrgName(rootPkgName)).join(sourceSetDir).toString()

            let requireTasksIterable = 
                if (buildLtoCombineMode.usesProjectCombine && fullName == buildConfig.globalConfig.rootName) {
                    targetProducts.keys().iterator()
                } else {
                    var result = r.requires.iterator()
                    result = result |> concat(subPkgSet)
                    result
                } |> collectArray

            // Use the producer registered for this target after output coercion and splitting.
            let requireTasks = HashSet<TaskId>()
            let linkRequireTasks = HashSet<TaskId>()
            for (name in requireTasksIterable) {
                let isMacroName = buildConfig.packageList.isMacro(name)
                let depProducts = if (isMacroName) { hostProducts } else { targetProducts }
                let producer = match (depProducts.get(name)) {
                    case Some(p) => p
                    case None =>
                        if (selectedProducers.contains(name) && name != fullName) {
                            throw Exception("Missing ${if (isMacroName) { "host macro" } else { target }} producer for dependency '${name}' required by '${fullName}'")
                        }
                        continue
                }
                if (requiresOnlyTypeInfo && pipelineParallel && !isMacroName) {
                    let suffix = productSuffixes.get(name) ?? ""
                    requireTasks.add(TaskId.Monitor(name, target, isDebug, mockSupported, suffix))
                } else {
                    requireTasks.add(producer)
                }
                if (isSplittable && !isMacroName && !buildConfig.packageList.isTest(name)) {
                    linkRequireTasks.add(producer)
                }
            }
            requireTasks.add(TaskId.ReadPackageSource(fullName, sourceSetDir))

            let (outLogFile, errLogFile) = getLogFile(logPath, taskId)

            srcDirToTaskId.add(sourceSetEntry.sourceSetDir.toString(), taskId)
            srcDirToTargetPath.add(sourceSetEntry.sourceSetDir.toString(), targetPath)

            let previousSourceSets = sourceSetDAG.incoming(sourceSetEntry.sourceSetDir.toString())
                .map { it => srcDirToTaskId[it] }
            requireTasks.add(all: previousSourceSets)
            let prevStageArtifacts: Array<(String, String)> = sourceSetDAG.incoming(sourceSetEntry.sourceSetDir.toString())
                .map { it => srcDirToTargetPath[it] }
                .map { it => (Path(it).join("${fullName}.chir").toString(), Path(it).join("${fullName}.cjo").toString()) }

            let task = CompileTask(
                id: taskId,
                targetDir: targetDir,
                targetPath: targetPath,
                packagePath: packagePath,
                product: product,
                sourceSetDir: sourceSetDir,
                sourceSetFeatures: sourceSetFeatures,
                rootPkgName: rootPkgName,
                fullName: fullName,
                filename: filename,
                outputType: if (isSplittable) { Obj } else { outputType },
                target: target,
                isCrossCompile: isCrossCompile,
                compileOption: compileOption,
                overrideOption: overrideOption,
                optLevel: buildConfig.cliOptLevel,
                linkOption: linkOption,
                customizedOption: customizedOption,
                subPkgSet: subPkgSet,
                combineFlags: combineFlags,
                requiredForTests: requiredForTests,
                exportForTests: exportForTests,
                requireTasks: requireTasks,
                allEnabledFeatures: allEnabledFeatures,
                featureMapping: featureMapping,
                isAnalysisCompilePerformance: isAnalysisCompilePerformance,
                hasSubPkgs: hasSubPkgs,
                isDebug: isDebug,
                isCov: isCov,
                mockSupported: mockSupported,
                isMacro: isMacro,
                prevStageArtifacts: prevStageArtifacts,
                isMultiplatform: isMultiplatform,
                supressed: supressed,
                logPath: logPath,
                outLogFile: outLogFile,
                errLogFile: errLogFile,
                compileTargetOutput: if (isSplittable) { outputType } else { None },
                requiresOnlyTypeInfo: requiresOnlyTypeInfo,
                wasmJsAssets: if (isWasmJsTarget(target) && product) { r.wasmJsAssets } else { ArrayList<String>() },
                wasmThreads: buildConfig.wasmThreads,
                compilerFlags: if (isNativeForCross || isMacro || (host && buildConfig.isCrossCompile)) {
                    ArrayList<String>()
                } else {
                    let isSecondaryGuest = guestTarget.isSome() && (!buildConfig.isCrossCompile || target != crossCompileTarget)
                    compilerFlagsForTarget(buildConfig.compilerFlags, target, secondaryGuest: isSecondaryGuest)
                },
                isPluginOutput: pluginOutput,
                modulePath: r.modulePath,
                packageVersion: r.version
            )

            let compileTasks = ArrayList<CompileTask>([task])
 	 
            if (isSplittable) {
                let taskId = TaskId.Link(fullName, target, isDebug, mockSupported, outputType, sourceSetDir)
                let prevStageObj = Path(task.targetPath).join(getOutput(task).getOrThrow()).toString()
                linkRequireTasks.add(task.id)
                let (outLogFile, errLogFile) = getLogFile(logPath, taskId)
                let linkTask = task.copy(
                    id: taskId,
                    outputType: outputType,
                    requireTasks: linkRequireTasks,
                    requiresOnlyTypeInfo: false,
                    outLogFile: outLogFile,
                    errLogFile: errLogFile,
                    prevStageObj: prevStageObj,
                    compileTargetOutput: None<OutputType>
                )
                compileTasks.add(linkTask)
            }

            if (product) {
                targetProducts.add(fullName, compileTasks[compileTasks.size - 1].id)
            }

            compileTasks
        }

        let sourceSetUnwrap = ArrayList<CompileTask>()
        for (sourceSetEntry in r.packagePath._sources) {
            let tasks = createForSingleSourceSet(sourceSetEntry)
            sourceSetUnwrap.add(all: tasks)
        }
        sourceSetUnwrap
    }

    let result = ArrayList<CompileTask>()

    let hostRequired = r.nativePlatform || needsHost
    assertion { r.targetPlatform || hostRequired }
    if (hostRequired) {
        result.add(all: createForTarget(isNativeForCross: true))
    }
    if (r.targetPlatform) {
        if (!isMacro && r.pluginTarget == Some("wasm")) {
            result.add(all: createForTarget(guestTarget: pluginGuestTarget(r)))
        } else if (!(hostRequired && r.pluginTarget == Some("native"))) {
            result.add(all: createForTarget())
        }
    }
    for (target in guestTargets where !(productTasks.get(target)?.contains(fullName) ?? false)) {
        result.add(all: createForTarget(guestTarget: target))
    }
    return result
}

private func constructCustomizedOption(r: ResolveItem, buildConfig: BuildConfig): ArrayList<String> {
    let customizedOption = ArrayList<String>()
    for (k in buildConfig.customizedOption) {
        if (let Some(option) <- r.customizedOption.get(k)) {
            customizedOption.add(option)
        }
    }
    return customizedOption
}

// REBUILDER
@Derive[Equatable, ToString]
enum TaskResult {
    | Cached
    | Rebuild
    | Fatal

    operator func +(b: TaskResult): TaskResult {
        match((this, b)) {
            case (Fatal, _) => Fatal
            case (_, Fatal) => Fatal
            case (Rebuild, _) => Rebuild
            case (_, Rebuild) => Rebuild
            case (Cached, Cached) => Cached
        }
    }
}

extend Array<TaskResult> {
    prop cached: Bool {
        get() {
            this.iterator().all { it => it == Cached }
        }
    }

    prop fatal: Bool {
        get() {
            this.iterator().any { it => it == Fatal }
        }
    }
}

private class Rebuilder {
    private let logger: BoundedFileLogger
    private let verbose: Bool
    private let semaphore: ?Semaphore
    private let jobserver: ?Jobserver
    private let jobs: ?Int64
    private let rebuiltTasks: HashSet<TaskId> = HashSet<TaskId>()
    private let stateMutex = Mutex()
    private let readyQueue = LinkedBlockingQueue<?TaskId>()
    private let results = HashMap<TaskId, TaskResult>()
    private let depsByTask = HashMap<TaskId, Array<TaskId>>()
    private let dependents = HashMap<TaskId, ArrayList<TaskId>>()
    private let inDegree = HashMap<TaskId, Int64>()
    private let deferredMonitors = HashSet<TaskId>()
    private let monitorFutures = ArrayList<Future<Unit>>()
    private var cancelled = false
    private var remainingTasks: Int64 = 0
    private var workerCount: Int64 = 0

    Rebuilder(
        jobs!: ?Int64,
        verbose!: Bool,
        private let monitorChannels!: ReadOnlyMap<TaskId, MonitorChannel>,
        private let monitorTasks!: ReadOnlyMap<TaskId, TaskId>,
        private let taskStorage!: ReadOnlyMap<TaskId, ErasedTask>,
        private let dirtyGraph!: DAG<TaskId, Unit>,
        private let taskGraph!: DAG<TaskId, Unit>,
        private let cache!: IncrementalCache,
        private let cutoff!: Bool,
        private let incremental!: Bool,
        private let spawnMonitor!: (() -> Unit) -> Future<Unit> = { body => spawn { => body() } }
    ) {
        this.jobs = jobs
        this.verbose = verbose
        let tasksCount = dirtyGraph.toposort.size
        this.logger = BoundedFileLogger(tasksCount)
        this.semaphore = match (jobs) {
            case None => None
            case Some(maxJobs) => Some(Semaphore(maxJobs))
        }
        this.jobserver = match (jobs) {
            case None => None
            case Some(maxJobs) => createJobserver(maxJobs)
        }
    }

    func rebuild(): TaskResult {
        let tasks = dirtyGraph.toposort
        if (tasks.isEmpty()) {
            if (let Some(server) <- jobserver) {
                finishJobserver(server)
            }
            return Cached
        }

        let dirtySet = HashSet<TaskId>(tasks)
        for (id in tasks) {
            if (let Some(monitorId) <- monitorTasks.get(id)) {
                if (dirtySet.contains(monitorId)) {
                    deferredMonitors.add(monitorId)
                }
            }
        }

        var nonDeferredCount: Int64 = 0
        for (id in tasks) {
            dependents.add(id, ArrayList<TaskId>())
            if (!deferredMonitors.contains(id)) {
                nonDeferredCount += 1
            }
        }

        for (id in tasks) {
            let deps = depsToWaitFor(id)
            depsByTask.add(id, deps)
            inDegree.add(id, deps.size)
            for (dep in deps) {
                dependents[dep].add(id)
            }
        }

        remainingTasks = tasks.size
        let maxWorkers = match (jobs) {
            case Some(maxJobs) where maxJobs > 0 => maxJobs
            case _ => 8
        }
        workerCount = if (nonDeferredCount <= 0) {
            1
        } else if (nonDeferredCount < maxWorkers) {
            nonDeferredCount
        } else {
            maxWorkers
        }

        for (id in tasks) {
            if (inDegree[id] == 0 && !deferredMonitors.contains(id)) {
                readyQueue.add(Some(id))
            }
        }

        let workers = ArrayList<Future<Unit>>(workerCount)
        return try {
            try {
                logger.start()
                for (_ in 0..workerCount) {
                    workers.add(spawn { => workerLoop() })
                }
            } catch (e: Exception) {
                cancelBuild(e.message)
            } catch (e: Error) {
                cancelBuild(e.message)
            }
            for (worker in workers) { worker.get() }
            // Only producers add monitors. Once joined, the list is final.
            for (monitor in monitorFutures) { monitor.get() }
            if (cancelled) {
                // No task can log after the joins. Account for every task that
                // never reached completeTask, including unstarted monitors.
                for (_ in 0..remainingTasks) { logger.release() }
                remainingTasks = 0
                let _ = logger.unsafeWait()
                Fatal
            } else {
                collectResults(tasks)
            }
        } finally {
            if (let Some(server) <- jobserver) {
                finishJobserver(server)
            }
        }
    }

    private func stopWorkers(): Unit {
        for (_ in 0..workerCount) { readyQueue.add(None) }
    }

    private func cancelBuild(message: String): Unit {
        synchronized(stateMutex) {
            if (cancelled) { return }
            cancelled = true
            stopWorkers()
            for (channel in monitorChannels.values()) {
                channel.add((MonitorNotification.Failed, "cancellation"))
            }
        }
        eprintln(tr("Error: build scheduler failed: ${message}", "错误：构建调度失败：${message}"))
    }

    private func workerLoop(): Unit {
        while (let Some(id) <- readyQueue.remove()) {
            runScheduledTask(id)
        }
    }

    private func runScheduledTask(id: TaskId): Unit {
        try {
            if (synchronized(stateMutex) { cancelled }) { return }
            startTask(id)
        } catch (e: Exception) {
            // A spawn failure has no monitor future to join. Wake the pool
            // here, before the main thread waits on any particular worker.
            cancelBuild(e.message)
        } catch (e: Error) {
            cancelBuild(e.message)
        }
    }

    private func startTask(id: TaskId): Unit {
        let task = taskStorage[id]
        let deps = depsByTask[id]
        if (let Some(_) <- getVariable("CJPM_WAIT_DEPS_DIAG")) {
            let parts = ArrayList<String>(deps.size)
            for (dep in deps) {
                parts.add("${dep}:HIT")
            }
            eprintln("[CJPM_WAIT_DEPS] id=${id} n=${deps.size} deps=[${String.join(parts.toArray(), delimiter: ",")}]")
        }
        let depsResult = synchronized(stateMutex) {
            Array<TaskResult>(deps.size) { i => results[deps[i]] }
        }
        if (let Some(monitorId) <- monitorTasks.get(id)) {
            if (deferredMonitors.contains(monitorId)) {
                let mf = spawnMonitor { => runScheduledTask(monitorId) }
                synchronized(stateMutex) {
                    monitorFutures.add(mf)
                }
            }
        }
        let result = runTask(task, id, depsResult)
        completeTask(id, result)
    }

    private func completeTask(id: TaskId, result: TaskResult): Unit {
        synchronized(stateMutex) {
            if (cancelled) { return }
            results.add(id, result)
            for (child in dependents[id]) {
                let next = inDegree[child] - 1
                inDegree[child] = next
                if (next == 0 && !deferredMonitors.contains(child)) {
                    readyQueue.add(Some(child))
                }
            }
            logger.release()
            remainingTasks -= 1
            if (remainingTasks == 0) { stopWorkers() }
        }
    }

    func getRebuiltTasks(): HashSet<TaskId> {
        rebuiltTasks
    }

    func isFailedOrIncomplete(id: TaskId): Bool {
        if (cancelled) { return true }
        match (results.get(id)) {
            case Some(Rebuild) | Some(Cached) => false
            case _ => true
        }
    }

    private func withSemaphore<T>(canAcquire: Bool, body: () -> T): T {
        match ((semaphore, canAcquire)) {
            case (Some(s), true) =>
                s.acquire()
                try {
                    if (let Some(server) <- jobserver) {
                        let permit = server.acquire()
                        try {
                            body()
                        } finally {
                            permit.release()
                        }
                    } else {
                        body()
                    }
                } finally {
                    s.release()
                }
            case _ => body()
        }
    }

    private func runTask(task: ErasedTask, id: TaskId, depsResult: Array<TaskResult>): TaskResult {
        var notified = false
        try {
            deleteLog(task.logFiles)

            let result = withSemaphore(!id.isMonitor) { =>
                logTaskStart(id)
                executeTask(task, depsResult)
            }

            if (let Some(channel) <- monitorChannels.get(id)) {
                let notification = match (result) {
                    case Fatal => MonitorNotification.Failed
                    case Rebuild | Cached => MonitorNotification.FoundCjoFile
                }
                channel.add((notification, "completion"))
                notified = true
            }

            logger.log(task.logFiles)
            logTaskEnd(id, result)

            result
        } finally {
            if (!notified && let Some(channel) <- monitorChannels.get(id)) {
                channel.add((MonitorNotification.Failed, "completion"))
            }
        }
    }

    private func logTaskStart(id: TaskId): Unit {
        if (verbose) {
            logger.console("[Task] `${id}` started")
        }
    }

    private func logTaskEnd(id: TaskId, result: TaskResult): Unit {
        if (verbose) {
            let status = match (result) {
                case Cached => "cached"
                case Rebuild => "rebuilt"
                case Fatal => "failed"
            }
            logger.console("[Task] `${id}` ${status}")
        }
    }

    private func depsToWaitFor(id: TaskId): Array<TaskId> {
        if (linkConsumesTransitiveArchives(id, taskStorage)) {
            let directDeps = dirtyGraph.incoming(id)
            let depsToWait = ArrayList<TaskId>(directDeps)
            for (dependency in dirtyGraph.incomingClosure([id]).toposort
                where dependency != id && !directDeps.contains(dependency)) {
                depsToWait.add(dependency)
            }
            return depsToWait.toArray()
        }
        match (id) {
            case Monitor(_, _, _, _, _) => Array<TaskId>()
            case _ => dirtyGraph.incoming(id)
        }
    }

    private func collectResults(tasks: Array<TaskId>): TaskResult {
        var result = Cached
        for (id in tasks) {
            let taskResult = results[id]
            match (taskResult) {
                case Rebuild => rebuiltTasks.add(id)
                case _ => ()
            }
            result += taskResult
        }

        if (!logger.unsafeWait()) {
            result = Fatal
        }

        return result
    }

    private func executeTask(task: ErasedTask, dependenciesResult: Array<TaskResult>): TaskResult {
        let id = task.id

        if (dependenciesResult.fatal) {
            return Fatal
        }

        let dependencies = persistentDependencies(id, taskGraph, taskStorage)

        try {
            if (incremental && cutoff && dependenciesResult.cached) {
                if (id.isGenerated) {
                    task.compute()
                    let newInputCache = cache.forceComputeDepHash(dependencies)
                    cache.update(id, newInputCache, task.computedHash(), task.asDataModel())
                    return Cached
                }
                if (canCutoffEarly(id, dependencies)) {
                    return Cached
                }
            }

            task.compute()

            /**
             * Safeguard: if a task succeeds but its output artifact differs from expected,
             * we fail caching instead of incorrectly marking the task as failed.
             */
            let computedHash = if (let Some(computedHash) <- task.tryComputedHash()) {
                computedHash
            } else {
                cache.remove(id)
                return Rebuild
            }

            let newInputCache = if (id.isMonitor) {
                cache.forceComputeDepHash([])
            } else { cache.forceComputeDepHash(dependencies) }

            if (incremental && cutoff && let Some(hash) <- cache.readOutputHash(id) && computedHash == hash) {
                cache.update(id, newInputCache, computedHash, task.asDataModel())
                return Cached
            } else {
                cache.update(id, newInputCache, computedHash, task.asDataModel())
                return Rebuild
            }
        } catch (e: IncrementalEngineException) {
            return Fatal
        }
    }

    private func canCutoffEarly(id: TaskId, dependencies: Array<TaskId>): Bool {
        if (id.isDerived) {
            return false
        }
        match ((cache.computeDependenciesHash(dependencies), cache.readInputHash(id))) {
            case (Some(depsHash), Some(inputHash)) => depsHash == inputHash && taskStorage[id].readValidCachedValue()
            case _ => false
        }
    }
}

// Exercise the private scheduler without running a compiler or a filesystem watcher.
@When[test]
func rebuildWithMonitors(cachePath: Path, spawnMonitor: (() -> Unit) -> Future<Unit>): TaskResult {
    let engine = IncrementalEngine(cacheLocation: cachePath)
    let context = engine.taskContext
    for (name in ["a", "b"]) {
        let producer = TaskId.Compile(name, targetConfigName, false, false, Static, "")
        let monitor = TaskId.Monitor(name, targetConfigName, false, false, "")
        let channel = MonitorChannel()
        engine.monitorChannels[producer] = channel
        engine.monitorTasks[producer] = monitor
        context.createTask(id: producer, dependencies: [], comp: { => CompilerOptions(1) })
        context.createTask(id: monitor, dependencies: [producer], comp: { =>
            let _ = channel.remove()
            CompilerOptions(2)
        })
    }
    let graph = context.taskGraphBuilder.finish()
    Rebuilder(jobs: 2, verbose: false, monitorChannels: engine.monitorChannels, monitorTasks: engine.monitorTasks,
        taskStorage: context.taskStorage, dirtyGraph: graph, taskGraph: graph, cache: engine.cache,
        cutoff: false, incremental: false, spawnMonitor: spawnMonitor).rebuild()
}

@When[test]
func verifyPluginArtifactCheckKindAndLegacyRejection(outputType: OutputType, target: String): Bool {
    let task = CompileTask(
        id: TaskId.Compile("plug", target, false, false, outputType, ""),
        targetPath: "target",
        fullName: "plug",
        filename: "plug",
        outputType: outputType,
        target: target,
        isPluginOutput: true
    )
    let group = createArtifactGroup(task)
    let legacy = ArtifactGroup(Artifact(group.primary.path, CheckExists), group.cjo)
    group.primary.checkKind == CheckContents && !legacy.matchesSchema(group) && group.matchesSchema(group)
}

@When[test]
func verifyFailedConsumerInvalidationAndTransitiveHash(root: Path): Bool {
    let cachePath = root.join(".dep-cache")
    let leafA = root.join("libleaf.a").toString()
    let leafCjo = root.join("leaf.cjo").toString()
    let midA = root.join("libmid.a").toString()
    let midCjo = root.join("mid.cjo").toString()
    let appExe = root.join("app").toString()
    let appCjo = root.join("app.cjo").toString()
    File.writeTo(leafA, "leaf-v1".toArray())
    File.writeTo(leafCjo, "leaf-cjo-same".toArray())
    File.writeTo(midA, "mid-v1".toArray())
    File.writeTo(midCjo, "mid-cjo-same".toArray())
    File.writeTo(appExe, "app-v1".toArray())
    File.writeTo(appCjo, "app-cjo-same".toArray())

    let leafId = TaskId.Compile("leaf", targetConfigName, false, false, Static, "")
    let midId = TaskId.Compile("mid", targetConfigName, false, false, Static, "")
    let appId = TaskId.Compile("app", targetConfigName, false, false, Exe, "")

    func runBuild(leafBytes: String, failApp: Bool): (TaskResult, Bool) {
        let appRan = AtomicBool(false)
        let engine = IncrementalEngine(cacheLocation: cachePath)
        let ctx = engine.taskContext
        let leafTask = ctx.createTask(id: leafId, dependencies: [], comp: { =>
            File.writeTo(leafA, leafBytes.toArray())
            ArtifactGroup(Artifact(leafA, CheckContents), Artifact(leafCjo, CheckContents))
        }, cache: engine.cache)
        let leafCjoTask = leafTask.map { ag => ag.cjo }
        let _ = ctx.createTask(id: midId, dependencies: [leafCjoTask.id], comp: { =>
            ArtifactGroup(Artifact(midA, CheckContents), Artifact(midCjo, CheckContents))
        }, cache: engine.cache)
        let _ = ctx.createTask(id: appId, dependencies: [midId], comp: { =>
            appRan.store(true)
            if (failApp) { throw Exception("injected link failure") }
            File.writeTo(appExe, ("app-" + leafBytes).toArray())
            ArtifactGroup(Artifact(appExe, CheckExists), Artifact(appCjo, CheckContents))
        }, cache: engine.cache)
        engine.askAll()
        (engine.execute(), appRan.load())
    }

    let (r1, ran1) = runBuild("leaf-v1", false)
    if (r1 != Rebuild || !ran1) { return false }
    File.writeTo(leafA, "leaf-v2".toArray())
    let (r2, ran2) = runBuild("leaf-v2", true)
    if (r2 != Fatal || !ran2) { return false }
    let (r3, ran3) = runBuild("leaf-v2", false)
    if (r3 != Rebuild || !ran3) { return false }
    String.fromUtf8(File.readFrom(appExe)) == "app-leaf-v2"
}

@When[test]
func verifyMissingArtifactHashInvalidatesStaleCache(root: Path): Bool {
    let cachePath = root.join(".dep-cache")
    let leafA = root.join("libleaf.a").toString()
    let leafCjo = root.join("leaf.cjo").toString()
    let appExe = root.join("app").toString()
    let appCjo = root.join("app.cjo").toString()
    File.writeTo(leafA, "leaf-v1".toArray())
    File.writeTo(leafCjo, "leaf-cjo-v1".toArray())
    File.writeTo(appExe, "app-v1".toArray())
    File.writeTo(appCjo, "app-cjo-v1".toArray())

    let optsId = TaskId.ReadCompilerOptions("leaf-opts")
    let leafId = TaskId.Compile("leaf", targetConfigName, false, false, Static, "")
    let appId = TaskId.Compile("app", targetConfigName, false, false, Exe, "")

    func runBuild(optsVer: Hash, dropLeafArtifact: Bool, leafBytes: String): (TaskResult, Bool, Bool, Bool) {
        let leafRan = AtomicBool(false)
        let appRan = AtomicBool(false)
        let engine = IncrementalEngine(cacheLocation: cachePath)
        let ctx = engine.taskContext
        let _ = ctx.createTask(id: optsId, dependencies: [], comp: { => CompilerOptions(optsVer) }, cache: engine.cache)
        let _ = ctx.createTask(id: leafId, dependencies: [optsId], comp: { =>
            leafRan.store(true)
            if (dropLeafArtifact) {
                try { remove(Path(leafA)) } catch (_: Exception) {}
            } else {
                File.writeTo(leafA, leafBytes.toArray())
            }
            ArtifactGroup(Artifact(leafA, CheckContents), Artifact(leafCjo, CheckContents))
        }, cache: engine.cache)
        let _ = ctx.createTask(id: appId, dependencies: [leafId], comp: { =>
            appRan.store(true)
            File.writeTo(appExe, ("app-" + leafBytes).toArray())
            ArtifactGroup(Artifact(appExe, CheckContents), Artifact(appCjo, CheckContents))
        }, cache: engine.cache)
        engine.askAll()
        let result = engine.execute()
        let leafStillCached = engine.cache.readOutputHash(leafId).isSome()
        (result, leafRan.load(), appRan.load(), leafStillCached)
    }

    // 1. Clean initial build populates cache for both leaf and app.
    let (r1, leaf1, app1, cached1) = runBuild(1, false, "leaf-v1")
    if (r1 != Rebuild || !leaf1 || !app1 || !cached1) { return false }

    // 2. Make leaf dirty (via disk edit), then produce a missing artifact so tryComputedHash() returns None.
    File.writeTo(leafA, "leaf-dirty".toArray())
    let (r2, leaf2, app2, cached2) = runBuild(1, true, "leaf-missing")
    if (r2 != Rebuild || !leaf2 || !app2 || cached2) { return false }

    // 3. Even if stale v1 bytes reappear on disk with unchanged optsVer=1, leaf must NOT hit build-1's stale cache entry.
    File.writeTo(leafA, "leaf-v1".toArray())
    let (r3, leaf3, app3, cached3) = runBuild(1, false, "leaf-v3")
    r3 == Rebuild && leaf3 && app3 && cached3 && String.fromUtf8(File.readFrom(appExe)) == "app-leaf-v3"
}

@When[test]
func verifyDependencyFingerprints(root: Path): Bool {
    let cache = IncrementalCache(cacheLocation: root.join(".dep-cache"), isPersistent: { _ => false })
    let a = TaskId.ReadCompilerOptions("A")
    let b = TaskId.ReadCompilerOptions("B")
    cache.update(a, 0, 17, DataModelString(""))
    if (cache.computeDependenciesHash([a, b]).isSome() ||
        cache.forceComputeDepHash([a, b]) != cache.forceComputeDepHash([a])) { return false }
    cache.update(b, 0, 29, DataModelString(""))
    let original = cache.forceComputeDepHash([a, b])
    let onlyA = cache.forceComputeDepHash([a])
    if (cache.computeDependenciesHash([b, a]) != Some(original)) { return false }

    cache.update(a, 0, 29, DataModelString(""))
    cache.update(b, 0, 17, DataModelString(""))
    let swapped = cache.forceComputeDepHash([a, b])
    swapped != original && cache.computeDependenciesHash([b, a]) == Some(swapped) &&
        cache.forceComputeDepHash([b]) != onlyA
}

@When[test]
func verifyNativeExeAndDynamicCheckContentsAndCorruptionRebuild(root: Path): Bool {
    let optsId = TaskId.ReadCompilerOptions("native-opts")
    let exeTask = CompileTask(
        id: TaskId.Compile("app", targetConfigName, false, false, Exe, ""),
        targetPath: root.toString(),
        fullName: "app",
        filename: "app",
        outputType: Exe,
        target: targetConfigName,
        isPluginOutput: false
    )
    let dynTask = CompileTask(
        id: TaskId.Compile("dyn", targetConfigName, false, false, Dynamic, ""),
        targetPath: root.toString(),
        fullName: "dyn",
        filename: "dyn",
        outputType: Dynamic,
        target: targetConfigName,
        isMacro: false,
        isPluginOutput: false
    )
    let exeGroup = createArtifactGroup(exeTask)
    let dynGroup = createArtifactGroup(dynTask)
    let legacyExe = ArtifactGroup(Artifact(exeGroup.primary.path, CheckExists), exeGroup.cjo)
    let legacyDyn = ArtifactGroup(Artifact(dynGroup.primary.path, CheckExists), dynGroup.cjo)
    if (exeGroup.primary.checkKind != CheckContents || dynGroup.primary.checkKind != CheckContents) { return false }
    if (legacyExe.matchesSchema(exeGroup) || legacyDyn.matchesSchema(dynGroup)) { return false }

    let cachePath = root.join(".dep-cache")
    func runBuild(): (TaskResult, Bool, Bool) {
        let exeRan = AtomicBool(false)
        let dynRan = AtomicBool(false)
        let engine = IncrementalEngine(cacheLocation: cachePath)
        let ctx = engine.taskContext
        let _ = ctx.createTask(id: optsId, dependencies: [], comp: { => CompilerOptions(1) }, cache: engine.cache)
        let _ = ctx.createTask(id: exeTask.id, dependencies: [optsId], comp: { =>
            exeRan.store(true)
            File.writeTo(exeGroup.primary.path, "native-exe-good".toArray())
            File.writeTo(exeGroup.cjo.path, "exe-cjo-same".toArray())
            exeGroup
        }, cache: engine.cache, validateCached: { cached => cached.matchesSchema(exeGroup) })
        let _ = ctx.createTask(id: dynTask.id, dependencies: [optsId], comp: { =>
            dynRan.store(true)
            File.writeTo(dynGroup.primary.path, "native-dyn-good".toArray())
            File.writeTo(dynGroup.cjo.path, "dyn-cjo-same".toArray())
            dynGroup
        }, cache: engine.cache, validateCached: { cached => cached.matchesSchema(dynGroup) })
        engine.askAll()
        (engine.execute(), exeRan.load(), dynRan.load())
    }

    let (r1, exe1, dyn1) = runBuild()
    if (r1 != Rebuild || !exe1 || !dyn1) { return false }
    let (r2, exe2, dyn2) = runBuild()
    if (r2 != Cached || exe2 || dyn2) { return false }

    // Swapping the two outputs preserves the set of file hashes but invalidates the executable.
    let primaryBytes = File.readFrom(exeGroup.primary.path)
    let cjoBytes = File.readFrom(exeGroup.cjo.path)
    File.writeTo(exeGroup.primary.path, cjoBytes)
    File.writeTo(exeGroup.cjo.path, primaryBytes)
    let (result, exeRan, dynRan) = runBuild()
    if (result == Fatal || !exeRan || dynRan || File.readFrom(exeGroup.primary.path) != primaryBytes ||
        File.readFrom(exeGroup.cjo.path) != cjoBytes) { return false }

    // Truncate native exe in place while keeping its .cjo intact -> must relink exe only.
    File.writeTo(exeGroup.primary.path, Array<Byte>())
    let (r3, exe3, dyn3) = runBuild()
    if (r3 == Fatal || !exe3 || dyn3) { return false }
    if (String.fromUtf8(File.readFrom(exeGroup.primary.path)) != "native-exe-good") { return false }

    // Corrupt native dylib in place with identical byte length while keeping its .cjo intact -> must relink dylib only.
    File.writeTo(dynGroup.primary.path, "native-dyn-BAD!".toArray())
    let (r4, exe4, dyn4) = runBuild()
    r4 != Fatal && !exe4 && dyn4 && String.fromUtf8(File.readFrom(dynGroup.primary.path)) == "native-dyn-good"
}

// CACHING

// Non-cacheable data (e.g. root inputs, always computed)
interface IncData {
    // case None  - Although, value is known, the current state is invalid and the task should be recomputed
    // case value - The value is valid, and can be reused
    func incHash(): ?Hash
}

// Cacheable data
interface SerializableIncData<T> <: IncData where T <: Serializable<T> {
    // case None  - Although, value is known, the current state is invalid and the task should be recomputed
    // case value - The value is valid, and can be reused
    func incHash(): ?Hash
}

private class CacheItem <: Serializable<CacheItem> {
    private static let VALUE = "value"
    private static let INPUT_HASH = "inputHash"
    private static let OUTPUT_HASH = "outputHash"

    CacheItem(
        let value: DataModel,
        let inputHash: Hash,
        let outputHash: Hash
    ) { }

    public func serialize(): DataModel {
        DataModelStruct()
            .add(Field(VALUE, value))
            .add(field(INPUT_HASH, inputHash))
            .add(field(OUTPUT_HASH, outputHash))
    }

    public static func deserialize(dm: DataModel): CacheItem {
        let dms = match (dm) {
            case dms: DataModelStruct => dms
            case _ => throw DataModelException("this data is not DataModelStruct")
        }
        let value = dms.get(VALUE)
        let inputHash = Hash.deserialize(dms.get(INPUT_HASH))
        let outputHash = Hash.deserialize(dms.get(OUTPUT_HASH))
        CacheItem(value, inputHash, outputHash)
    }
}

private class IncrementalCache {
    private let inMemoryCache = ConcurrentHashMap<TaskId, Hash>()
    private let persistentCache: ConcurrentHashMap<TaskId, CacheItem>

    IncrementalCache (
        private let cacheLocation!: Path,
        private let isPersistent!: (TaskId) -> Bool
    ) {
        this.persistentCache = readCacheFromJson(cacheLocation)
    }

    private func getCacheItem(id: TaskId): ?CacheItem {
        if (isPersistent(id)) {
            persistentCache.get(id)
        } else {
            None
        }
    }

    func update(id: TaskId, inputHash: Hash, outputHash: Hash, dm: DataModel): Unit {
        if (isPersistent(id)) {
            persistentCache.add(id, CacheItem(dm, inputHash, outputHash))
        } else {
            inMemoryCache.add(id, outputHash)
        }
    }

    func remove(id: TaskId): Unit {
        persistentCache.remove(id)
        inMemoryCache.remove(id)
    }

    func readValue(id: TaskId): ?DataModel {
        getCacheItem(id)?.value
    }

    func readInputHash(id: TaskId): ?Hash {
        getCacheItem(id)?.inputHash
    }

    func readOutputHash(id: TaskId): ?Hash {
        getCacheItem(id)?.outputHash ?? inMemoryCache.get(id)
    }

    private func cachedDependencies(dependencies: Array<TaskId>): Array<(String, Hash)> {
        let pairs = ArrayList<(String, Hash)>()
        for (id in dependencies) {
            if (let Some(hash) <- readOutputHash(id)) {
                pairs.add((id.toString(), hash))
            }
        }
        pairs.toArray()
    }

    private func hashDependencies(pairs: Array<(String, Hash)>): Hash {
        // Use the same task names as the persistent cache, independent of graph traversal order.
        sort(pairs, by: { a, b => a[0].compare(b[0]) })
        var hasher = DefaultHasher()
        for ((id, hash) in pairs) {
            hasher.write(id.hashCode())
            hasher.write(hash)
        }
        hasher.finish()
    }

    func computeDependenciesHash(dependencies: Array<TaskId>): ?Hash {
        let cachedDeps = cachedDependencies(dependencies)
        if (dependencies.size != cachedDeps.size) {
            return None
        }
        Some(hashDependencies(cachedDeps))
    }

    func forceComputeDepHash(dependencies: Array<TaskId>): Hash {
        hashDependencies(cachedDependencies(dependencies))
    }

    private static func readCacheFromJson(cacheLocation: Path): ConcurrentHashMap<TaskId, CacheItem> {
        let dm = readJsonFileOrEmpty(cacheLocation)
        try {
            // stdx.serialization.serialization doesn't work properly with non-string keys
            let hashmap = HashMap<String, CacheItem>.deserialize(dm)
                .iterator().map {it => (TaskId.fromString(it[0]), it[1])} |>
                collectHashMap
            ConcurrentHashMap(hashmap)
        } catch (e: Exception) {
            eprintln(tr("Warning: failed to parse cache file, clean build will be performed. File location: ${cacheLocation}",
                "警告：解析缓存文件失败，将执行全量构建。文件位置：${cacheLocation}"))
            eprintln(e.message)
            ConcurrentHashMap()
        }
    }

    func storeCache(): Unit {
        writeJsonToFile(cacheLocation, persistentCache)
    }
}

private func readJsonFileOrEmpty(path: Path): DataModel {
    try {
        let barray = File.readFrom(path)
        let s = String.fromUtf8(barray)
        let json = JsonValue.fromStr(s)
        let res = DataModel.fromJson(json)
        return res
    } catch (e: Exception) {
        DataModel.fromJson(JsonObject())
    }
}

private func writeJsonToFile(path: Path, cache: ConcurrentHashMap<TaskId, CacheItem>): Unit {
    try {
        // stdx.serialization.serialization doesn't work properly with non-string keys
        let dm = (cache |> map { it => (it[0].toString(), it[1]) } |> collectHashMap).serialize()
        let json = dm.toJson()
        let s = json.toJsonString()
        let barray = s.toArray()
        File.writeTo(path, barray)
    } catch (e: Exception) {
        eprintln(tr("Warning: failed to update cache file. File location: ${path}",
            "警告：更新缓存文件失败。文件位置：${path}"))
        eprintln(e.message)
    }
}


private func getCompilePackageDesc(compileTask: CompileTask): String {
    if (compileTask.isMultiplatform) {
        tr("`${compileTask.sourceSetDir}` part of package `${compileTask.fullName}`",
            "包 `${compileTask.fullName}` 的 `${compileTask.sourceSetDir}` 部分")
    } else {
        "package `${compileTask.fullName}`"
    }
}

private func callCompiler(compileTask: CompileTask, args: ArrayList<String>, envBuilder: EnvironmentBuilder, buildConfig: BuildConfig): Bool {
    // Only an observed successful compiler exit can make this task succeed.
    var execCmdFlag: Bool = false

    specifyCjcJobs(args, buildConfig.cjcJobs)
    configureJobserverEnvironment(envBuilder)

    let env = getVariables()
    let commandStr = getCmdStr(envBuilder.asCliStrings(env), COMPILE_TOOL, args)
    let pkgDesc = getCompilePackageDesc(compileTask)
    if (buildConfig.isVerbose) {
        let verbose = "Compiling ${pkgDesc}: ${commandStr}\n"
        writeFile(compileTask.outLogFile, verbose, Append)
    }

    if (compileTask.shouldProfileCompilation) {
        addStartTime(compileTask.fullName, commandStr)
    }

    let outFilePath = compileTask.outLogFile
    let errFilePath = compileTask.errLogFile
    let (outFile, errFile) = try {
        (File(outFilePath, OpenMode.Append), File(errFilePath, OpenMode.Append))
    } catch (e: Exception) {
        eprintln(e.message)
        eprintln(tr("Error: create '${outFilePath}' failed", "错误：创建 '${outFilePath}' 失败"))
        return false
    }

    try {
        let workDir: ?Path = if (isWasmJsTarget(compileTask.target)) { Some(Path(compileTask.modulePath)) } else { None }
        let (compilerTool, compilerArgs) = cjcCompileCommand(args)
        if (let Some(returnCode) <- execAndToFile(compilerTool, compilerArgs, outFile, errFile,
            envBuilder: envBuilder, originalEnv: env, workingDirectory: workDir)) {
            execCmdFlag = (returnCode == 0)
            if (execCmdFlag) {
                if (compileTask.shouldProfileCompilation) {
                    moveCjcProfToCjpmDir(compileTask, buildConfig.globalConfig.compilePerformanceTargetDir)
                }
            } else {
                let errmesg = tr("Error: failed to compile ${pkgDesc}, return code is ${returnCode}\n",
                    "错误：编译 ${pkgDesc} 失败，返回码为 ${returnCode}\n")
                errFile.write(errmesg.toArray())
            }
        } else {
            errFile.write(tr("Error: failed to compile ${pkgDesc} with exception occurred\n",
                "错误：编译 ${pkgDesc} 失败，发生异常\n").toArray())
        }
    } catch (e: Exception) {
        eprintln(tr("Error: failed to write error log into ${errFilePath}: ${e.message}",
            "错误：将错误日志写入 ${errFilePath} 失败：${e.message}"))
        execCmdFlag = false
    }
    outFile.close()
    errFile.close()

    if (compileTask.shouldProfileCompilation) {
        addEndTime(compileTask.fullName)
    }
    return execCmdFlag
}

// COMPILER PROFILING
private func moveCjcProfToCjpmDir(compileTask: CompileTask, profcompilePerformancePath: String): Unit {
    let profSuffixArray: Array<String> = [".mem.prof", ".time.prof", ".info.prof"]
    for (profSuffix in profSuffixArray) {
        let pkgNameProfPath = Path(compileTask.targetPath).join(compileTask.fullName + profSuffix)
        if (exists(pkgNameProfPath)) {
            let path: String = match (compileTask.isMultiplatform) {
                case true => prepareSourceSetPerformPath(profcompilePerformancePath, compileTask)
                case _ => profcompilePerformancePath
            }
            let profPath = Path(path).join(compileTask.fullName + profSuffix)
            copy(pkgNameProfPath, to: profPath, overwrite: true)
            remove(pkgNameProfPath)
        } else {
            eprintln(tr("Error: cannot find ${pkgNameProfPath.toString()} file",
                "错误：找不到文件 ${pkgNameProfPath.toString()}"))
        }
    }
    return
}

private class FeatureMapping <: Serializable<FeatureMapping> {
    private static let PATH_FIELD = "path"
    private static let FEATURES_FIELD = "features"

    FeatureMapping(
        public let path: String,
        public let features: HashSet<Feature>
    ) {}

    public func serialize(): DataModel {
        DataModelStruct()
            .add(Field(PATH_FIELD, path.serialize()))
            .add(Field(FEATURES_FIELD, features.serialize()))
    }

    public static func deserialize(dm: DataModel): FeatureMapping {
        let dms = match (dm) {
            case dms: DataModelStruct => dms
            case _ => throw DataModelException("this data is not DataModelStruct")
        }
        let _path = String.deserialize(dms.get(PATH_FIELD))
        let _features = HashSet<Feature>.deserialize(dms.get(FEATURES_FIELD))
        return FeatureMapping(_path, _features)
    }
}

private let PROF_MAPPING_MUTEX = Mutex()

func prepareSourceSetPerformPath(profilerPath: String, compileTask: CompileTask): String {
    assertion { => compileTask.sourceSetDir.endsWith("product") }

    var sourceSetPath: String = compileTask.sourceSetDir
    if (compileTask.product) {
        sourceSetPath = sourceSetPath.trimEnd("product")
    } else {
        sourceSetPath = sourceSetPath.trimEnd("nonproduct")
    }
    // sourceSet path begins with './' or '.\\'
    let path = Path(profilerPath)
        .join(compileTask.rootPkgName)
        .join(sourceSetPath.trimStart(".${Path.Separator}"))

    synchronized(PROF_MAPPING_MUTEX) {
        if (!exists(path)) {
            createDirectory(path.toString())
            writeDataToMapping(compileTask, profilerPath, 
                Path(".")
                    .join(compileTask.rootPkgName)
                    .join(sourceSetPath.trimStart(".${Path.Separator}"))
                    .toString())
        }
    }
    return path.toString()
}

private func writeDataToMapping(compileTask: CompileTask, profilerPath: String, sourceSetPath: String): Unit {
    let path = Path(profilerPath)
        .join(compileTask.rootPkgName)
        .join("mapping.json")

    let fm = FeatureMapping(sourceSetPath.trimEnd(Path.Separator), compileTask.sourceSetFeatures)
    if (!fileExists(path)) {
        let dm = [fm].serialize()
        let json = dm.toJson()
        createAndWriteFile(path.toString(), json.toJsonString())
    } else {
        let data = readJsonFileOrEmpty(path)
        let dmSeq: DataModelSeq = match (data) {
            case dms: DataModelSeq => dms
            case _ => throw Exception("this data is not DataModelSeq")
        }
        dmSeq.add(fm.serialize())
        let json = dmSeq.toJson()
        writeFile(path.toString(), json.toJsonString(), OpenMode.Write)
    }
    return
}

private func addStartTime(fullName: String, cmdArgs: String): Unit {
    synchronized(CACHE_MUTEX) {
        SHOW_CACHE.add(PkgInfo(fullName, "B", DateTime.now().toUnixTimeStamp().toMilliseconds()))
        COMMAND_CACHE.add(CommandInfo(fullName, cmdArgs))
    }
    return
}

private func addEndTime(fullName: String): Unit {
    synchronized(CACHE_MUTEX) {
        SHOW_CACHE.add(PkgInfo(fullName, "E", DateTime.now().toUnixTimeStamp().toMilliseconds()))
    }
    return
}

// COMPILER PARALLELIZATION
private let cjcJobsOption = Regex("^(-j(=?[0-9]+)?|--jobs(=[0-9]+)?)$")

func specifyCjcJobs(args: ArrayList<String>, cjcParallelConfig: CjcParallelConfig): Unit {
    if (let Specific(jobs) <- cjcParallelConfig) {
        for (arg in args) {
            if (cjcJobsOption.matches(arg)) {
                return
            }
        }
        args.add("-j${jobs}", at: 0)
    }
}

// EXCEPTIONS
private abstract class IncrementalEngineException <: Exception {
    IncrementalEngineException(msg: String) { super(msg) }
}

private class TaskNotFoundException <: IncrementalEngineException {
    TaskNotFoundException(id: TaskId) {
        super("Couldn't find task with id `${id}`")
    }
}

private class FinalizedBuildException <: IncrementalEngineException {
    FinalizedBuildException() {
        super("IncrementalEngine object is finalized and cannot be changed")
    }
}

private class DataMistypeException <: IncrementalEngineException {
    DataMistypeException(id: TaskId) {
        super("Task `${id}` stores the value of wrong type")
    }
}

private class NotComputedInputException <: IncrementalEngineException {
    NotComputedInputException(id: TaskId) {
        super("Tried to get value from task `${id}` before calling `engine.execute()`")
    }
}

private class MissingArtifactException <: IncrementalEngineException {
    MissingArtifactException(id: TaskId) {
        super("Task `${id}` was executed, but artifact didn't get produced or got missing")
    }
}

private class TaskComputeException <: IncrementalEngineException {
    TaskComputeException(id: TaskId, error: Exception) {
        super("Task `${id}` threw an exception:\n${error}")
    }
}

// UTILITY
private func makeLogFileName(fullName: String, target: String, sourceSetDir: String, suffix: String): String {
    "${swapOrgName(fullName)}.${target}.${sourceSetDir}${suffix}".replace("/", "#").replace("\\", "#")
}

private func getLogFile(dir: String, taskId: TaskId): (String, String) {
    let (fullName, target, sourceSetDir, suffix) = match (taskId) {
        case Compile(f, t, _, _, _, s) => (f, t, s, "")
        case Link(f, t, _, _, _, s) => (f, t, s, ".link")
        case Monitor(f, t, _, _, s) => (f, t, s, ".monitor")
        case _ => throw Exception("Unsupported TaskId variant for log file: ${taskId}")
    }
    let logFileName = makeLogFileName(fullName, target, sourceSetDir, suffix)
    (Path(dir).join("${logFileName}.outlog").toString(), Path(dir).join("${logFileName}.errlog").toString())
}

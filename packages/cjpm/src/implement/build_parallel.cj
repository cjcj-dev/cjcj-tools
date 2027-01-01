// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.collection.concurrent.*
import std.env.getVariable
import std.fs.*

import stdx.encoding.json.*

import cjpm.config.*
import cjpm.util.*
import cjpm.watcher.CjoPublicationWatcher

type MonitorChannel = LinkedBlockingQueue<(MonitorNotification, String)>

enum MonitorNotification {
    | Failed
    | FoundCjoFile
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

private func registerCompileTasks(
    compileTasksData: ArrayList<CompileTask>,
    typeInfoOnlyDeps: HashSet<TaskId>,
    buildConfig: BuildConfig,
    engine: IncrementalEngine
): Unit {
    let mappedTaskIds = HashMap<TaskId, TaskId>()
    let sdkByTarget = HashMap<String, Array<String>>()

    // Use the same CJO hash as Monitor so switching pipeline modes
    // does not invalidate consumers that only need type information.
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
func registerReadCompilerOptionsTask(engine: IncrementalEngine, compileTask: CompileTask,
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
        res.add(all: buildScriptCacheOptions(compileTask))
        if (!compileTask.linkOption.isEmpty() && compileTask.outputType != Obj &&
            (compileTask.outputType != Static || compileTask.requiredForTests)) {
            try {
                res.add(all: linkInputCacheOptions(compileTask.linkOption, buildConfig.globalConfig.rootPath,
                    compileTask.modulePath))
            } catch (e: ResponseFileException) {
                eprintln(e.message)
                return CompilerOptions(0, cacheable: false)
            }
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
        addBuildScriptCjcEnv(envBuilder, compileTask.modulePath)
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

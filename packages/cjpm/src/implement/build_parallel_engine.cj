// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.fs.*

import cjpm.config.*
import cjpm.util.*

class EngineConfig {
    public EngineConfig(
        public let incremental!: Bool = true,
        public let cutoff!: Bool = true,
        public let jobs!: ?Int64 = None,
        public let verbose!: Bool = false
    ) { }
}

class IncrementalEngine {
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
            taskStorage: storage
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
            if (let Some(newHash) <- input.tryComputedHash()) {
                if (cache.readOutputHash(id) != newHash) {
                    cache.update(id, 0, newHash, input.asDataModel())
                }
            } else {
                cache.remove(id)
                dirtyTasks.add(id)
            }
        }

        for (id in graph.toposort where !dirtyTasks.contains(id)) {
            // Root inputs were just read. Only consumers need their new hash.
            match (id) {
                case ReadPackageSource(_, _) | ReadCompilerOptions(_) => continue
                case _ => ()
            }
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

func linkConsumesTransitiveArchives(id: TaskId, taskStorage: ReadOnlyMap<TaskId, ErasedTask>): Bool {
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

func persistentDependencies(id: TaskId, graph: DAG<TaskId, Unit>,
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

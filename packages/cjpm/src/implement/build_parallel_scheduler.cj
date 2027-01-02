// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.deriving.Derive
import std.env.getVariable
import std.sync.*

import cjpm.util.*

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

class Rebuilder {
    private let logger: BoundedFileLogger
    private let verbose: Bool
    private let semaphore: ?Semaphore
    private let jobserver: ?Jobserver
    private let jobs: ?Int64
    private let rebuiltTasks: HashSet<TaskId> = HashSet<TaskId>()
    private let stateMutex = Mutex()
    private let ready: Condition
    private let readyQueues = TreeMap<Int64, ArrayDeque<TaskId>>()
    private let depth = HashMap<TaskId, Int64>()
    private let results = HashMap<TaskId, TaskResult>()
    private let depsByTask = HashMap<TaskId, Array<TaskId>>()
    private let dependents = HashMap<TaskId, ArrayList<TaskId>>()
    private let inDegree = HashMap<TaskId, Int64>()
    private let deferredMonitors = HashSet<TaskId>()
    private let monitorFutures = ArrayList<Future<Unit>>()
    private var cancelled = false
    private var remainingTasks: Int64 = 0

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
        synchronized(stateMutex) { ready = stateMutex.condition() }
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
            if (let Some(monitorId) <- monitorTasks.get(id) && dirtySet.contains(monitorId)) {
                deferredMonitors.add(monitorId)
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
        let workerCount = if (nonDeferredCount <= 0) {
            1
        } else if (nonDeferredCount < maxWorkers) {
            nonDeferredCount
        } else {
            maxWorkers
        }

        // Rank the dirty graph, including producer-to-monitor edges. Derived
        // tasks pass through the consumer's depth without adding a compile.
        for (i in tasks.size - 1..=0 : -1) {
            let id = tasks[i]
            var longest = 0
            for (child in dirtyGraph.outcoming(id)) { longest = max(longest, depth[child]) }
            depth[id] = if (id.isDerived) { longest } else { longest + 1 }
        }
        for (id in tasks) {
            if (inDegree[id] == 0 && !deferredMonitors.contains(id)) {
                enqueue(id)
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

    // FIFO within a rank. After startup, all queue operations hold stateMutex.
    private func enqueue(id: TaskId): Unit {
        let rank = depth[id]
        if (!readyQueues.contains(rank)) { readyQueues[rank] = ArrayDeque<TaskId>() }
        readyQueues[rank].addLast(id)
    }

    private func cancelBuild(message: String): Unit {
        synchronized(stateMutex) {
            if (cancelled) { return }
            cancelled = true
            ready.notifyAll()
            for (channel in monitorChannels.values()) {
                channel.add((MonitorNotification.Failed, "cancellation"))
            }
        }
        eprintln(tr("Error: build scheduler failed: ${message}", "错误：构建调度失败：${message}"))
    }

    private func workerLoop(): Unit {
        while (true) {
            let id = synchronized(stateMutex) {
                while (!cancelled && remainingTasks > 0 && readyQueues.isEmpty()) { ready.wait() }
                if (cancelled || remainingTasks == 0) { return }
                let (rank, queue) = readyQueues.last.getOrThrow()
                let task = queue.removeFirst().getOrThrow()
                if (queue.isEmpty()) { readyQueues.remove(rank) }
                task
            }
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
                    enqueue(child)
                    ready.notify()
                }
            }
            logger.release()
            remainingTasks -= 1
            if (remainingTasks == 0) { ready.notifyAll() }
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
            } else if (let Some(hash) <- cache.computeDependenciesHash(dependencies)) {
                hash
            } else {
                cache.remove(id)
                return Rebuild
            }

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

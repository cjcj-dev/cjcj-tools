// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.fs.*
import std.sync.*

import stdx.serialization.serialization.*

import cjpm.config.*
import cjpm.util.*

// Exercise the scheduler without running a compiler or a filesystem watcher.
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

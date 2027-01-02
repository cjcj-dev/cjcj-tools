// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.env.getTempDirectory
import std.fs.*
import std.sync.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.compress.TarGzip
import stdx.encoding.json.*
import stdx.serialization.serialization.*
import cjpm.config.*

@Test
func artifactFingerprintIncludesPartialWordsAndLength(): Unit {
    let root = Directory.createTemp(getTempDirectory())
    try {
        let file = root.join("lib.a")
        let bytes = Array<Byte>(65544, repeat: 0)
        let seen = HashSet<Int64>()
        for (size in [0, 1, 7, 8, 9, 65535, 65536, 65537, 65543, 65544]) {
            File.writeTo(file, bytes[..size])
            let original = hashArtifactFile(file).getOrThrow()
            @Assert(seen.add(original))
            if (size == 0) { continue }
            bytes[size - 1] = 255
            File.writeTo(file, bytes[..size])
            @Assert(hashArtifactFile(file).getOrThrow() != original)
            bytes[size - 1] = 0
        }
    } finally {
        remove(root, recursive: true)
    }
}

@Test
func readyTasksPreferLongestRemainingChain(): Unit {
    let root = Directory.createTemp(getTempDirectory())
    try {
        let engine = IncrementalEngine(cacheLocation: root.join("cache"), config: EngineConfig(incremental: false, jobs: 1))
        let order = ArrayList<String>()
        func add(name: String, deps: Array<TaskId>): TaskId {
            let id = TaskId.Compile(name, targetConfigName, false, false, Static, "")
            engine.taskContext.createTask(id: id, dependencies: deps, comp: { =>
                order.add(name)
                CompilerOptions(1)
            })
            id
        }
        add("independent", [])
        let first = add("first", [])
        let second = add("second", [first])
        add("last", [second])
        engine.askAll()
        @Assert(engine.execute() == Rebuild)
        @Assert(order.toArray(), ["first", "second", "independent", "last"])
    } finally {
        remove(root, recursive: true)
    }
}

@Test
func binaryOrderMergesNewlyReadyAndExternalPackages(): Unit {
    let packages = HashMap<String, RequiresPackagesInfo>()
    for (name in ["z", "a", "b", "d"]) { packages[name] = RequiresPackagesInfo() }
    packages["a"].requires.add("b")
    packages["b"].requires.add("c")
    packages["d"].requires.add("c")
    packages["d"].requires.add("a")
    @Assert(packageReruiresSort(packages).packageRequiresSort.toArray(), ["b", "a", "d", "z"])
}

@Test
func emptyEnvironmentValuesHaveNoPathSeparator(): Unit {
    let builder = EnvironmentBuilder()
    builder.append("FIRST", "one")
    builder.prepend("SECOND", "two")
    let result = builder.finish([("FIRST", ""), ("SECOND", "")])
    @Assert(result["FIRST"], "one")
    @Assert(result["SECOND"], "two")
}

@Test
func registryDependencyNamesAreCompleteIdentifiers(): Unit {
    for (name in ["lib", "team::lib", "../lib", "team::", "lib\n", "lib/sub"]) {
        var valid = false
        try {
            let dep = IndexDep(name, "1.0.0", None, None, Static)
            valid = IndexDep.deserialize(dep.serialize()).name == name
        } catch (_: Exception) {}
        @Assert(valid, name == "lib" || name == "team::lib")
    }
}

@Test
func sourceArchiveRequiresExactlyTheDeclaredPackageTree(): Unit {
    let scratch = Directory.createTemp(getTempDirectory())
    try {
        let source = scratch.join("input")
        let pkg = source.join("demo-1.0.0")
        Directory.create(pkg, recursive: true)
        let archive = scratch.join("demo.cjp")
        File.writeTo(pkg.join("data"), "original".toArray())
        TarGzip.archive(fromDir: source, destFile: archive, includeBaseDirectory: false)
        let (ok, _) = uncompressCjp("", "demo", "1.0.0", File.readFrom(archive), scratch.toString())
        @Assert(ok)
        File.writeTo(pkg.join("data"), "changed".toArray())
        File.writeTo(source.join("extra"), [0])
        TarGzip.archive(fromDir: source, destFile: archive, includeBaseDirectory: false)
        let (accepted, _) = uncompressCjp("", "demo", "1.0.0", File.readFrom(archive), scratch.toString())
        @Assert(!accepted)
        let cached = scratch.join("source").join("default").join("demo-1.0.0").join("data")
        @Assert(String.fromUtf8(File.readFrom(cached)), "original")
    } finally { remove(scratch, recursive: true) }
}

@Test
func scriptPinCannotChangeSourceOrOverrideManifest(): Unit {
    let scratch = Directory.createTemp(getTempDirectory())
    try {
        let cfg = ScriptConfig()
        cfg.modulePath = scratch.toString()
        let lock = ModuleLock()
        let pin = DepInfo()
        pin.git = "https://example.invalid/project.git"
        pin.version = "1.0.0"
        pin.commitId = "1234567890123456789012345678901234567890"
        pin.source = gitLockSource(pin)
        lock.scripts["demo"] = pin
        @Assert(creatLockFile(cfg.modulePath, lock))
        cfg.scriptDep["demo"] = DepInfo("./local")
        let local = getScriptDeps(cfg, false).getOrThrow()["demo"]
        @Assert(local.path, Some("./local"))
        let declared = DepInfo()
        declared.git = pin.git
        declared.branch = "other"
        cfg.scriptDep["demo"] = declared
        @Assert(getScriptDeps(cfg, false).getOrThrow()["demo"].commitId.isNone())
        declared.branch = None
        @Assert(getScriptDeps(cfg, false).getOrThrow()["demo"].commitId, pin.commitId)
    } finally { remove(scratch, recursive: true) }
}

@Test
func targetChecksOnlyUseTheSelectedProfile(): Unit {
    let before = targetConfigName
    try {
        targetConfigName = "x86_64-unknown-linux-gnu"
        let targets = HashMap<String, TargetConfig>()
        let config = TargetConfig()
        targets[targetConfigName] = config
        config.debugTargetInfo.binDependencies.pathOption.add("missing-debug-directory")
        @Assert(verifyTargetConfig(targets, ".", "cjpm.toml"))
        @Assert(!verifyTargetConfig(targets, ".", "cjpm.toml", isDebug: true))
        config.commonTargetInfo.binDependencies.pathOption.add("missing-common-directory")
        @Assert(!verifyTargetConfig(targets, ".", "cjpm.toml"))
    } finally { targetConfigName = before }
}

@Test
func targetRuntimeAndScopedObjectNames(): Unit {
    @Assert(makeTargetExeName("team::app", "windows-gnu"), "app@team.exe")
    @Assert(makeTargetExeName("app@team.exe", "windows-gnu"), "app@team.exe")
    @Assert(makeTargetObjName("team::lib", "x86_64-w64-mingw32"), "lib@team.obj")
    @Assert(makeTargetObjName("team::lib", "x86_64-unknown-linux-gnu"), "lib@team.o")
    let (platform, arch) = getTargetKeywords("aarch64-linux-android")
    @Assert(platform, "android")
    @Assert(checkRuntimeLibDir("linux_android_aarch64_cjnative", platform, arch))
    @Assert(!checkRuntimeLibDir("linux_android_aarch64_cjnative", "linux", arch))
    @Assert(!checkRuntimeLibDir("linux_ohos_aarch64_cjnative", "linux", arch))
}

private func writeMockIndex(localRepo: Path, name: String, entries: Array<String>): Unit {
    let firstLevel = name[..2]
    let secondLevel = if (name.size > 3) { name[2..4] } else { name[2..3] }
    let indexDir = localRepo.join("index").join("default").join(firstLevel).join(secondLevel)
    Directory.create(indexDir, recursive: true)
    File.writeTo(indexDir.join(name), String.join(entries, delimiter: "\n").toArray())
}

private func makeDepRecordFromIndex(depot: Depot, indexMap: HashMap<String, HashMap<String, ArtifactIndex>>,
    name: String): DepRecord {
    return DepRecord(name, "[0.0.1,)", OutputType.Unknown(""), depot, indexMap)
}

@Test
func replacedModuleSetRollsBackOnResetStateAndBackjump(): Unit {
    let scratch = Directory.createTemp(getTempDirectory())
    try {
        // modA@2.0.0 requires replaced modX and unsatisfiable modB [9.0.0,); modA@1.0.0 has no deps.
        writeMockIndex(scratch, "modA", [
            "{\"organization\":\"\",\"name\":\"modA\",\"version\":\"2.0.0\",\"dependencies\":[{\"name\":\"modX\",\"require\":\"1.0.0\"},{\"name\":\"modB\",\"require\":\"[9.0.0,)\"}],\"test-dependencies\":[],\"yanked\":false,\"sha256sum\":\"\"}",
            "{\"organization\":\"\",\"name\":\"modA\",\"version\":\"1.0.0\",\"dependencies\":[],\"test-dependencies\":[],\"yanked\":false,\"sha256sum\":\"\"}"
        ])
        writeMockIndex(scratch, "modB", [
            "{\"organization\":\"\",\"name\":\"modB\",\"version\":\"1.0.0\",\"dependencies\":[],\"test-dependencies\":[],\"yanked\":false,\"sha256sum\":\"\"}"
        ])
        // Pre-populate cached source dir for winning modA-1.0.0 so downloadRepoDeps needs no network.
        Directory.create(scratch.join("source").join("default").join("modA-1.0.0"), recursive: true)

        let engine = DepAnalysisEngine()
        engine.depot.localRepo = scratch.toString()
        engine.replaceMap["modX"] = DepInfo(scratch.toString())
        engine.replaceMap["directRep"] = DepInfo(scratch.toString())

        let recA = makeDepRecordFromIndex(engine.depot, engine.indexMap, "modA")
        let depRecords = HashMap<String, DepRecord>()
        depRecords["modA"] = recA

        // 1. Direct resetState + backjump rollback checks
        let initialReplaced = HashSet<String>(["directRep"])
        engine.currentState = DepAnalysisState(depRecords, replacedModuleSet: initialReplaced)
        engine.historyStates.add(DepAnalysisState(engine.currentState))

        engine.currentState.currentModule = "modA"
        engine.currentState.fixedVersionMap["modA"] = "2.0.0"
        engine.currentState.replacedModuleSet.add("modX")
        engine.resetState("modA", "2.0.0")
        @Assert(engine.currentState.replacedModuleSet.contains("directRep"))
        @Assert(!engine.currentState.replacedModuleSet.contains("modX"))
        @Assert(engine.currentState.depRecordMap["modA"].banned.contains("2.0.0"))

        engine.currentState.currentModule = "modA"
        engine.currentState.fixedVersionMap["modA"] = "1.0.0"
        engine.currentState.replacedModuleSet.add("modY")
        engine.historyStates.add(DepAnalysisState(engine.currentState))
        @Assert(engine.backjump())
        @Assert(engine.currentState.replacedModuleSet.contains("directRep"))
        @Assert(!engine.currentState.replacedModuleSet.contains("modY"))
        @Assert(engine.currentState.depRecordMap["modA"].banned.contains("1.0.0"))

        // 2. End-to-end doStateProcessing: tries modA@2.0.0 (adds modX then fails on modB), rolls back, picks modA@1.0.0.
        let engine2 = DepAnalysisEngine()
        engine2.depot.localRepo = scratch.toString()
        engine2.replaceMap["modX"] = DepInfo(scratch.toString())
        engine2.replaceMap["directRep"] = DepInfo(scratch.toString())
        let depRecords2 = HashMap<String, DepRecord>()
        depRecords2["modA"] = makeDepRecordFromIndex(engine2.depot, engine2.indexMap, "modA")
        engine2.currentState = DepAnalysisState(depRecords2, replacedModuleSet: HashSet<String>(["directRep"]))
        engine2.historyStates.add(DepAnalysisState(engine2.currentState))

        @Assert(engine2.doStateProcessing())
        @Assert(engine2.currentState.fixedVersionMap["modA"], "1.0.0")
        @Assert(engine2.replacedModuleSet.contains("directRep"))
        @Assert(!engine2.replacedModuleSet.contains("modX"))
    } finally {
        try { remove(scratch, recursive: true) } catch (_: Exception) {}
    }
}

@Test
func binaryDependencyCyclesDetectedInSortAndTopoSort(): Unit {
    // 2-node binary cycle A -> B -> A
    let cyclicMap = HashMap<String, RequiresPackagesInfo>()
    let infoA = RequiresPackagesInfo(false, "/tmp/bin", "/tmp/bin/A")
    infoA.requires.add("B")
    let infoB = RequiresPackagesInfo(false, "/tmp/bin", "/tmp/bin/B")
    infoB.requires.add("A")
    cyclicMap["A"] = infoA
    cyclicMap["B"] = infoB

    let sortedCyclic = packageReruiresSort(cyclicMap)
    @Assert(sortedCyclic.packageRequiresSort.size, 0)
    @Assert(sortedCyclic.packageRequiresSort.size != cyclicMap.size)
    @Assert(!sortedCyclic.isEmpty())

    // Self-edge binary cycle C -> C
    let selfMap = HashMap<String, RequiresPackagesInfo>()
    let infoC = RequiresPackagesInfo(false, "/tmp/bin", "/tmp/bin/C")
    infoC.requires.add("C")
    selfMap["C"] = infoC
    let sortedSelf = packageReruiresSort(selfMap)
    @Assert(sortedSelf.packageRequiresSort.size, 0)
    @Assert(sortedSelf.packageRequiresSort.size != selfMap.size)

    // topoSort rejects binary cycle alongside independent source package S
    let dm1 = DepModel(GlobalConfig())
    let srcS = ResolveItem()
    srcS.fullName = "S"
    dm1.packageDepMap["S"] = srcS
    dm1.sourceCodePkgList.add("S")
    dm1.binaryPkgList["A"] = infoA
    dm1.binaryPkgList["B"] = infoB
    @Assert(!topoSort(dm1))

    // topoSort rejects joint source-binary cycle S -> BinPkg -> S
    let dm2 = DepModel(GlobalConfig())
    let srcS2 = ResolveItem()
    srcS2.fullName = "S"
    srcS2.requires.add("BinPkg")
    dm2.packageDepMap["S"] = srcS2
    dm2.sourceCodePkgList.add("S")
    let binInfo = RequiresPackagesInfo(false, "/tmp/bin", "/tmp/bin/BinPkg")
    binInfo.requires.add("S")
    dm2.binaryPkgList["BinPkg"] = binInfo
    @Assert(!topoSort(dm2))

    // topoSort accepts acyclic S -> Bin1 -> Bin2 and keeps only S in readyPkgs
    let dm3 = DepModel(GlobalConfig())
    let srcS3 = ResolveItem()
    srcS3.fullName = "S"
    srcS3.requires.add("Bin1")
    dm3.packageDepMap["S"] = srcS3
    dm3.sourceCodePkgList.add("S")
    let bin1 = RequiresPackagesInfo(false, "/tmp/bin", "/tmp/bin/Bin1")
    bin1.requires.add("Bin2")
    let bin2 = RequiresPackagesInfo(false, "/tmp/bin", "/tmp/bin/Bin2")
    dm3.binaryPkgList["Bin1"] = bin1
    dm3.binaryPkgList["Bin2"] = bin2
    @Assert(topoSort(dm3))
    @Assert(dm3.readyPkgs.size, 1)
    @Assert(dm3.readyPkgs[0], "S")
}

@Test
func scanSemaphoreReleasedOnWorkerExceptionAndJoinsAllTasks(): Unit {
    let dm = DepModel(GlobalConfig())
    let sem = Semaphore(1)
    let tasks = ArrayList<Future<(Bool, Bool)>>()
    let secondRan = AtomicBool(false)

    for (i in 0..2) {
        sem.acquire()
        let idx = i
        tasks.add(spawn { =>
            try {
                if (idx == 0) {
                    throw Exception("simulated scan failure")
                }
                secondRan.store(true)
                return (true, false)
            } finally {
                sem.release()
            }
        })
    }

    let (ok, mockUsed) = dm.waitForPackageScanTasks(tasks)
    @Assert(!ok)
    @Assert(!mockUsed)
    @Assert(secondRan.load())

    // scanCjoInfo returns None cleanly when file does not exist instead of throwing
    @Assert(dm.scanCjoInfo("/tmp/nonexistent_cjpm_audit_file_12345.cjo", false).isNone())
}

@Test
func duplicateBinaryProvidersMergeInDeclaredOrderNotCompletionOrder(): Unit {
    let dm = DepModel(GlobalConfig())
    let pkgMap = HashMap<String, RequiresPackagesInfo>()
    let tasks = ArrayList<Future<?(String, RequiresPackagesInfo, ?(String, String))>>()

    // First declared provider finishes slower, second finishes immediately.
    tasks.add(spawn { =>
        sleep(Duration.millisecond * 40)
        let first = RequiresPackagesInfo(false, "/first", "/first/dup")
        first.libName = "dup"
        return Some(("dup", first, None<(String, String)>))
    })
    tasks.add(spawn { =>
        let second = RequiresPackagesInfo(false, "/second", "/second/dup")
        second.libName = "dup"
        return Some(("dup", second, Some(("dup", "dup"))))
    })

    @Assert(dm.mergeCjoScanTasks(tasks, pkgMap))
    @Assert(pkgMap.contains("dup"))
    @Assert(pkgMap["dup"].libPath, "/first/dup")
    @Assert(!dm.superPkgSubMap.contains("dup"))
}

@Test
func externalDependencyCacheFingerprintsPrebuiltBinariesAndFfiLibs(): Unit {
    let scratch = Directory.createTemp(getTempDirectory())
    try {
        let binDir = scratch.join("bindep")
        let ffiDir = scratch.join("ffi")
        Directory.create(binDir, recursive: true)
        Directory.create(ffiDir, recursive: true)

        let cjoFile = binDir.join("prebuilt.cjo")
        let archiveFile = binDir.join("libprebuilt.a")
        let ffiFile = ffiDir.join("libnative_helper.a")
        File.writeTo(cjoFile, "cjo-v1".toArray())
        File.writeTo(archiveFile, "arch-v1".toArray())
        File.writeTo(ffiFile, "ffil-v1".toArray())

        let config = BuildConfig()
        let binInfo = RequiresPackagesInfo(false, scratch.toString(), binDir.toString())
        binInfo.libName = "prebuilt"
        let binDeps = BinDeps()
        binDeps.packageRequires["prebuilt"] = binInfo
        binDeps.packageRequiresSort.add("prebuilt")
        config.binDepMap["app"] = binDeps
        config.requiresMap["app"] = HashSet<String>(["prebuilt"])
        config.globalConfig.cLibLinkMap["app"] = ArrayList<String>(["-L", ffiDir.toString(), "-lnative_helper"])

        let staticTask = CompileTask(
            id: TaskId.Compile("app", targetConfigName, false, false, Static, ""),
            targetDir: scratch.toString(),
            targetPath: scratch.toString(),
            packagePath: scratch.toString(),
            product: true,
            rootPkgName: "app",
            fullName: "app",
            filename: "app",
            outputType: Static,
            target: targetConfigName
        )
        let exeTask = CompileTask(
            id: TaskId.Compile("app", targetConfigName, false, false, Exe, ""),
            targetDir: scratch.toString(),
            targetPath: scratch.toString(),
            packagePath: scratch.toString(),
            product: true,
            rootPkgName: "app",
            fullName: "app",
            filename: "app",
            outputType: Exe,
            target: targetConfigName
        )

        let staticBefore = externalDependencyCacheOptions(staticTask, config)
        let exeBefore = externalDependencyCacheOptions(exeTask, config)

        // Mutate prebuilt archive with same length: exe fingerprint changes, static stays unchanged.
        File.writeTo(archiveFile, "arch-v2".toArray())
        let staticAfterArch = externalDependencyCacheOptions(staticTask, config)
        let exeAfterArch = externalDependencyCacheOptions(exeTask, config)
        @Assert(staticBefore == staticAfterArch)
        @Assert(exeBefore != exeAfterArch)

        // Mutate FFI archive with same length: exe fingerprint changes.
        File.writeTo(ffiFile, "ffil-v2".toArray())
        let exeAfterFfi = externalDependencyCacheOptions(exeTask, config)
        @Assert(exeAfterArch != exeAfterFfi)

        // Mutate CJO with same length: both static and exe fingerprints change.
        File.writeTo(cjoFile, "cjo-v2".toArray())
        let staticAfterCjo = externalDependencyCacheOptions(staticTask, config)
        let exeAfterCjo = externalDependencyCacheOptions(exeTask, config)
        @Assert(staticAfterArch != staticAfterCjo)
        @Assert(exeAfterFfi != exeAfterCjo)
    } finally {
        try { remove(scratch, recursive: true) } catch (_: Exception) {}
    }
}

@Test
func printSuperPkgWarnIsSafeUnderParallelWorkers(): Unit {
    let futures = ArrayList<Future<Unit>>()
    let prefix = "audit_race_pkg_${DateTime.now().toUnixTimeStamp().toNanoseconds()}"
    for (w in 0..8) {
        futures.add(spawn { =>
            for (k in 0..16) {
                printSuperPkgWarn("${prefix}.sub${k}")
            }
        })
    }
    for (f in futures) {
        f.get()
    }
    for (k in 0..16) {
        @Assert(FIXED_SUBPACKAGE.contains("${prefix}.sub${k}"))
    }
}

@Test
func parallelProfilingPreservesAllSourceSetMappings(): Unit {
    let scratch = Directory.createTemp(getTempDirectory())
    try {
        let count = 8
        let futures = ArrayList<Future<String>>()
        for (i in 0..count) {
            let idx = i
            futures.add(spawn { =>
                let task = CompileTask(
                    id: TaskId.Compile("mpmod", targetConfigName, false, false, Static, "./ss${idx}/product"),
                    targetDir: scratch.toString(),
                    targetPath: scratch.toString(),
                    packagePath: scratch.toString(),
                    product: true,
                    isMultiplatform: true,
                    sourceSetDir: "./ss${idx}/product",
                    sourceSetFeatures: HashSet<Feature>(),
                    rootPkgName: "mpmod",
                    fullName: "mpmod",
                    filename: "mpmod",
                    outputType: Static,
                    target: targetConfigName
                )
                return prepareSourceSetPerformPath(scratch.toString(), task)
            })
        }
        for (f in futures) {
            let _ = f.get()
        }

        let mappingFile = scratch.join("mpmod").join("mapping.json")
        @Assert(fileExists(mappingFile))
        let data = DataModel.fromJson(JsonValue.fromStr(String.fromUtf8(File.readFrom(mappingFile))))
        let seq = match (data) {
            case s: DataModelSeq => s
            case _ => throw Exception("expected DataModelSeq")
        }
        @Assert(seq.getItems().size, count)
    } finally {
        try { remove(scratch, recursive: true) } catch (_: Exception) {}
    }
}

@Test
func scanCjoCacheInvalidatesOnSameSecondReplacementAndTestModeToggle(): Unit {
    let scratch = Directory.createTemp(getTempDirectory())
    try {
        let pkgDir = scratch.join("demo")
        Directory.create(pkgDir, recursive: true)
        let cjoFile = pkgDir.join("demo.cjo")
        let cjoPath = cjoFile.toString()
        File.writeTo(cjoFile, "cjo-bytes-v1".toArray())

        let fileInfo = FileInfo(cjoPath)
        let ts = fileInfo.lastModificationTime.toUnixTimeStamp().toSeconds()
        let contentHash = hashArtifactFile(cjoFile).getOrThrow()
        let buildArgs = ["--scan-dependency", cjoPath]
        let buildOpts = buildArgs.iterator().map { it => "${it.size}:${it}" } |> collectString(delimiter: "")
        let validFingerprint = "${fileInfo.size}:${contentHash}:${buildOpts}"

        let dm = DepModel(GlobalConfig())

        // 1. Legacy cache entry (matching timestamp, empty fingerprint) must not be reused.
        let legacy = RequiresPackages()
        legacy.packageName = "demo"
        legacy.timeStamp = ts
        dm.binDepCacheMap.add(cjoPath, legacy)
        @Assert(dm.scanCjoInfo(cjoPath, false).isNone())

        // 2. Entry with matching content + build arguments hits cache for isTest=false.
        let cached = RequiresPackages()
        cached.packageName = "demo"
        cached.timeStamp = ts
        cached.sourceFingerprint = validFingerprint
        dm.binDepCacheMap.add(cjoPath, cached)
        let hit = dm.scanCjoInfo(cjoPath, false)
        @Assert(hit?.packageName, Some("demo"))

        // 3. Toggling isTest=true misses cache (does not reuse non-test entry).
        @Assert(dm.scanCjoInfo(cjoPath, true).isNone())

        // 4. Replacing bytes in-place (same size, same modification second) misses cache.
        File.writeTo(cjoFile, "cjo-bytes-v2".toArray())
        @Assert(dm.scanCjoInfo(cjoPath, false).isNone())
    } finally {
        try { remove(scratch, recursive: true) } catch (_: Exception) {}
    }
}

@Test
func missingArtifactHashRemovesStaleCacheEntry(): Unit {
    let scratch = Directory.createTemp(getTempDirectory())
    try {
        @Assert(verifyMissingArtifactHashInvalidatesStaleCache(scratch))
    } finally {
        try { remove(scratch, recursive: true) } catch (_: Exception) {}
    }
}

@Test
func dependencyFingerprintsPreserveTaskIdentityAcrossTraversalOrders(): Unit {
    let scratch = Directory.createTemp(getTempDirectory())
    try {
        @Assert(verifyDependencyFingerprints(scratch))
    } finally {
        remove(scratch, recursive: true)
    }
}

@Test
func nativeExeAndDynamicVerifyContentsAndRebuildOnCorruption(): Unit {
    let scratch = Directory.createTemp(getTempDirectory())
    try {
        @Assert(verifyNativeExeAndDynamicCheckContentsAndCorruptionRebuild(scratch))
    } finally {
        try { remove(scratch, recursive: true) } catch (_: Exception) {}
    }
}

@Test
func collectDepMapTargetVsModePriorityIsOrderIndependent(): Unit {
    func makeDep(req: String, target: Option<String>, depType: Option<String>): IndexDep {
        IndexDep("shared", req, target, depType, Static)
    }

    func resolveWith(deps: Array<IndexDep>): String {
        let engine = DepAnalysisEngine()
        engine.isDebug = true
        let idx = ArtifactIndex("", "root", "1.0.0", ArrayList<IndexDep>(deps), ArrayList<IndexDep>(),
            ArrayList<IndexDep>(), "", false, "1.0.0", 1)
        let verMap = HashMap<String, ArtifactIndex>()
        verMap["1.0.0"] = idx
        engine.indexMap["root"] = verMap
        let collected = engine.collectDepMap("root", "1.0.0")
        collected["shared"].require
    }

    let hostTarget = DepAnalysisEngine().target
    let base = makeDep("0.1.0", None, None)
    let modeOnly = makeDep("1.0.0", None, Some("debug"))
    let targetOnly = makeDep("2.0.0", Some(hostTarget), None)
    let targetAndMode = makeDep("3.0.0", Some(hostTarget), Some("debug"))

    // Target-only vs mode-only must produce the exact same winner regardless of order.
    @Assert(resolveWith([targetOnly, modeOnly]), "2.0.0")
    @Assert(resolveWith([modeOnly, targetOnly]), "2.0.0")
    @Assert(resolveWith([base, modeOnly, targetOnly]), "2.0.0")
    @Assert(resolveWith([targetAndMode, targetOnly, modeOnly, base]), "3.0.0")
    @Assert(resolveWith([base, modeOnly, targetOnly, targetAndMode]), "3.0.0")
}

@Test
func updateDepModuleDoesNotOverwriteFinalDepMapOnConflict(): Unit {
    let scratch = Directory.createTemp(getTempDirectory())
    let key = "dup_update_conflict_test"
    try {
        let depDirA = scratch.join("depA")
        let depDirB = scratch.join("depB")
        Directory.create(depDirA, recursive: true)
        Directory.create(depDirB, recursive: true)

        let first = DepInfo(depDirA.toString())
        UPDATE_ANALYSIS_ENGINE.addDepInfo(key, first)

        let conflicting = DepInfo(depDirB.toString())
        let reqs = HashMap<String, DepInfo>()
        reqs[key] = conflicting
        let ok = updateDepModule(reqs, scratch.toString(), "root", "dependencies")
        @Assert(!ok)
        // Original entry must remain intact (not overwritten by conflicting depDirB).
        @Assert(UPDATE_ANALYSIS_ENGINE.finalDepMap[key].sourceInfo.path, Some(depDirA.toString()))
    } finally {
        UPDATE_ANALYSIS_ENGINE.finalDepMap.remove(key)
        try { remove(scratch, recursive: true) } catch (_: Exception) {}
    }
}

@Test
func wasmCrossCompileRejectsArrayFormCompileTargetMacros(): Unit {
    let prevCross = crossCompileTarget
    try {
        crossCompileTarget = WASM_WASI_TARGET
        let dm = DepModel(GlobalConfig())
        let pkg = Package()
        pkg.name = "demo"
        pkg.path = "/tmp/demo"
        let tcfg = TargetConfig()
        tcfg.commonTargetInfo.someTargetMacros.add("demo.macros")
        let map = HashMap<String, TargetConfig>()
        map[WASM_WASI_TARGET] = tcfg
        @Assert(!dm.checkTargetMacros(map, pkg))
    } finally {
        crossCompileTarget = prevCross
    }
}

@Test
func workspaceExternalDepModuleCheckRegistersScriptOnce(): Unit {
    let prevCommon = COMMON_INFO
    let scratch = Directory.createTemp(getTempDirectory())
    try {
        COMMON_INFO = CommonInfo()
        COMMON_INFO.inWorkspace = true
        let gc = GlobalConfig()
        gc.modulePath = scratch.join("member").toString()
        gc.scriptDir = scratch.join("scripts").toString()
        gc.resolveType = RESOLVE_BUILD
        gc.isSkipScript = false
        let dm = DepModel(gc)

        let extDep = scratch.join("extdep")
        Directory.create(extDep, recursive: true)
        let toml = TomlInfo()
        toml.isPkgConfig = true
        toml.pkg.name = "extdep"
        toml.pkg.path = extDep.toString()
        toml.pkg.version = "1.0.0"
        toml.pkg.cjcVersion = "1.0.0"
        toml.pkg.outputType = Static
        // Stop cleanly in verifyModuleConfigPost right after script registration.
        toml.ffi.cLibs["stop_after_scripts"] = scratch.join("nonexistent_clib_dir").toString()
        let _ = dm.moduleCheck(extDep.toString(), toml)
        @Assert(gc.scriptList.size, 1)
    } finally {
        COMMON_INFO = prevCommon
        try { remove(scratch, recursive: true) } catch (_: Exception) {}
    }
}

@Test
func processDependencyModulePropagatesModelGitStackToPathDep(): Unit {
    let scratch = Directory.createTemp(getTempDirectory())
    try {
        let subDep = scratch.join("subdep")
        Directory.create(subDep.join("src"), recursive: true)
        File.writeTo(subDep.join("cjpm.toml"),
            "[package]\nname = \"subdep\"\nversion = \"1.0.0\"\ncjc-version = \"1.0.0\"\noutput-type = \"static\"\n".toArray())
        File.writeTo(subDep.join("src").join("a.cj"), "package subdep\npublic func x(): Int64 { 1 }\n".toArray())

        let gc = GlobalConfig()
        gc.isSkipScript = true
        gc.resolveType = RESOLVE_CHECK
        gc.gitStack.push(("https://example.com/parent.git", "0123456789abcdef0123456789abcdef01234567"))
        let dm = DepModel(gc)
        let reqs = HashMap<String, DepInfo>()
        reqs["subdep"] = DepInfo(subDep.toString())
        let _ = dm.processDependencyModule(reqs, scratch.toString(), "parent", false)
        @Assert(dm.depAnalysisEngine.finalDepMap.contains("subdep"))
        @Assert(dm.depAnalysisEngine.finalDepMap["subdep"].sourceInfo.pathDepInGit)
    } finally {
        try { remove(scratch, recursive: true) } catch (_: Exception) {}
    }
}

@Test
func scriptDepLinkUsesHostTargetNotRestoredCrossCompileTarget(): Unit {
    let prevCross = crossCompileTarget
    let scratch = Directory.createTemp(getTempDirectory())
    try {
        crossCompileTarget = WASM_WASI_TARGET
        File.writeTo(scratch.join("build.cj"), "import helper.*\nmain(): Int64 { 0 }\n".toArray())

        let buildConfig = BuildConfig()
        buildConfig.isCrossCompile = false
        buildConfig.globalConfig.targetDir = scratch.join("target").toString()
        let item = ResolveItem()
        item.fullName = "helper"
        item.rootPkgName = "helper"
        item.outputType = Dynamic
        buildConfig.packageList = PackageList([item])
        buildConfig.resolveItemMap["helper"] = item

        let linkArgs = getScriptDepLink(scratch.join("build.cj").toString(), buildConfig) ??
            throw Exception("Expected script link arguments")
        @Assert(buildConfig.requiresMap["build-script"].contains("helper"))
        @Assert(!linkArgs.iterator().any { arg => arg.contains(".wasm") })
    } finally {
        crossCompileTarget = prevCross
        remove(scratch, recursive: true)
    }
}

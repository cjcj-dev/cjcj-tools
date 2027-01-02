// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.env.getTempDirectory
import std.fs.*
import std.sync.AtomicBool
import std.unittest.*
import std.unittest.testmacro.*
import cjpm.config.*

@Test
func optLevelReplacesExistingOptimizationFlags(): Unit {
    let task = CompileTask(
        id: Compile("demo", "x86_64-unknown-linux-gnu", false, false, Static, ""),
        fullName: "demo",
        rootPkgName: "demo",
        outputType: Static,
        target: "x86_64-unknown-linux-gnu",
        compileOption: "-O -O2 --trimpath /src",
        overrideOption: "-Os -Woff all",
        optLevel: Some("1")
    )
    let args = appendCompilerOptions(task)
    @Assert(!args.contains("-O"))
    @Assert(!args.contains("-O2"))
    @Assert(!args.contains("-Os"))
    @Assert(args.contains("-O1"))
    @Assert(args.contains("--trimpath"))
    @Assert(args.contains("/src"))
    @Assert(args.contains("-Woff"))

    let unchanged = task.copy(optLevel: Some(None))
    let origArgs = appendCompilerOptions(unchanged)
    @Assert(origArgs.contains("-O"))
    @Assert(origArgs.contains("-O2"))
    @Assert(origArgs.contains("-Os"))
    @Assert(!origArgs.contains("-O1"))
}

@Test
func cliLinkOptionAndOverrideApplyOnlyToTargetTasks(): Unit {
    let before = crossCompileTarget
    try {
        crossCompileTarget = "x86_64-w64-mingw32"
        let item = ResolveItem()
        item.fullName = "app"
        item.rootPkgName = "app"
        item.outputType = Exe
        item.hasProdFiles = true
        item.isMacroPackage = false
        item.packagePath = CJMPSource(".", ".")
        item.linkOption = "manifest.o -lold"
        item.nativeLinkOption = "host_macro.o"

        let cfg = BuildConfig()
        cfg.isCrossCompile = true
        cfg.isCompilePipelineParallel = false
        cfg.globalConfig.nativeDir = "target/native"
        cfg.packageList = PackageList([item])
        cfg.cliOverrideLinkOption = Some("override.o")
        cfg.cliLinkOption = "-rpath $ORIGIN/../lib"
        cfg.cliOptLevel = Some("1")

        let targetTasks = createPackageCompileTasks(item, cfg, HashMap<String, HashMap<String, TaskId>>())
        @Assert(targetTasks.size, 1)
        @Assert(targetTasks[0].linkOption, "override.o -rpath $ORIGIN/../lib")
        @Assert(targetTasks[0].optLevel, Some("1"))

        // Empty override clears manifest link-option cleanly.
        cfg.cliOverrideLinkOption = Some("")
        cfg.cliLinkOption = ""
        let clearedTasks = createPackageCompileTasks(item, cfg, HashMap<String, HashMap<String, TaskId>>())
        @Assert(clearedTasks[0].linkOption, "")

        // Append-only --link-option keeps manifest link-option intact.
        cfg.cliOverrideLinkOption = None
        cfg.cliLinkOption = "extra.o"
        let appendedTasks = createPackageCompileTasks(item, cfg, HashMap<String, HashMap<String, TaskId>>())
        @Assert(appendedTasks[0].linkOption, "manifest.o -lold extra.o")

        // Host macro tasks during cross-compile keep nativeLinkOption untouched.
        let macroItem = ResolveItem()
        macroItem.fullName = "mac"
        macroItem.rootPkgName = "mac"
        macroItem.outputType = Dynamic
        macroItem.hasProdFiles = true
        macroItem.isMacroPackage = true
        macroItem.nativePlatform = true
        macroItem.targetPlatform = false
        macroItem.packagePath = CJMPSource(".", ".")
        macroItem.linkOption = "target_macro.o"
        macroItem.nativeLinkOption = "host_macro.o"
        cfg.packageList = PackageList([macroItem])
        cfg.cliOverrideLinkOption = Some("cross_only.o")
        cfg.cliLinkOption = "-lcross"
        let macroTasks = createPackageCompileTasks(macroItem, cfg, HashMap<String, HashMap<String, TaskId>>())
        @Assert(macroTasks.size, 1)
        @Assert(macroTasks[0].linkOption, "host_macro.o")

        // Native-build macro packages must also stay isolated from CLI link overrides.
        let nativeCfg = BuildConfig()
        nativeCfg.isCrossCompile = false
        nativeCfg.isCompilePipelineParallel = false
        nativeCfg.cliOverrideLinkOption = Some("app_only.o")
        nativeCfg.cliLinkOption = "-lapp_only"
        let nativeMacro = ResolveItem()
        nativeMacro.fullName = "native_mac"
        nativeMacro.rootPkgName = "native_mac"
        nativeMacro.outputType = Dynamic
        nativeMacro.hasProdFiles = true
        nativeMacro.isMacroPackage = true
        nativeMacro.targetPlatform = true
        nativeMacro.nativePlatform = false
        nativeMacro.packagePath = CJMPSource(".", ".")
        nativeMacro.linkOption = "native_macro.o"
        nativeCfg.packageList = PackageList([nativeMacro])
        let nativeMacroTasks = createPackageCompileTasks(nativeMacro, nativeCfg, HashMap<String, HashMap<String, TaskId>>())
        @Assert(nativeMacroTasks.size, 1)
        @Assert(nativeMacroTasks[0].linkOption, "native_macro.o")
    } finally {
        crossCompileTarget = before
    }
}

@Test
func splitLinkOptionTokensPreservesWindowsBackslashes(): Unit {
    let singleEscaped = splitLinkOptionTokens(#""C:\dir\nested.o" @"C:\build\inputs.rsp""#)
    @Assert(singleEscaped.toArray(), [#"C:\dir\nested.o"#, #"@C:\build\inputs.rsp"#])

    let doubleEscaped = splitLinkOptionTokens(#""C:\\dir\\nested.o" "path with \"quote\"\\end""#)
    @Assert(doubleEscaped.toArray(), [#"C:\dir\nested.o"#, #"path with "quote"\end"#])
}

@Test
func linkInputCacheHandlesTwoTokenScriptsDarwinRpathAndNestedRspParentDir(): Unit {
    let scratch = Directory.createTemp(getTempDirectory())
    try {
        let root = scratch.toString()
        let subDir = scratch.join("sub")
        Directory.create(subDir)
        let dynlist = scratch.join("dyn.list")
        let verscript = scratch.join("ver.map")
        let exported = scratch.join("darwin.exp")
        let nestedObj = scratch.join("nested.o")
        let parentRsp = subDir.join("parent.rsp")
        let childRsp = subDir.join("child.rsp")

        File.writeTo(dynlist, "{ sym_a; };".toArray())
        File.writeTo(verscript, "V1 { global: *; };".toArray())
        File.writeTo(exported, "_main\n".toArray())
        File.writeTo(nestedObj, "NESTED_V1".toArray())
        // child.rsp is relative to parent.rsp's directory (sub/), not workspace root.
        File.writeTo(childRsp, "\"${nestedObj.toString()}\"\n".toArray())
        File.writeTo(parentRsp, "@child.rsp\n".toArray())

        let linkOpt = "-rpath @executable_path/../lib -rpath @loader_path/../lib @rpath/libfoo.dylib " +
            "--dynamic-list dyn.list --version-script ver.map -exported_symbols_list darwin.exp @sub/parent.rsp"
        let before = linkInputCacheOptions(linkOpt, root, root)
        // Must NOT treat @executable_path, @loader_path, or @rpath as response files.
        for (entry in before) {
            @Assert(!entry.contains("executable_path"))
            @Assert(!entry.contains("loader_path"))
            @Assert(!entry.contains("rpath/libfoo.dylib"))
        }
        // Expect: dyn.list, ver.map, darwin.exp, sub/parent.rsp, child.rsp, nested.o (6 entries, none missing).
        @Assert(before.size, 6)
        for (entry in before) {
            @Assert(!entry.endsWith(":missing"))
        }

        // Editing each two-token script and nested object must change the corresponding fingerprint.
        File.writeTo(dynlist, "{ sym_b; };".toArray())
        let afterDyn = linkInputCacheOptions(linkOpt, root, root)
        @Assert(before[0] != afterDyn[0])

        File.writeTo(verscript, "V2 { global: *; };".toArray())
        let afterVer = linkInputCacheOptions(linkOpt, root, root)
        @Assert(afterDyn[1] != afterVer[1])

        File.writeTo(exported, "_other\n".toArray())
        let afterExp = linkInputCacheOptions(linkOpt, root, root)
        @Assert(afterVer[2] != afterExp[2])

        File.writeTo(nestedObj, "NESTED_V2".toArray())
        let afterNested = linkInputCacheOptions(linkOpt, root, root)
        @Assert(afterExp[5] != afterNested[5])
    } finally {
        remove(scratch, recursive: true)
    }
}

private func linkExecuted(scratch: Path, linkOption: String): Bool {
    let id = TaskId.Link("app", "", false, false, Exe, "")
    let options = TaskId.ReadCompilerOptions(id.toString())
    let task = CompileTask(id: id, fullName: "app", rootPkgName: "app", outputType: Exe,
        modulePath: scratch.toString(), linkOption: linkOption)
    let config = BuildConfig()
    config.globalConfig.rootPath = scratch.toString()
    let engine = IncrementalEngine(cacheLocation: scratch.join("cache.json"))
    registerReadCompilerOptionsTask(engine, task, config, [])
    // The scheduler can report Cached after executing a link with unchanged output.
    let ran = AtomicBool(false)
    let _ = engine.taskContext.createTask(id: id, dependencies: [options],
        comp: { => ran.store(true); CompilerOptions(1) }, cache: engine.cache)
    engine.askAll()
    if (engine.execute() == Fatal) { throw Exception("Link failed") }
    ran.load()
}

@Test
func equalLengthVersionScriptEditsRequireRelinking(): Unit {
    let scratch = Directory.createTemp(getTempDirectory())
    func link(): Bool { linkExecuted(scratch, "--version-script exports.map") }
    try {
        let script = scratch.join("exports.map")
        File.writeTo(script, "{ global: func00; test09; local: *; };".toArray())
        @Assert(link())
        @Assert(!link())
        File.writeTo(script, "{ global: func04; test00; local: *; };".toArray())
        @Assert(link())
        @Assert(!link())
    } finally {
        remove(scratch, recursive: true)
    }
}

@Test
func incompleteResponseFilesDisableLinkCacheUntilRepaired(): Unit {
    let scratch = Directory.createTemp(getTempDirectory())
    func link(): Bool { linkExecuted(scratch, "@parent.rsp") }
    try {
        File.writeTo(scratch.join("parent.rsp"), "@nested.rsp".toArray())
        let nested = scratch.join("nested.rsp")
        File.writeTo(nested, "input.o".toArray())
        @Assert(link())
        @Assert(!link())
        remove(nested)
        @Assert(link())
        @Assert(link())
        File.writeTo(nested, [0xffu8])
        @Assert(link())
        @Assert(link())
        File.writeTo(nested, "\"unclosed".toArray())
        @Assert(link())
        @Assert(link())
        File.writeTo(nested, "input.o".toArray())
        @Assert(link())
        @Assert(!link())
    } finally {
        remove(scratch, recursive: true)
    }
}

@Test
func appendLinkOptionSkipsObjSplitCompileTask(): Unit {
    let objTask = CompileTask(
        id: Compile("app", "x86_64-unknown-linux-gnu", false, false, Obj, ""),
        fullName: "app",
        rootPkgName: "app",
        outputType: Obj,
        linkOption: "shim.o"
    )
    @Assert(appendLinkOption(objTask).isEmpty())

    let exeTask = objTask.copy(
        id: Link("app", "x86_64-unknown-linux-gnu", false, false, Exe, ""),
        outputType: Exe
    )
    @Assert(appendLinkOption(exeTask).toArray(), ["--link-options", "shim.o"])
}

@Test
func linkInputCacheOptionsFingerprintsObjectsArchivesAndResponseFiles(): Unit {
    let scratch = Directory.createTemp(getTempDirectory())
    try {
        let root = scratch.toString()
        let shim = scratch.join("shim.o")
        let archive = scratch.join("libsup.a")
        let nested = scratch.join("nested.o")
        let dynlist = scratch.join("exports.dynlist")
        let rsp = scratch.join("inputs.rsp")
        let missing = scratch.join("later.o")

        File.writeTo(shim, "OBJ_V1_DATA".toArray())
        File.writeTo(archive, "ARCHIVE_V1".toArray())
        File.writeTo(nested, "NESTED_V1".toArray())
        File.writeTo(dynlist, "{ sym_a; };".toArray())
        // Include a self-reference to ensure response file cycle protection terminates.
        File.writeTo(rsp, "\"${nested.toString()}\"\n@${rsp.toString()}\n-lstdc++\n".toArray())

        let linkOpt = "shim.o libsup.a --dynamic-list=exports.dynlist @inputs.rsp later.o -lstdc++"
        let before = linkInputCacheOptions(linkOpt, root, root)
        @Assert(before.size, 6)
        @Assert(before[5].endsWith(":missing"))

        // Same-size content edit to shim.o must change the fingerprint.
        File.writeTo(shim, "OBJ_V2_DATA".toArray())
        let afterShim = linkInputCacheOptions(linkOpt, root, root)
        @Assert(before[0] != afterShim[0])
        @Assert(before[1], afterShim[1])

        // Edit to nested object referenced inside @inputs.rsp must change the fingerprint.
        File.writeTo(nested, "NESTED_V2".toArray())
        let afterNested = linkInputCacheOptions(linkOpt, root, root)
        @Assert(afterShim[4] != afterNested[4])

        // Edit to --dynamic-list script must change the fingerprint.
        File.writeTo(dynlist, "{ sym_b; };".toArray())
        let afterScript = linkInputCacheOptions(linkOpt, root, root)
        @Assert(afterNested[2] != afterScript[2])

        // Creating a previously missing .o file changes its fingerprint from missing.
        File.writeTo(missing, "LATER_V1".toArray())
        let afterCreate = linkInputCacheOptions(linkOpt, root, root)
        @Assert(!afterCreate[5].endsWith(":missing"))
    } finally {
        remove(scratch, recursive: true)
    }
}

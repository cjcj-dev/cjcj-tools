// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.env.*
import std.fs.*

import stdx.encoding.json.*
import stdx.serialization.serialization.*

import cjpm.config.*
import cjpm.util.*

func parseLauncherPrefix(raw: String): Array<String> {
    let parts = ArrayList<String>()
    for (entry in raw.trimAscii().split(";", removeEmpty: true)) {
        if (!entry.trimAscii().isEmpty()) {
            parts.add(entry)
        }
    }
    return parts.toArray()
}

// Resolve the argv prefix only at compile call sites. Spaces within a list entry
// are literal, so a Windows executable path can be passed without shell quoting.
func cjcCompileCommand(args: ArrayList<String>): (String, ArrayList<String>) {
    let wrapper = parseLauncherPrefix(getVariable("CJPM_CJC_WRAPPER") ?? "")
    let prefix = if (wrapper.isEmpty()) {
        parseLauncherPrefix(getVariable("CANGJIE_COMPILER_LAUNCHER") ?? "")
    } else {
        wrapper
    }
    if (prefix.isEmpty()) {
        return (compileTool(), args)
    }

    let wrappedArgs = ArrayList<String>()
    for (i in 1..prefix.size) {
        wrappedArgs.add(prefix[i])
    }
    wrappedArgs.add(state.cjcPath)
    wrappedArgs.add(all: args)
    return (prefix[0], wrappedArgs)
}

// Call cjc to compile.
func startBuild(buildConfig: BuildConfig, res: ModuleResolve): Bool {
    var flag: Bool = true
    try {
        flag = parallelBuild(res, buildConfig)
    } catch (e: Exception) {
        eprintln(e.toString())
        return false
    }

    if (!flag) {
        return false
    }

    return buildCodeCheck(buildConfig)
}

func addCompileCost(compilePerformanceTargetDir : String): Unit {
    sortCompileCost(compilePerformanceTargetDir)
    var SHOW_CACHEPath = Path(compilePerformanceTargetDir).join("time_cost.json").toString()
    var COMMAND_CACHEPath = Path(compilePerformanceTargetDir).join("package_command.json").toString()
    var CJPM_COMPILE_INFOPath = Path(compilePerformanceTargetDir).join("memory_cost.json").toString()
    createAndWriteFile(SHOW_CACHEPath, SHOW_CACHE.serialize().toJson().toJsonString())
    createAndWriteFile(COMMAND_CACHEPath, COMMAND_CACHE.serialize().toJson().toJsonString())
    createAndWriteFile(CJPM_COMPILE_INFOPath,CJPM_COMPILE_INFO.serialize().toJson().toJsonString())
}

func sortCompileCost(compilePerformancePath : String): Unit {
    var startMap = HashMap<String, Int64>()
    var endMap = HashMap<String, Int64>()
    var allPkgs = ArrayList<String>()
    for (k in SHOW_CACHE) {
        if (k.ph == "B") {
            allPkgs.add(k.name)
            startMap[k.name] = k.ts
        } else {
            endMap[k.name] = k.ts
        }
    }
    let pkgSize = allPkgs.size
    var threadTime = Array<Int64>(pkgSize, repeat: 0)
    var threadQueue = HashMap<String, Int64>()
    for (name in allPkgs) {
        for (i in 0..threadTime.size) {
            if (startMap[name] >= threadTime[i]) {
                threadQueue[name] = i
                threadTime[i] = endMap[name]
                break
            }
        }
    }

    for (cache in SHOW_CACHE) {
        cache.tid = threadQueue[cache.name]
    }

    var timeCache = HashMap<String, String>()
    for (k in allPkgs) {
        timeCache[k] = ((endMap[k] - startMap[k]) * Duration.millisecond).toString()
    }
    var timeCachePath = Path(compilePerformancePath).join("time-cache.json").toString()
    createAndWriteFile(timeCachePath, timeCache.serialize().toJson().toJsonString())

    return
}

func constructCjcInvocation(compileTask: CompileTask, buildConfig: BuildConfig): ArrayList<String> {
    let res: ArrayList<String> = ArrayList<String>()

    if (let Some(obj) <- compileTask.prevStageObj) {
        res.add(obj)
    } else {
        res.add(all: ["-p", compileTask.packagePath])
    }

    res.add(all: appendImportPaths(compileTask, buildConfig))
    res.add(all: appendCommandOptions(compileTask))
    if (compileTask.prevStageObj.isNone()) {
        if (let Some(pkg) <- buildConfig.resolveItemMap.get(compileTask.fullName)) {
            res.add(all: pkg.pluginArgs)
        }
    }
    if (compileTask.outputType != Obj) {
        res.add(all: getDepLinkCommand(compileTask, buildConfig))
    }

    res.add(all: appendCompilerOptions(compileTask))
    res.add(all: buildScriptTaskArgs(compileTask))
    return res
}

func isOptimizationOption(option: String): Bool {
    option == "-O" || option == "-O0" || option == "-O1" || option == "-O2" ||
    option == "-O3" || option == "-Os" || option == "-Oz"
}

// Shared by the actual invocation and its incremental input. Dependency paths
// are constructed separately after their producing tasks have completed.
func appendCompilerOptions(compileTask: CompileTask): ArrayList<String> {
    let compileArgs = ArrayList<String>()
    for (option in compileTask.customizedOption) {
        compileArgs.add(all: extractOptionByString(option))
    }
    compileArgs.add(all: extractOptionByString(compileTask.compileOption))
    compileArgs.add(all: extractOptionByString(compileTask.overrideOption))
    let res = ArrayList<String>()
    if (let Some(level) <- compileTask.optLevel) {
        for (arg in compileArgs) {
            if (!isOptimizationOption(arg)) {
                res.add(arg)
            }
        }
        res.add("-O${level}")
    } else {
        res.add(all: compileArgs)
    }
    res.add(all: appendLinkOption(compileTask))
    res.add(all: getTypeCommand(compileTask))
    appendWasmJsAssetArgs(res, compileTask.wasmJsAssets)
    return res
}

func appendImportPaths(compileTask: CompileTask, buildConfig: BuildConfig): ArrayList<String> {
    let res = ArrayList<String>()

    // When user wants to use multiplatform dependency without writing a multiplatform project
    // we must give user access to all desirable source set scopes
    let features = if (compileTask.isMultiplatform) {
        compileTask.featureMapping.addFeature(compileTask.sourceSetFeatures).collect()
    } else { compileTask.allEnabledFeatures }

    let importPaths = if (isWasmTarget(compileTask.target)) {
        wasmGuestImportPaths(compileTask.targetDir, buildConfig.globalConfig.nativeDir,
            buildConfig.resolveItemMap.values(), buildConfig.binDepMap, buildConfig.crossBinDepMap)
    } else if (!buildConfig.isCrossCompile || !isWasmCrossCompile()) {
        buildConfig.globalConfig.cjPathList
    } else {
        let paths = ArrayList<String>([compileTask.targetDir])
        paths.add(all: getPackageRequires(buildConfig.binDepMap))
        paths
    }
    for (p in importPaths) {
        if (directoryExists(p)) {
            res.add("--import-path=${p}")
        }
    }

    let dependencies = getDepSet(compileTask, buildConfig)
    let bestFitFeatures = buildConfig.packageList.bestFitFeatures(features)
    let CJMPPathSet = HashSet<String>()
    for (depName in dependencies) {
        if (let Some(suffix) <- bestFitFeatures.get(depName)) {
            let depRootName: String = getRootPkgName(depName)
            let libPath = Path(compileTask.targetDir).join(swapOrgName(depRootName)).join(suffix).toString()
            CJMPPathSet.add(libPath)
        }
    }
    res.add(all: CJMPPathSet |> map { p => "--import-path=${p}"} |> collectArray)
    return res
}

func appendCommandOptions(compileTask: CompileTask): ArrayList<String> {
    let res = ArrayList<String>()
    if (state.isExperimental ||
        ((compileTask.outputType == Obj || compileTask.prevStageObj.isSome()) && state.objOutputRequiresExperimental)) {
        res.add("--experimental")
    }
    if (compileTask.isCrossCompile) {
        res.add("--target=${compileTask.target}")
    }
    if (compileTask.wasmThreads && isWasmTarget(compileTask.target) && !isWasmComponentTarget(compileTask.target)) {
        res.add("--wasm-threads")
    }
    let flags = compilerFlagsForTarget(compileTask.compilerFlags, compileTask.target).iterator()
    // Only an executable or dynamic library is wrapped in a component.
    let wrapComponent = compileTask.outputType == Exe || compileTask.outputType == Dynamic
    while (let Some(flag) <- flags.next()) {
        if (!wrapComponent && isWasmComponentOption(flag)) {
            if (!flag.contains("=")) { flags.next() }
            continue
        }
        res.add(flag)
    }
    if (compileTask.isDebug) {
        res.add("-g")
    }
    if (compileTask.isCov) {
        res.add("--coverage")
    }
    if (compileTask.mockSupported) {
        res.add("--mock=on")
    }
    // The compiler reaches non-public std declarations, e.g. when it expands `quote`, so none may be pruned.
    if (compileTask.outputType != Chir && !compileTask.hasSubPkgs && !compileTask.requiredForTests &&
        compileTask.rootPkgName != "std") {
        res.add("--no-sub-pkg")
    }
    res.add("--output-dir=${compileTask.targetPath}")
    res
}

func appendLinkOption(compileTask: CompileTask): ArrayList<String> {
    if (compileTask.linkOption.isEmpty()) {
        return ArrayList<String>()
    }
    if (compileTask.outputType == Obj || (compileTask.outputType == Static && !compileTask.requiredForTests)) {
        return ArrayList<String>()
    }
    return ArrayList<String>(["--link-options", compileTask.linkOption])
}

func getDepLinkCommand(compileTask: CompileTask, buildConfig: BuildConfig): ArrayList<String> {
    let res = ArrayList<String>()

    // Link strategy is resolved in lto_combine_mode.cj (see CompileTaskLinkStrategy).
    match (resolveCompileTaskLinkStrategy(compileTask)) {
        case ModuleCombineLink =>
            res.add(all: getBuildArgs(compileTask, buildConfig))
            res.add(all: getForcedLibArgs(compileTask, buildConfig))
        case ProjectCombineLink =>
            res.add(all: getLtoCombineBuildArgs(compileTask, buildConfig))
        case StandardLink =>
            res.add(all: getBuildArgs(compileTask, buildConfig))
        case NoLink => ()
    }

    return res
}

func getOutput(compileTask: CompileTask): Option<String> {
    match (compileTask.outputType) {
        case Static =>
            if (compileTask.combineFlags.isLto && !isIosLtoCombineLinkTask(compileTask)) {
                makeLtoName(compileTask.filename)
            } else {
                makeCangjieStaticlibName(compileTask.filename)
            }
        case Dynamic => makeTargetDylibName(compileTask.filename, compileTask.target)
        case Exe => makeTargetExeName(compileTask.filename, compileTask.target)
        case Obj => compileTask.objectFileName
        case _ => None
    }
}

func getTypeCommand(compileTask: CompileTask): ArrayList<String> {
    let res = ArrayList<String>()
    if (compileTask.shouldProfileCompilation) {
        res.add("--profile-compile-time")
        res.add("--profile-compile-memory")
    }

    if (compileTask.exportForTests) {
        res.add("--export-for-test")
    }

    for ((chirpath, commonCjo) in compileTask.prevStageArtifacts) {
        res.add("--common-part-chir=${chirpath}")
        res.add("--common-part-cjo=${commonCjo}")
    }

    if (compileTask.isMacro) {
        assertion { compileTask.outputType == Exe || compileTask.outputType == Dynamic }
        // There's an edgecase, when package with `macro package` header
        // Does reexport of other macro package but is being compiled as executable
        if (compileTask.outputType == Dynamic) {
            res.add("--compile-macro")
            return res
        }
    }

    appendLtoCompileArgs(res, compileTask)

    res.add("--output-type=${compileTask.outputType.asCompilerArg}")

    if (let Some(v) <- compileTask.compileTargetOutput) {
        res.add("--compile-target=${v.asCompilerArg}")
    }

    if (let Some(output) <- getOutput(compileTask)) {
        res.add("-o=${output}")
    }

    res.add(all: compileTask.supressed)
    return res
}

// A host macro stays on the host even during a cross build. An empty selected table
// is authoritative: libraries for the other platform cannot be used as a fallback.
func selectBinDepMap(isCrossCompile: Bool, host: HashMap<String, BinDeps>,
    target: HashMap<String, BinDeps>): HashMap<String, BinDeps> {
    if (isCrossCompile) { target } else { host }
}

func selectBinDepMap(compileTask: CompileTask, buildConfig: BuildConfig): HashMap<String, BinDeps> {
    selectBinDepMap(compileTask.isCrossCompile, buildConfig.binDepMap, buildConfig.crossBinDepMap)
}

func getBuildArgs(compileTask: CompileTask, buildConfig: BuildConfig): ArrayList<String> {
    let res = ArrayList<String>()
    // Record dependent root packages
    let cLibNameList = ArrayList<String>([compileTask.rootPkgName])

    // Record dependent package names
    let linkSort: HashSet<String> = getDepSet(compileTask, buildConfig)

    let allOptions = ArrayList<String>()
    let libPathSet = HashSet<String>()
    let stdDeps = StdDeps()

    let isLinkTask = match (compileTask.id) {
        case Link(_, _, _, _, _, _) => true
        case _ => false
    }

    let addStdDeps = { depName =>
        if (!isLinkTask) {
            return
        }
        if (let Some(resolveItem) <- buildConfig.resolveItemMap.get(depName)) {
            stdDeps.add(all: resolveItem.stdRequires)
        } else {
            eprintln(tr("Error: cannot find ResolveItem of ${depName}", "错误：找不到 ${depName} 的 ResolveItem"))
        }
    }

    addStdDeps(compileTask.fullName)
    for (index in (buildConfig.packageList.all.size - 1)..=0 : -1) {
        let depName = buildConfig.packageList.all[index]
        if (!linkSort.contains(depName)) {
            continue
        }

        let depRootName: String = getRootPkgName(depName)
        cLibNameList.add(depRootName, at: 0)
        if (buildConfig.packageList.isMacro(depName) || buildConfig.packageList.isTest(depName)) {
            continue
        }
        addStdDeps(depName)
        let libPath: String = if (let Some(suffix) <- buildConfig.packageList.productSuffixes.get(depName)) {
            Path(compileTask.targetDir).join(swapOrgName(depRootName)).join(suffix).toString()
        } else {
            Path(compileTask.targetDir).join(swapOrgName(depRootName)).toString()
        }

        let linkArray: ArrayList<String> = linkPackage(depName, libPath, compileTask)
        if (linkArray.size <= 1) {
            allOptions.add(all: linkArray)
            continue
        }
        if (libPathSet.contains(libPath)) {
            allOptions.add(linkArray[linkArray.size - 1])
        } else {
            allOptions.add(all: linkArray)
            libPathSet.add(libPath)
        }
    }

    let (libPathOptions, binStdDeps) = getLinkOptionForBindep(selectBinDepMap(compileTask, buildConfig),
        linkSort, compileTask)
    allOptions.add(all: libPathOptions)
    res.add(all: wrapLinkAsNeeded(allOptions, compileTask.target))
    if (!isIosModuleLtoCombineRootCompileTask(compileTask)) {
        res.add(all: getMinimizedCLibLinkStr(getCLibLinkMap(compileTask, buildConfig), cLibNameList))
    }

    if (isLinkTask) {
        stdDeps.add(all: binStdDeps)
        res.add(all: topoSort(stdDeps).iterator().map { std: String => "-lcangjie-std-${std.removePrefix("std.")}" } |> collectArray)
    }

    res
}

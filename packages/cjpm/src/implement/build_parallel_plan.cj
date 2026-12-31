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
        let isSecondaryGuest = guestTarget.isSome() && (!buildConfig.isCrossCompile || target != crossCompileTarget)
        let targetDir = if (host) {
            buildConfig.globalConfig.nativeDir
        } else if (isSecondaryGuest) {
            profileDirectory(Path(buildConfig.globalConfig.originDir).join(target), isDebug, mockSupported)
        } else { buildConfig.globalConfig.targetDir }
        let isWasm = isWasmTarget(target)
        let targetProducts = productTasks.get(target) ?? HashMap<String, TaskId>()
        productTasks.add(target, targetProducts)
        let hostProducts = productTasks.get(targetConfigName) ?? HashMap<String, TaskId>()

        let useNativeConfig = isNativeForCross || (host && buildConfig.isCrossCompile)
        let compileOption = if (useNativeConfig) {
            r.nativeCompileOption
        } else if (r.hasTargetOptions && let Some(guest) <- guestTarget) {
            r.targetCompileOptions.get(guest) ?? r.baseCompileOption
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
                    compilerFlagsForTarget(buildConfig.compilerFlags, target, secondaryGuest: isSecondaryGuest)
                },
                isPluginOutput: pluginOutput,
                modulePath: r.modulePath,
                packageVersion: r.version
            )

            let compileTasks = ArrayList<CompileTask>([task])

            if (isSplittable) {
                let taskId = TaskId.Link(fullName, target, isDebug, mockSupported, outputType, sourceSetDir)
                let prevStageObj = Path(task.targetPath).join(task.objectFileName).toString()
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

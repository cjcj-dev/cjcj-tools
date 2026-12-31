// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.fs.*

import cjpm.config.*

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

    prop objectFileName: String {
        get() { "${swapOrgName(filename)}.o" }
    }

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

private func makeLogFileName(fullName: String, target: String, sourceSetDir: String, suffix: String): String {
    "${swapOrgName(fullName)}.${target}.${sourceSetDir}${suffix}".replace("/", "#").replace("\\", "#")
}

func getLogFile(dir: String, taskId: TaskId): (String, String) {
    let (fullName, target, sourceSetDir, suffix) = match (taskId) {
        case Compile(f, t, _, _, _, s) => (f, t, s, "")
        case Link(f, t, _, _, _, s) => (f, t, s, ".link")
        case Monitor(f, t, _, _, s) => (f, t, s, ".monitor")
        case _ => throw Exception("Unsupported TaskId variant for log file: ${taskId}")
    }
    let logFileName = makeLogFileName(fullName, target, sourceSetDir, suffix)
    (Path(dir).join("${logFileName}.outlog").toString(), Path(dir).join("${logFileName}.errlog").toString())
}

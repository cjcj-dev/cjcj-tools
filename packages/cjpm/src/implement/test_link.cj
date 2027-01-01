// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.fs.*
import cjpm.config.*
import cjpm.util.PackageFqName

func appendLinkOption(option: String): Array<String> {
    if (!option.isEmpty()) {
        return ["--link-options", option]
    }
    return []
}

// A test binary links for one platform, just like a regular compile task.
func appendBinOptionForTest(binDeps: HashMap<String, BinDeps>, requires: HashSet<String>,
    isLto: Bool): ArrayList<String> {
    let binOptions = ArrayList<String>()
    for ((_, eachModuleDepMap) in binDeps) {
        for (depName in eachModuleDepMap.packageRequiresSort) {
            if (!requires.contains(depName)) {
                continue
            }
            let info = eachModuleDepMap.packageRequires[depName]
            if (info.isMacroPackage) {
                continue
            }
            binOptions.add(all: linkPackage(info.libName, info.libPath, isLto), at: 0)
        }
    }
    return binOptions
}

func getTestLinkMap(testConfig: TestConfig, res: ModuleResolve,
    packages: Collection<PkgDescTest>): HashMap<PackageFqName, Array<String>> {
    let linkMap = HashMap<PackageFqName, Array<String>>()
    for (pkg in packages) {
        linkMap[pkg.fqname] = getLinkList(res, pkg.fqname.value, pkg.dependencies, testConfig).toArray()
    }
    linkMap
}

func getLinkList(res: ModuleResolve, fullName: String, requires: HashSet<String>,
    testConfig: TestConfig): ArrayList<String> {
    let cLibNameList = HashSet<String>()
    let ownOptions = ArrayList<String>()

    let binDeps = selectBinDepMap(testConfig.isCrossCompile, res.binDeps, res.crossBinDeps)
    let pkgOptions = appendBinOptionForTest(binDeps, requires, testConfig.isLto)

    for (r in res.resolves) {
        if (!requires.contains(r.fullName) && r.fullName != fullName) {
            continue
        }
        if (r.isMacroPackage) {
            continue
        }
        cLibNameList.add(r.rootPkgName)
        if (r.fullName == fullName) {
            ownOptions.add(all: getTestConditionOption(testConfig.customizedOption, r.customizedOption))
            if (!r.compileOption.isEmpty()) {
                ownOptions.add(all: extractOptionByString(r.compileOption))
            }
            if (!testConfig.globalConfig.overrideCompileOption.isEmpty()) {
                ownOptions.add(all: extractOptionByString(testConfig.globalConfig.overrideCompileOption))
            }
            ownOptions.add(all: extractOptionByString(testConfig.profile.compileOption))
            ownOptions.add(all: appendLinkOption(r.linkOption))
            let modulePath = getCanonicalPath(r.modulePath)
            ownOptions.add(all: buildScriptRegistry.compileArgs(modulePath))
            ownOptions.add(all: buildScriptRegistry.linkArgs(modulePath, getCompileTarget()))
            if (testConfig.isCrossCompile && isWasmJsTarget(crossCompileTarget)) {
                appendWasmJsAssetArgs(ownOptions, r.wasmJsAssets)
            }
            break
        }
        if (r.isPureTestPkg()) {
            continue
        }
        let libPath = Path(testConfig.globalConfig.targetDir).join(swapOrgName(r.rootPkgName)).toString()
        pkgOptions.add(all: linkPackage(r.fullName, libPath, testConfig.isLto), at: 0)
    }

    let validCommand = wrapLinkAsNeeded(pkgOptions, getCompileTarget())
    validCommand.add(all: ownOptions)
    for (k in cLibNameList) {
        if (let Some(options) <- testConfig.globalConfig.cLibLinkMap.get(k)) {
            validCommand.add(all: options)
        }
    }

    let reduced = ArrayList<String>()

    // Keep the first occurrence of each library directory and preserve argument order.
    let libPathSet = HashSet<String>()
    let args = validCommand.iterator()
    while (let Some(arg) <- args.next()) {
        if (arg != "-L") {
            reduced.add(arg)
            continue
        }
        let path = args.next() ?? throw IllegalArgumentException("Missing directory after -L")
        if (libPathSet.add(path)) {
            reduced.add(arg)
            reduced.add(path)
        }
    }
    if (let Some(pkg) <- testConfig.packageDepMap.get(fullName)) {
        reduced.add(all: pkg.pluginArgs)
    }
    return reduced
}

func getTestConditionOption(cmdOption: HashSet<String>, conditionMap: HashMap<String, String>): Array<String> {
    cmdOption.iterator()
        .filterMap { k: String => conditionMap.get(k) }
        .flatMap { k: String => extractOptionByString(k).iterator() }|>
        collectArray
}

// Dependency analysis
func getDependencyMap(res: ModuleResolve, testConfig: TestConfig): HashMap<String, HashSet<String>> {
    let requiresMap = HashMap<String, HashSet<String>>()
    for (r in res.resolves) {
        requiresMap[r.fullName] = r.requires
    }
    addBinaryDependencies(requiresMap, res.binDeps)
    addBinaryDependencies(requiresMap, res.crossBinDeps)

    let dependencyMap = HashMap<String, HashSet<String>>()
    for (r in res.resolves where !r.requires.isEmpty()) {
        dependencyMap[r.fullName] = getDepSet(r.fullName, requiresMap, testConfig.superPkgSubMap)
    }
    return dependencyMap
}

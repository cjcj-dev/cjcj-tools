// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.sync.*
import std.env.*
import std.fs.*

import cjpm.config.*
import cjpm.util.*

public let FIXED_SUBPACKAGE = HashSet<String>()
private let FIXED_SUBPACKAGE_MUTEX = Mutex()

func getForcedLibArgs(compileTask: CompileTask, buildConfig: BuildConfig): ArrayList<String> {
    let res = ArrayList<String>()
    let cLibNameList = ArrayList<String>([compileTask.rootPkgName]) // Record dependent root packages
    let linkSort: HashSet<String> = getDepSet(compileTask, buildConfig) // Record dependent package names

    let allOptions = ArrayList<String>()
    let libPathSet = HashSet<String>()
    let binDepSet = HashSet<String>()
    let forcedLibSet: HashSet<String> = HashSet<String>(compileTask.subPkgSet)
    for (forcedLib in compileTask.subPkgSet) {
        forcedLibSet.add(all: getDepSet(forcedLib, buildConfig))
    }
    for (depName in forcedLibSet where !linkSort.contains(depName)) {
        let depRootName = getRootPkgName(depName)
        if (buildConfig.superPkgMap.contains(compileTask.fullName) &&
            buildConfig.superPkgMap.contains(depRootName) && compileTask.fullName != depRootName) {
            // combined libs have been connected already
            // sub-packages of combined libs will not be forced-linked
            continue
        }

        if (buildConfig.packageList.isMacro(depName) || buildConfig.packageList.isTest(depName)) {
            continue
        }
        let libPath = Path(compileTask.targetDir).join(depRootName).toString()
        let linkArray: ArrayList<String> = forcedLinkPackage(depName, libPath, compileTask)
        if (linkArray.size <= 1 || libPathSet.add(libPath)) {
            allOptions.add(all: linkArray)
        } else {
            allOptions.add(linkArray[linkArray.size - 1])
        }
        binDepSet.add(all: getDepSet(depName, buildConfig))
    }

    // If a binary artifact is depended by the main package directly or indirectly, it will be collected by `getBuildArgs`.
    // But if it's also depended by a child package which is not depended by the main package directly or indirectly,
    // it will be added into `binDepSet`.
    // So we should remove it from `binDepSet` because we only need link it once.
    binDepSet.remove(all: linkSort)
    if (isIosModuleLtoCombineRootCompileTask(compileTask)) {
        allOptions.add(all: appendOptionForBindep(selectBinDepMap(compileTask, buildConfig), binDepSet, compileTask),
            at: 0)
        addForcedLibArgs(res, allOptions, compileTask.target)
        return res
    }
    allOptions.add(all: getForcedBinDep(compileTask, buildConfig, binDepSet))
    appendForcedCLibLinkOptions(allOptions, compileTask, buildConfig, cLibNameList)
    addForcedLibArgs(res, allOptions, compileTask.target)
    if (let Some(stdLinks) <- addStdLibsLink(compileTask.target)) {
        res.add(all: stdLinks)
    } else {
        println(tr("Warning: cannot find std dynamic libraries for target '${compileTask.target}' " +
            "from $CANGJIE_HOME/runtime/lib while compiling combined package ${compileTask.fullName}, " +
            "output may be invalid if sub packages import std libraries",
            "警告：编译合并包 ${compileTask.fullName} 时，在 $CANGJIE_HOME/runtime/lib 中找不到目标平台 '${compileTask.target}' 的 std 动态库；如果子包导入了 std 库，输出可能无效"))
    }

    return res
}

func getForcedBinDep(compileTask: CompileTask, buildConfig: BuildConfig, binDepSet: HashSet<String>): ArrayList<String> {
    let compileTarget = getCompileTarget()

    if (compileTarget.contains("darwin") || compileTarget.contains("apple")) {
        return getForcedBinDepForMac(compileTask, buildConfig, binDepSet)
    } else {
        return getForcedBinDepForLinuxOrWin(compileTask, buildConfig, binDepSet)
    }
}

func getForcedBinDepForLinuxOrWin(compileTask: CompileTask, buildConfig: BuildConfig,
    binDepSet: HashSet<String>): ArrayList<String> {
    return appendOptionForBindep(selectBinDepMap(compileTask, buildConfig), binDepSet, compileTask)
}

func getForcedBinDepForMac(compileTask: CompileTask, buildConfig: BuildConfig, binDepSet: HashSet<String>): ArrayList<String> {
    return getForcedBinDepPath(selectBinDepMap(compileTask, buildConfig), binDepSet, compileTask)
}

func getForcedBinDepPath(binDepMap: HashMap<String, BinDeps>, binDepSet: HashSet<String>,
    compileTask: CompileTask): ArrayList<String> {
    let libPathSet = ArrayList<String>()
    for ((_, eachModuleDepMap) in binDepMap) {
        for (index in (eachModuleDepMap.packageRequiresSort.size - 1)..=0 : -1) {
            let depName = eachModuleDepMap.packageRequiresSort[index]
            if (!binDepSet.contains(depName)) {
                continue
            }
            let info = eachModuleDepMap.packageRequires[depName]
            if (info.isMacroPackage) {
                continue
            }
            let linkArray: ArrayList<String> = forcedLinkPackage(info.libName, info.libPath, compileTask)
            libPathSet.add(all: linkArray)
        }
    }
    return libPathSet
}

func addForcedLibArgs(res: ArrayList<String>, allOptions: ArrayList<String>, compileTarget: String): Unit {
    if (compileTarget.contains("darwin") || compileTarget.contains("apple")) {
        let pathSet = HashSet<String>()
        let linkArr = ArrayList<String>()
        let optionsNameSet = HashSet<String>()
        let options = allOptions.iterator()
        while (let Some(option) <- options.next()) {
            if (option != "-L") {
                res.add("--link-options=-force_load ${option}")
                continue
            }
            let path = options.next() ?? throw IllegalStateException("Missing library search path")
            let name = options.next() ?? throw IllegalStateException("Missing library name")
            if (pathSet.add(path)) { linkArr.add(option); linkArr.add(path) }
            if (optionsNameSet.add(name)) { linkArr.add(name) }
        }
        res.add(all: linkArr)
    } else {
        if (!allOptions.isEmpty()) {
            res.add("--link-options=--whole-archive")
            res.add(all: allOptions)
            res.add("--link-options=--no-whole-archive")
        }
    }
}

// find dependent package names of a package if we need to know if it's combined
public func getDepSet(compileTask: CompileTask, buildConfig: BuildConfig): HashSet<String> {
    let superPkgMap: ?HashMap<String, SuperPackageConfig> =
        if (compileTask.combineFlags.isCombined) { buildConfig.superPkgMap } else { None }
    getDepSet(compileTask.fullName, buildConfig.requiresMap, buildConfig.superPkgSubMap,
        isForMacroRequire: buildConfig.packageList.isMacro(compileTask.fullName), superPkgMap: superPkgMap)
}

// find dependet package names of a package when we don't need to know if it's combined
public func getDepSet(fullName: String, buildConfig: BuildConfig): HashSet<String> {
    getDepSet(fullName, buildConfig.requiresMap, buildConfig.superPkgSubMap, isForMacroRequire: buildConfig.packageList.isMacro(fullName))
}

public func getDepSet(fullName: String, requiresMap: HashMap<String, HashSet<String>>,
    superPkgSubMap: HashMap<String, String>, isForMacroRequire!: Bool = false, superPkgMap!: ?HashMap<String, SuperPackageConfig> = None): HashSet<String> {
    let linkPkgs = HashSet<String>()
    let queue = ArrayDeque<String>()
    queue.addLast(fullName)
    let currentRoot = getRootPkgName(fullName)
    while (let Some(cur) <- queue.removeFirst()) {
        let dependencies = requiresMap.get(cur) ?? continue
        for (k in dependencies) {
            var finalPkg = k

            // for bin-dependencies, if lib of sub pkg does not exist,
            // but lib of its root exists, use root lib instead
            if (!isForMacroRequire && superPkgSubMap.contains(k)) {
                printSuperPkgWarn(k)
                finalPkg = superPkgSubMap[k]
            }

            // for sub packages in other combined module,
            // if current module is combined, use root lib instead
            if (let Some(combined) <- superPkgMap) {
                let finalRoot = getRootPkgName(k)
                if (finalRoot != currentRoot && combined.contains(finalRoot)) {
                    linkPkgs.add(finalRoot)
                    continue
                }
            }

            if (linkPkgs.add(finalPkg)) {
                queue.addLast(finalPkg)
            }
        }
    }
    return linkPkgs
}

public func printSuperPkgWarn(subPkgName: String): Unit {
    let shouldWarn = synchronized(FIXED_SUBPACKAGE_MUTEX) {
        FIXED_SUBPACKAGE.add(subPkgName)
    }
    if (shouldWarn) {
        let library = "lib${getRootPkgName(subPkgName)}${DYLIB_POSTFIX}"
        eprintln(tr("Warning: binary package '${subPkgName}' may be combined by " +
            "'${library}', cjpm will use combined package instead",
            "警告：二进制包 '${subPkgName}' 可能已合并到 '${library}'，cjpm 将改用合并后的包"))
    }
}

func addStdLibsLink(compileTarget: String): ?ArrayList<String> {
    let isTargetLinux = compileTarget.contains("linux")
    let cjHome = getVariable("CANGJIE_HOME") ?? return None
    let runtimePath = Path(cjHome).join("runtime").join("lib").toString()
    if (directoryExists(runtimePath)) {
        let (platform, framework) = getTargetKeywords(compileTarget)

        // get directory of std dylib
        let runtimeDirList = getDirectoryList(runtimePath)
        var runtimeLibPath = ""
        for (dirInfo in runtimeDirList) {
            if (checkRuntimeLibDir(dirInfo.name, platform, framework)) {
                runtimeLibPath = dirInfo.path.toString()
                break
            }
        }
        if (runtimeLibPath.isEmpty()) {
            return None
        }

        // get dylibs
        let libSet = HashSet<String>()
        for (fileInfo in getFileList(runtimeLibPath)) {
            libSet.add(fileInfo.name)
        }

        // add links
        if (!libSet.isEmpty()) {
            let res = ArrayList<String>()
            if (isTargetLinux) {
                res.add("--link-options=--as-needed")
            }
            for (lib in libSet) {
                res.add("-l:${lib}")
            }
            if (isTargetLinux) {
                res.add("--link-options=--no-as-needed")
            }
            return res
        }
    }
    return None
}

func getTargetKeywords(compileTarget: String): (String, String) {
    var platform = "unknown"
    var framework = "unknown"

    // check platform
    if (compileTarget.contains("darwin")) {
        platform = "darwin"
    } else if (compileTarget.contains("ohos")) {
        platform = "ohos"
    } else if (compileTarget.contains("android")) {
        platform = "android"
    } else if (compileTarget.contains("linux")) {
        platform = "linux"
    } else if (compileTarget.contains("windows") || compileTarget.contains("w64")) {
        platform = "windows"
    }

    // check framework
    if (compileTarget.contains("aarch64") || compileTarget.contains("arm64")) {
        framework = "aarch64"
    } else if (compileTarget.contains("x86")) {
        framework = "x86"
    }

    return (platform, framework)
}

func checkRuntimeLibDir(dirName: String, platform: String, framework: String): Bool {
    if (platform == "linux" && (dirName.contains("ohos") || dirName.contains("android"))) {
        return false
    }
    return dirName.contains(platform) && dirName.contains(framework)
}

func topoSort(stdDeps: StdDeps): ArrayList<String> {
    let adjacencyMap = HashMap<String, ArrayList<String>>()
    let inDegreeMap = HashMap<String, Int>()
    let handled = HashSet<String>()
    for (depMap in stdDeps) {
        for ((currentNode, depNodes) in depMap where !handled.contains(currentNode)) {
            handled.add(currentNode)
            depNodes.iterator().forEach { depNode =>
                inDegreeMap.addIfAbsent(depNode, 0)
                adjacencyMap.addIfAbsent(depNode, ArrayList<String>())
                adjacencyMap[depNode].add(currentNode)
            }
            inDegreeMap.addIfAbsent(currentNode, 0)
            inDegreeMap[currentNode] += depNodes.size
        }
    }

    let queue = ArrayDeque<String>()
    for ((node, inDegree) in inDegreeMap where inDegree == 0) {
        queue.addLast(node)
    }

    let topoResult = ArrayList<String>()
    while (let Some(current) <- queue.removeFirst()) {
        topoResult.add(current)
        let successors = adjacencyMap.get(current) ?? continue
        for (successor in successors) {
            inDegreeMap[successor] -= 1
            if (inDegreeMap[successor] == 0) {
                queue.addLast(successor)
            }
        }
    }

    if (topoResult.size != inDegreeMap.size) {
        eprintln(tr("Error: cyclic dependency detected when sorting standard libraries",
            "错误：对标准库排序时检测到循环依赖"))
    }
    topoResult.reverse()
    topoResult
}

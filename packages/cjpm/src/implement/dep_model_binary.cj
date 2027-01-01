// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.sort.*
import std.fs.*
import std.sync.Semaphore

import stdx.serialization.serialization.*
import stdx.encoding.json.*

import cjpm.config.*
import cjpm.util.*

extend DepModel {
    func buildCheckTargetBinDep(tomlInfo: TomlInfo): Bool {
        return buildCheckBinDependencies(tomlInfo, targetConfigName, this.binDepMap)
    }

    func buildCheckCrossBinDep(tomlInfo: TomlInfo): Bool {
        return buildCheckBinDependencies(tomlInfo, crossCompileTarget, this.crossBinDepMap)
    }

    func buildCheckTargetFfi(tomlInfo: TomlInfo): Bool {
        return buildCheckFfi(tomlInfo, targetConfigName, tomlInfo.ffi.cLibs, this.globalConfig.isDebug)
    }

    func buildCheckCrossFFi(tomlInfo: TomlInfo): Bool {
        return buildCheckFfi(tomlInfo, crossCompileTarget, tomlInfo.crossFfi.cLibs, this.globalConfig.isDebug)
    }

    func buildCheckBinDependencies(tomlInfo: TomlInfo, targetName: String, deps: HashMap<String, BinDeps>): Bool {
        let pkgMap = HashMap<String, RequiresPackagesInfo>() // Record all information in packageMap.
        let defaultSize = 16 // default parallel value
        let actualSize = min(defaultSize, maxParallelSize)

        if (let Some(targetConfig) <- tomlInfo.targetConfigMap.get(targetName)) {
            let tomlPath = Path(tomlInfo.pkg.path).join(CONFIG_FILE_NAME).toString()
            if (!processCurModuleBinDep(pkgMap, targetConfig, tomlPath, actualSize)) {
                return false
            }
        }

        if (COMMON_INFO.inWorkspace && COMMON_INFO.currentMembers.contains(getCanonicalPath(tomlInfo.pkg.path)) &&
            let Some(targetConfig) <- COMMON_INFO.targetConfigMap.get(targetName)) {
            let commonMap = if (targetName == crossCompileTarget) {
                COMMON_INFO.crossPkgMap
            } else {
                COMMON_INFO.localPkgMap
            }
            if (!COMMON_INFO.collectCjoPlatName.contains(targetName)) {
                let tomlPath = Path(globalConfig.rootPath).join(CONFIG_FILE_NAME).toString()
                if (!processCurModuleBinDep(commonMap, targetConfig, tomlPath, actualSize)) {
                    return false
                }
                COMMON_INFO.collectCjoPlatName.add(targetName)
            }
            for ((fullName, v) in commonMap) {
                if (let Some(existing) <- pkgMap.get(fullName)) {
                    eprintln(tr("Warning: the package '${fullName}' is imported multiple times, " +
                        "the path '${existing.libPath}' is chosen",
                        "警告：包 '${fullName}' 被多次导入，已选择路径 '${existing.libPath}'"))
                } else {
                    pkgMap[fullName] = v
                }
            }
        }

        let binDeps = packageReruiresSort(pkgMap)
        if (binDeps.packageRequiresSort.size != pkgMap.size) {
            printBinaryCyclicDependency(pkgMap, binDeps.packageRequiresSort)
            return false
        }

        this.binaryPkgList.add(all: pkgMap)

        if (!binDeps.isEmpty()) {
            deps[tomlInfo.pkg.name] = binDeps
        }

        return true
    }

    func processCurModuleBinDep(pkgMap: HashMap<String, RequiresPackagesInfo>, targetConfig: TargetConfig,
        tomlPath: String, actualSize: Int64): Bool {
        // check debug/release target config
        if (this.globalConfig.isDebug) {
            if (!this.processPkgOption(pkgMap, targetConfig.debugTargetInfo.binDependencies.packageOption,
                actualSize, tomlPath)) {
                return false
            }
            if (!this.processPathOption(pkgMap, targetConfig.debugTargetInfo.binDependencies.pathOption,
                actualSize)) {
                return false
            }
        } else {
            if (!this.processPkgOption(pkgMap, targetConfig.releaseTargetInfo.binDependencies.packageOption,
                actualSize, tomlPath)) {
                return false
            }
            if (!this.processPathOption(pkgMap, targetConfig.releaseTargetInfo.binDependencies.pathOption,
                actualSize)) {
                return false
            }
        }
        // check common target config
        if (!this.processPkgOption(pkgMap, targetConfig.commonTargetInfo.binDependencies.packageOption,
            actualSize, tomlPath)) {
            return false
        }
        if (!this.processPathOption(pkgMap, targetConfig.commonTargetInfo.binDependencies.pathOption,
            actualSize)) {
            return false
        }
        return true
    }

    // process 'bin-dependencies.package-option' field in cjpm.toml.
    func processPkgOption(pkgMap: HashMap<String, RequiresPackagesInfo>, pkgOption: HashMap<String, String>,
        size: Int64, tomlPath: String): Bool {
        if (pkgOption.isEmpty()) {
            return true
        }

        let packageTasks = ArrayList<Future<?(String, RequiresPackagesInfo, ?(String, String))>>()
        let scanDepSem = Semaphore(size)
        let libNames = ArrayList<String>(pkgOption.keys())
        sort(libNames, by: cmpStr, stable: true)

        for (libName in libNames) {
            let cjoPath = pkgOption[libName]
            scanDepSem.acquire()
            try {
                packageTasks.add(
                    spawn {
                        =>
                        try {
                            return this.collectCjoInfo(cjoPath, false, libName, tomlPath)
                        } finally {
                            scanDepSem.release()
                        }
                    })
            } catch (e: Exception) {
                scanDepSem.release()
                let _ = mergeCjoScanTasks(packageTasks, pkgMap)
                throw e
            }
        }

        return mergeCjoScanTasks(packageTasks, pkgMap)
    }

    // process 'bin-dependencies.path-option' field in cjpm.toml.
    func processPathOption(pkgMap: HashMap<String, RequiresPackagesInfo>, pathOption: ArrayList<String>,
        size: Int64): Bool {
        if (pathOption.isEmpty()) {
            return true
        }

        let packageTasks = ArrayList<Future<?(String, RequiresPackagesInfo, ?(String, String))>>()
        let scanDepSem = Semaphore(size)

        let cjoPathSet = ArrayList<String>() // Get the path of all '.cjo' files in declared path order.
        for (path in pathOption) {
            let dirCjos = ArrayList<String>()
            for (fileInfo in getFileList(path)) {
                let absPath: String = fileInfo.path.toString()
                if (absPath.endsWith(".cjo") && !absPath.endsWith("_chir.cjo")) {
                    dirCjos.add(absPath)
                }
            }
            sort(dirCjos, by: cmpStr, stable: true)
            cjoPathSet.add(all: dirCjos)
        }

        for (cjoPath in cjoPathSet) {
            scanDepSem.acquire()
            try {
                packageTasks.add(
                    spawn {
                        =>
                        try {
                            return this.collectCjoInfo(cjoPath, true, "", "")
                        } finally {
                            scanDepSem.release()
                        }
                    })
            } catch (e: Exception) {
                scanDepSem.release()
                let _ = mergeCjoScanTasks(packageTasks, pkgMap)
                throw e
            }
        }

        return mergeCjoScanTasks(packageTasks, pkgMap)
    }

    func mergeCjoScanTasks(
        packageTasks: ArrayList<Future<?(String, RequiresPackagesInfo, ?(String, String))>>,
        pkgMap: HashMap<String, RequiresPackagesInfo>
    ): Bool {
        var taskFlag: Bool = true
        for (task in packageTasks) {
            let scanned = try {
                task.get()
            } catch (e: Exception) {
                eprintln(tr("Error: ${e.message}", "错误：${e.message}"))
                taskFlag = false
                continue
            } catch (e: Error) {
                eprintln(tr("Error: ${e.message}", "错误：${e.message}"))
                taskFlag = false
                continue
            }
            match (scanned) {
                case Some((packageName, pkgInfo, superSub)) =>
                    if (let Some(existing) <- pkgMap.get(packageName)) {
                        eprintln(tr("Warning: the package '${packageName}' is imported multiple times, " +
                            "the path '${existing.libPath}' is chosen",
                            "警告：包 '${packageName}' 被多次导入，已选择路径 '${existing.libPath}'"))
                    } else {
                        pkgMap[packageName] = pkgInfo
                        if (let Some((subPkg, superPkg)) <- superSub) {
                            this.superPkgSubMap.add(subPkg, superPkg)
                        }
                    }
                case None =>
                    taskFlag = false
            }
        }
        return taskFlag
    }

    func collectCjoInfo(cjoPath: String, isPathOption: Bool, libName: String,
        tomlPath: String): ?(String, RequiresPackagesInfo, ?(String, String)) {

        let cjoInfo = scanCjoInfo(cjoPath, globalConfig.isTest) ?? return None

        let (cangjiePath, libPath) = makePackagePath(cjoPath)
        let pkgInfo = RequiresPackagesInfo(cjoInfo.isMacroPackage, cangjiePath, libPath)
        var superSub: ?(String, String) = None
        if (isPathOption) {
            if (cjoInfo.isMacroPackage) {
                pkgInfo.libName = "-macro_${cjoInfo.packageName}"
            } else {
                pkgInfo.libName = cjoInfo.packageName
            }
            if (!isPackageExist(pkgInfo.libName, pkgInfo.libPath, false, "", pkgInfo.isMacroPackage) &&
                isSuperPackageExist(pkgInfo.libName, pkgInfo.libPath, this.isCrossBin)) {
                superSub = Some((pkgInfo.libName, pkgInfo.libName.split(".")[0]))
            }
            pkgInfo.isDyLib = isDyLibExist(pkgInfo.libName, pkgInfo.libPath, this.isCrossBin)
        } else {
            pkgInfo.libName = libName
            if (!isPackageExist(pkgInfo.libName, libPath, true, "'bin-dependencies' field at ${tomlPath}",
                pkgInfo.isMacroPackage)) {
                return None
            }
            pkgInfo.isDyLib = isDyLibExist(pkgInfo.libName, libPath, this.isCrossBin)
        }
        for (k in cjoInfo.dependencies where !k.isStdlibPackage) {
            pkgInfo.requires.add(k.packageName)
        }
        pkgInfo.stdRequires = cjoInfo.stdDependencies
        return Some((cjoInfo.packageName, pkgInfo, superSub))
    }

    // Get package information by the '.cjo' file.
    func scanCjoInfo(cjoPath: String, isTest: Bool): ?RequiresPackages {
        let fileInfo = try {
            FileInfo(cjoPath)
        } catch (e: Exception) {
            eprintln(tr("Error: failed to obtain package import information of '${cjoPath}': ${e.message}",
                "错误：获取 '${cjoPath}' 的包导入信息失败：${e.message}"))
            return None
        }
        let timeStamp = fileInfo.lastModificationTime.toUnixTimeStamp().toSeconds()
        let contentHash = match (hashArtifactFile(Path(cjoPath))) {
            case Some(h) => h
            case None =>
                eprintln(tr("Error: failed to obtain package import information of '${cjoPath}'",
                    "错误：获取 '${cjoPath}' 的包导入信息失败"))
                return None
        }
        let arguments = ArrayList<String>(["--scan-dependency", cjoPath])

        if (isTest) {
            arguments.add("--test")
        }

        let options = arguments.iterator()
            .map { it => "${it.size}:${it}" } |> collectString(delimiter: "")
        let fingerprint = "${fileInfo.size}:${contentHash}:${options}"
        if (let Some(cached) <- this.binDepCacheMap.get(cjoPath)) {
            if (!cached.sourceFingerprint.isEmpty() && fingerprint == cached.sourceFingerprint) {
                return cached
            }
        }

        var (scanFlag, outInfo, errInfo) = execWithOutput(compileTool(), arguments)
        if (!scanFlag) {
            eprintln(errInfo)
            eprintln(tr("Error: failed to obtain package import information of '${cjoPath}'",
                "错误：获取 '${cjoPath}' 的包导入信息失败"))
            return None
        }

        var p = try {
            RequiresPackages.deserialize(DataModel.fromJson(JsonValue.fromStr(outInfo)))
        } catch (e: Exception) {
            eprintln(e.toString())
            eprintln(tr("Error: failed to parse package import information of '${cjoPath}'",
                "错误：解析 '${cjoPath}' 的包导入信息失败"))
            println(outInfo)
            return None
        }

        // CANGJIE_PATH check.
        let rootPkgName: String = swapOrgName(getRootPkgName(p.packageName))
        let (_, rootPath) = makePackagePath(cjoPath)
        if (!Path(rootPath).normalize().toString().endsWith(Path(rootPkgName).normalize().toString())) {
            eprintln(tr("Error: the file '${cjoPath}' must be placed in the '${rootPkgName}' folder",
                "错误：文件 '${cjoPath}' 必须放在 '${rootPkgName}' 目录中"))
            return None
        }

        p.timeStamp = timeStamp
        p.sourceFingerprint = fingerprint

        this.binDepCacheMap.add(cjoPath, p)

        return p
    }
}

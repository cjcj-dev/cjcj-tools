// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.fs.*
import std.sync.Semaphore

import cjpm.config.*
import cjpm.util.*

extend DepModel {
    // Scan source packages in parallel and join all tasks before returning.
    func processAllPkgs(tomlInfo: TomlInfo, features: HashSet<Feature>, deducer: FeatureDeducer): BuildCheckResult {
        var packageTasks = ArrayList<Future<(Bool, Bool)>>()
        let defaultSize = 16 // default parallel value
        let actualSize = min(defaultSize, maxParallelSize)
        let scanDepSem = Semaphore(actualSize)

        let directDeps = tomlInfo.getDirectDependencies()
        for (dependencies in [binDepMap, crossBinDepMap]) {
            let deps = dependencies.get(tomlInfo.pkg.name) ?? continue
            for (fullName in deps.packageRequiresSort) {
                let rootPkgName = getRootPkgName(fullName)
                if (!rootPkgName.isEmpty()) {
                    directDeps.add(rootPkgName)
                }
            }
        }

        for (pkg in tomlInfo.pkg.validPkgMap) {
            if (!this.globalConfig.isTest && pkg.hasTestFiles && !pkg.hasProdFiles) {
                continue
            }
            scanDepSem.acquire()
            try {
                packageTasks.add(
                    spawn {
                        =>
                        try {
                            let pkgInfo: ResolveItem = ResolveItem(tomlInfo)
                            pkgInfo.packagePath = pkg.sources
                            pkgInfo.hasProdFiles = pkg.hasProdFiles
                            pkgInfo.hasTestFiles = pkg.hasTestFiles
                            pkgInfo.features = features
                            pkgInfo.featureDeducer = deducer
                            let name = sourcePackageName(pkgInfo.packagePath._sources[0], pkgInfo)
                            let options = tomlInfo.pkg.packageConfiguration.get(name)?.compileOption ?? ""
                            let scanOptions = combineOptionString(combineOptionString(pkgInfo.compileOption, options),
                                globalConfig.overrideCompileOption)
                            return runPackageTask(pkgInfo, pkg.timeStamp, directDeps, scanOptions)
                        } finally {
                            scanDepSem.release()
                        }
                    })
            } catch (e: Exception) {
                scanDepSem.release()
                let _ = waitForPackageScanTasks(packageTasks)
                throw e
            }
        }

        return waitForPackageScanTasks(packageTasks)
    }

    func waitForPackageScanTasks(packageTasks: ArrayList<Future<(Bool, Bool)>>): BuildCheckResult {
        var checkSuccessful = true
        var mockUsed = false
        for (task in packageTasks) {
            try {
                let (packageCheckSuccessful, mockUsedInPackage) = task.get()
                if (!packageCheckSuccessful) {
                    checkSuccessful = false
                }
                if (mockUsedInPackage) {
                    mockUsed = true
                }
            } catch (e: Exception) {
                synchronized(this.errPrintMtx) {
                    eprintln(tr("Error: ${e.message}", "错误：${e.message}"))
                }
                checkSuccessful = false
            } catch (e: Error) {
                synchronized(this.errPrintMtx) {
                    eprintln(tr("Error: ${e.message}", "错误：${e.message}"))
                }
                checkSuccessful = false
            }
        }
        return (checkSuccessful, mockUsed)
    }

    func runPackageTask(pkgInfo: ResolveItem, timeStamp: Int64, directDeps: HashSet<String>,
        scanOptions: String): BuildCheckResult {

        let info = getPackageInfo(pkgInfo.packagePath, pkgInfo.modulePath, scanOptions, pkgInfo.customizedOption, timeStamp) ??
            return FAILED_BUILD_CHECK_RESULT

        pkgInfo.fullName = info.packageName
        pkgInfo.isMacroPackage = info.isMacroPackage
        pkgInfo.accessLevel = info.accessLevel
        if (!pkgInfo.isPureTestPkg()) {
            pkgInfo.hasTestsInProdFiles = info.testUsed
        }

        if (!packageCheck(pkgInfo)) {
            return FAILED_BUILD_CHECK_RESULT
        }
        if (!appendPkgInfo(pkgInfo)) {
            synchronized(this.errPrintMtx) {
                eprintln(tr("Error: different package with same name '${pkgInfo.fullName}' is not supported",
                    "错误：不支持同名的不同包 '${pkgInfo.fullName}'"))
            }
            return FAILED_BUILD_CHECK_RESULT
        }

        // While the module `std` itself is being built, its packages are ordinary sources: keep the edges between
        // them, including the implicit prelude edge that the dependency scan does not report.
        let inStdlib = pkgInfo.rootPkgName == "std"
        if (inStdlib && pkgInfo.fullName != "std.core") {
            pkgInfo.requireDoublePkgs.add(("std.core", ""))
        }
        for (d in info.dependencies where !d.isStdlibPackage || inStdlib) {
            // Native plugin APIs are supplied by the compiler host and must not be linked into the plugin.
            if (pkgInfo.outputType == CompilerPlugin && (d.packageName.startsWith("cjcj::") ||
                d.packageName == "cjcj.plugin" || d.packageName.startsWith("cjcj.plugin."))) { continue }
            let depRootPkgName: String = getRootPkgName(d.packageName)
            if (depRootPkgName != pkgInfo.rootPkgName && !directDeps.contains(depRootPkgName)) {
                synchronized(this.errPrintMtx) {
                    eprintln(tr("Error: root package '${pkgInfo.rootPkgName}' imports package '${d.packageName}' " +
                        "in its source code, but it is not added as a dependency in cjpm.toml",
                        "错误：根包 '${pkgInfo.rootPkgName}' 在源码中导入了包 '${d.packageName}'，但未在 cjpm.toml 中将其添加为依赖"))
                }
                return FAILED_BUILD_CHECK_RESULT
            }
            pkgInfo.requireDoublePkgs.add((d.packageName, d.orPkgName))
        }

        pkgInfo.stdRequires = info.stdDependencies

        // The output type of current module is executable, but other package should be static in this module.
        if (pkgInfo.modulePath == this.globalConfig.modulePath && isSubpackage(pkgInfo.fullName)) {
            if (pkgInfo.outputType == Exe) {
                pkgInfo.outputType = Static
            }
        }

        if (pkgInfo.isMacroPackage) {
            // The output type of macro package should be 'dynamic'.
            if (pkgInfo.outputType == Static || pkgInfo.outputType == CompilerPlugin) {
                pkgInfo.outputType = Dynamic
                pkgInfo.pluginTarget = None
            }
        }

        synchronized(this.packageMtx) {
            this.packageDepMap[pkgInfo.fullName] = pkgInfo
        }
        return (true, info.mockUsed)
    }

    // check if dep-package is executable
    func checkExePackage(src: String, dep: String): Bool {
        let rootPkgName: String = dep.split(".")[0]
        let dependency = depAnalysisEngine.finalDepMap.get(rootPkgName) ?? return false
        let pkg = dependency.tomlInfo.pkg
        let isExecutable = match (pkg.packageConfiguration.get(dep)) {
            case Some(config) where config.outputType.isValid => config.outputType == Exe
            case _ => dep == rootPkgName && pkg.outputType == Exe
        }

        if (isExecutable) {
            synchronized(this.errPrintMtx) {
                eprintln(tr("Error: package '${src}' imports root package '${dep}' " +
                    "in its source code, but root package is not compiled as a lib (outputType == 'executable')",
                    "错误：包 '${src}' 在源码中导入了根包 '${dep}'，但根包未编译为库（outputType == 'executable'）"))
            }
        }
        return isExecutable
    }

    private func sourcePackageName(source: CJMPPackageInfo, pkgInfo: ResolveItem): String {
        let root = getPath(pkgInfo.modulePath, source.sourceSetDir.toString())
        return getActualName(source.srcDir.toString().removePrefix(root), pkgInfo.rootPkgName)
    }

    // consistency check between package name and path.
    func packageCheck(pkgInfo: ResolveItem): Bool {
        var isValid = true
        for (source in pkgInfo.packagePath._sources) {
            let packagePath = source.srcDir.toString()
            let actualName = sourcePackageName(source, pkgInfo)
            if (pkgInfo.fullName != actualName) {
                synchronized (this.errPrintMtx) {
                    eprintln(tr("Error: the package name in ${packagePath} is wrong, the right name should be '${actualName}'",
                        "错误：${packagePath} 中的包名不正确，正确的名称应为 '${actualName}'"))
                }
                isValid = false
            }
        }
        return isValid
    }

    func appendPkgInfo(pkgInfo: ResolveItem): Bool {
        synchronized(this.packageMtx) {
            if (this.sourceCodePkgList.contains(pkgInfo.fullName)) {
                return false
            }
            this.sourceCodePkgList.add(pkgInfo.fullName)
        }
        return true
    }

    func getPackageInfo(pkgSource: CJMPSource, modulePath: String, cmdOption: String, customizedMap: HashMap<String, String>, timeStamp: Int64): ?RequiresPackages {
        let errors = ArrayList<String>()
        for (path in pkgSource.allPaths) {
            if (!sourcePathCheck(path)) {
                errors.add(tr("Error: the '${path}' contains illegal characters",
                    "错误：'${path}' 包含非法字符"))
            }
        }

        if (!errors.isEmpty()) {
            synchronized (this.errPrintMtx) {
                eprintln(
                    String.join(errors |> collectArray, delimiter: '\n')
                )
            }
            return None
        }

        var options = ""
        if (cmdOption.contains("--cfg")) {
            options = cmdOption
        }
        for (customizedKey in this.globalConfig.customizedOption) {
            if (let Some(option) <- customizedMap.get(customizedKey) && option.contains("--cfg")) {
                options += " ${option}"
            }
        }

        options += buildScriptCfgOptions(modulePath)

        scanPkgInfo(pkgSource, timeStamp, isTest: this.globalConfig.isTest, compileOptions: options)
            .inspectErr { errs => synchronized (this.errPrintMtx) {
                for (e in errs) { eprintln(e) }
            } }.ok
    }

    func replaceRealPkg(): Bool {
        for ((sourcePkgName, item) in this.packageDepMap) {
            var depPkgName = ""
            for ((pkgName, orPkgName) in item.requireDoublePkgs) {
                if (orPkgName.isEmpty() || (!this.sourceCodePkgList.contains(orPkgName) &&
                    !this.binaryPkgList.contains(orPkgName))) {
                    depPkgName = pkgName
                } else {
                    depPkgName = orPkgName
                }
                if (checkExePackage(sourcePkgName, depPkgName)) {
                    return false
                }
                item.requires.add(depPkgName)
            }
        }
        return true
    }

    func checkSuperPkgDep(): Unit {
        for ((superPkgName, superPkgCfg) in this.superPkgMap) {
            // add requirement between combined root packages
            let superPkg = packageDepMap.get(superPkgName) ?? continue
            let checkedPkgSet: HashSet<String> = HashSet<String>()
            let extraSuperPkgDep: HashSet<String> = HashSet<String>()
            for (subPkg in superPkgCfg.subPkgSet) {
                extraSuperPkgDep.clear()
                getDepBetweenSuperPkg(subPkg, extraSuperPkgDep, checkedPkgSet)
                superPkg.requires.add(all: extraSuperPkgDep)
            }

            // add combine deps of all sub-pkg deps of super package from combined modules
            // and clear all these sub-pkg deps
            extraSuperPkgDep.clear()
            checkedPkgSet.remove(superPkgName)
            getDepBetweenSuperPkg(superPkgName, extraSuperPkgDep, checkedPkgSet)
            superPkg.requires.add(all: extraSuperPkgDep)
            superPkg.requires.remove(superPkgName)

            let dupSubPkgDep: HashSet<String> = HashSet<String>()
            for (dep in superPkg.requires) {
                if ((dep.split(".").size > 1) && (dep.split(".")[0] != superPkgName) &&
                    this.superPkgMap.contains(dep.split(".")[0])) {
                    dupSubPkgDep.add(dep)
                }
            }
            superPkg.requires.remove(all: dupSubPkgDep)

            // add force-linked sub-packages into requires, and record them
            // after toposort, remove them from requires
            superPkg.forcedRequires.add(all: superPkgCfg.subPkgSet)
            superPkg.forcedRequires.remove(all: superPkg.requires)
            superPkg.requires.add(all: superPkg.forcedRequires)
        }
    }

    func getDepBetweenSuperPkg(pkgName: String, extraSuperPkgDep: HashSet<String>,
        checkedPkgSet: HashSet<String>): Unit {
        if (checkedPkgSet.contains(pkgName)) {
            return
        }
        checkedPkgSet.add(pkgName)
        let pkg = packageDepMap.get(pkgName) ?? return
        let srcSuperPkgName = pkgName.split(".")[0]
        for (dep in pkg.requires) {
            let dstSuperPkgName = dep.split(".")[0]
            if (srcSuperPkgName != dstSuperPkgName && this.superPkgMap.contains(dstSuperPkgName)) {
                extraSuperPkgDep.add(dstSuperPkgName)
            }
            getDepBetweenSuperPkg(dep, extraSuperPkgDep, checkedPkgSet)
        }
    }
}

func getActualName(pkgPath: String, rootPkgName: String): String {
    var actualName: String = rootPkgName
    if (pkgPath.isEmpty()) {
        return actualName
    }

    let dirs: Array<String> = pkgPath.removePrefix(PATH_SPLIT_CHAR).split(PATH_SPLIT_CHAR)
    for (dir in dirs) {
        let flag: Bool = dir.contains("-") || dir.contains(" ") || dir.contains(".")
        if (flag) {
            actualName += ".`${dir}`"
        } else {
            actualName += ".${dir}"
        }
    }

    return actualName
}

func constructSource(modulePath: String, srcDir: String, sourceSets: SourceLocations, deducer: FeatureDeducer, enabledFeatures: Array<Feature>, _globalFeatures: HashSet<Feature>): Result<(CJMPSource, HashSet<Feature>), String> {
    var _deducer = deducer
    let target = getCompileTarget()
    if (let Some(triple) <- Triple.fromString(target).ok) {
        _deducer = _deducer.deduceTargetFeatures(triple)
    }
    let localFeatures = _deducer
        .addFeature(enabledFeatures)
        .collect()
    let globalFeatures = _deducer
        .addFeature(_globalFeatures)
        .collect()
    assertion { globalFeatures.contains(all: localFeatures) }
    if (sourceSets.isEmpty) {
        return Ok((CJMPSource(modulePath, srcDir), localFeatures))
    } else {
        return sourceSets.selectSourceSets(modulePath, globalFeatures).map { it => (it, localFeatures) }
    }
}

func getAllPkgs(srcDir: CJMPSource, rootPkgName: String): Array<PackageInfo> {
    var pkgDirQueue = [srcDir]
    var validPkgs = ArrayList<PackageInfo>()
    var pathDepth = 0
    do {
        pathDepth++
        var temp = Array<CJMPSource>().iterator()
        for (pkgDir in pkgDirQueue) {
            let p = initPackageInfo(pkgDir)
                .inspectErr { e => println(e) }
                .ok ?? continue
            validPkgs.add(p)
            temp = temp |> concat(pkgDir.dirs())
        }
        pkgDirQueue = temp |> collectArray
    } while (pkgDirQueue.size != 0)

    if (pathDepth > 20) {
        eprintln(tr("Warning: the module depth of the '${rootPkgName}' is more than 20",
            "警告：'${rootPkgName}' 的模块深度超过 20"))
    }
    return validPkgs.toArray()
}

func initPackageInfo(pkgDir: CJMPSource): Result<PackageInfo, String> {
    var hasTestFile = false
    var hasProdFile = false
    var timeStamp: Int64 = Int64.Min
    for (fileInfo in pkgDir.files()) {
        let path = canonicalize(fileInfo.path)
        if (path.fileName.endsWith("_test.cj")) {
            hasTestFile = true
            timeStamp = max(timeStamp, fileInfo.lastModificationTime.toUnixTimeStamp().toSeconds())
        } else if (path.extensionName == "cj") {
            hasProdFile = true
            timeStamp = max(timeStamp, fileInfo.lastModificationTime.toUnixTimeStamp().toSeconds())
        }
    }
    if (hasTestFile || hasProdFile) {
        return Ok(PackageInfo(pkgDir, timeStamp, hasTestFile, hasProdFile))
    }
    if (pkgDir.allPaths.size == 1) {
        return Err(tr("Warning: there is no '.cj' file in directory '${pkgDir.allPaths[0]}', and its subdirectories will not be scanned as source code",
            "警告：目录 '${pkgDir.allPaths[0]}' 中没有 '.cj' 文件，其子目录不会作为源码扫描"))
    } else {
        return Err(tr("Warning: there is no '.cj' file in source-set directories '${pkgDir.allPaths}', and its subdirectories will not be scanned as source code",
            "警告：源集目录 '${pkgDir.allPaths}' 中没有 '.cj' 文件，其子目录不会作为源码扫描"))
    }
}

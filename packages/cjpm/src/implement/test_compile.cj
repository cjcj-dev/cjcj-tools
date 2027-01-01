// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.deriving.{Derive, DeriveExclude}
import std.collection.*
import std.sync.*
import std.fs.*
import std.env.getVariables
import cjpm.util.tr
import cjpm.config.*
import cjpm.util.PackageFqName

class PkgTestInfo {
    PkgTestInfo(
        public let fqname: PackageFqName,
        public let packagePath: CJMPSource,
        public var linkOptions!: Array<String>,
        public let modulePath!: String,
        public let outLogFile!: String = "",
        public let errLogFile!: String = ""
    ) { }
}

public func getOutput(targetDir: String, fullName: String, isCross: Bool): String {
    let output = Path(targetDir).join(UNITTEST_BIN).join(swapOrgName(fullName)).toString()
    return getUnittestOutput(output, isCross)
}

func getRootPackageDir(pkgInfo: PkgTestInfo, targetDir: String) {
    let pkgRootName = swapOrgName(pkgInfo.fqname.value.split(".")[0])
    if (pkgInfo.packagePath.isMultiplatform) {
        let suffix = pkgInfo.packagePath.product.outputSuffix.toString()
        return getPath(targetDir.replace(UNITTEST_BIN, RELEASE), pkgRootName, suffix)
    } else {
        return getPath(targetDir.replace(UNITTEST_BIN, RELEASE), pkgRootName)
    }
}

func addOptionsForSeparateCompilation(pkgInfo: PkgTestInfo, testConfig: TestConfig) {
    let rootProdPkgDir = getRootPackageDir(pkgInfo, testConfig.globalConfig.targetDir)
    if (testConfig.isLto) {
        pkgInfo.linkOptions = ["${rootProdPkgDir}${PATH_SPLIT_CHAR}${swapOrgName(pkgInfo.fqname.value)}.bc"].concat(pkgInfo.linkOptions)
    } else {
        pkgInfo.linkOptions = ["-L", rootProdPkgDir, "-l${swapOrgName(pkgInfo.fqname.value)}"].concat(pkgInfo.linkOptions)
    }
}

func wasmTestCompilerDirectory(modulePath: String, testConfig: TestConfig): ?Path {
    if (testConfig.isCrossCompile && isWasmJsTarget(crossCompileTarget)) { Some(Path(modulePath)) } else { None }
}

func packageTest(pkgInfo: PkgTestInfo, testConfig: TestConfig, hasProdFiles: Bool): Bool {
    let cmdList = ArrayList<String>()
    cmdList.add(all: [])
    for (p in testConfig.globalConfig.cjPathList where directoryExists(p)) {
        cmdList.add(all: ["--import-path", p])
    }

    if (pkgInfo.packagePath.isMultiplatform) {
        let rootName = getRootPkgName(pkgInfo.fqname.value)
        let suffix = pkgInfo.packagePath.product.outputSuffix.toString()
        let cjopath = getPath(testConfig.globalConfig.targetDir, rootName, suffix)
        cmdList.add(all: ["--import-path", cjopath])
    }

    if (hasProdFiles) {
        addOptionsForSeparateCompilation(pkgInfo, testConfig)
        cmdList.add("--test-only")
    } else {
        cmdList.add("--test")
    }
    cmdList.add(all: pkgInfo.linkOptions)
    cmdList.add(all: ["-p", pkgInfo.packagePath.product.srcDir.toString()])
    cmdList.add(all: ["-o", getOutput(testConfig.globalConfig.targetDir, pkgInfo.fqname.value, testConfig.isCrossCompile)])
    cmdList.add("--mock=${testConfig.mock}")
    if (testConfig.isCrossCompile) {
        cmdList.add("--target=${crossCompileTarget}")
    }
    if (testConfig.wasmThreads) {
        cmdList.add("--wasm-threads")
    }
    if (testConfig.isDebug) {
        cmdList.add("-g")
    }
    if (testConfig.isCov) {
        cmdList.add("--coverage")
    }
    if (testConfig.isLto) {
        cmdList.add("--lto=${testConfig.ltoValue}")
    }
    cmdList.add("--no-sub-pkg")

    if (state.isExperimental) {
        cmdList.add("--experimental")
    }

    if (!deleteFile(pkgInfo.outLogFile)) {
        return false
    }
    if (!deleteFile(pkgInfo.errLogFile)) {
        return false
    }

    let envBuilder = EnvironmentBuilder()
    envBuilder.prepend(LD_PATH, testConfig.globalConfig.ldPath)
    addBuildScriptCjcEnv(envBuilder, pkgInfo.packagePath.product.srcDir.toString())
    let env = getVariables()

    if (testConfig.isVerbose || testConfig.profile.verbose) {
        let verbose: String = tr("Compiling test package `${pkgInfo.fqname}`: ${getCmdStr(envBuilder.asCliStrings(env), compileTool(), cmdList)}\n",
            "正在编译测试包 `${pkgInfo.fqname}`：${getCmdStr(envBuilder.asCliStrings(env), compileTool(), cmdList)}\n")
        if (!createAndWriteFile(pkgInfo.outLogFile, verbose)) {
            return false
        }
    }

    let (compilerTool, compilerArgs) = cjcCompileCommand(cmdList)
    let code = execAndToFile(
        compilerTool,
        compilerArgs,
        File(pkgInfo.outLogFile, OpenMode.Append),
        File(pkgInfo.errLogFile, OpenMode.ReadWrite),
        envBuilder: envBuilder,
        originalEnv: env,
        workingDirectory: wasmTestCompilerDirectory(pkgInfo.modulePath, testConfig)
    )
    code == 0
}

func compileAllTests(linkMap: HashMap<PackageFqName, Array<String>>, testPkgsMap: HashMap<PackageFqName, PkgDescTest>,
    testConfig: TestConfig): Bool {
    if (testConfig.skipBuild) {
        return true
    }
    if (testPkgsMap.isEmpty()) { // if no test package to compile, then generate dummy runner
        if (!checkTestDir(testConfig.globalConfig.targetDir, testPkgsMap.values())) {
            return false
        }
        TestRunner.generateSources(testConfig)
        return TestRunner.compile(testConfig)
    }

    if (!checkTestDir(testConfig.globalConfig.targetDir, testPkgsMap.values())) {
        return false
    }

    if (testConfig.isIncremental) {
        loadTestIncremental(testConfig)
        let finalTestPkgsMap = HashMap<PackageFqName, PkgDescTest>()
        for ((pkgFqName, pkgDesc) in testPkgsMap) {
            if (testConfig.rebuildList.contains(pkgDesc.fqname.value) || rebuildTestPkgs(testConfig, pkgDesc.fqname) ||
                    rebuildTestSources(testConfig, pkgDesc.srcDir, pkgDesc.fqname) ||
                    rebuildWasmTest(testConfig, pkgDesc) ||
                    rebuildPureTestDependencies(testConfig, pkgDesc.fqname)) {
                finalTestPkgsMap.add(pkgDesc.fqname, pkgDesc)
            }
        }
        return parallelCompileTests(linkMap, finalTestPkgsMap, testConfig)
    }

    return parallelCompileTests(linkMap, testPkgsMap, testConfig)
}

// Create a unittest directory to store middle files.
func checkTestDir(targetDir: String, testPkgsMap: Collection<PkgDescTest>): Bool {
    let testBinPath: String = Path(targetDir).join(UNITTEST_BIN).toString()
    if (!createDirectory(testBinPath)) {
        return false
    }

    let testLogPath: String = Path(targetDir).join(".test-logs").toString()
    if (!createDirectory(testLogPath)) {
        return false
    }

    for (pkgDesc in testPkgsMap) {
        let rootPkgName: String = getRootPkgName(swapOrgName(pkgDesc.fqname.value))
        let logModPath: String = Path(testLogPath).join(rootPkgName).toString()
        if (!createDirectory(logModPath)) {
            return false
        }
    }

    return true
}

func packageTestIfNeeded(pkgInfo: PkgTestInfo, testConfig: TestConfig, pkgDesc: PkgDescTest): Bool {
    return if (pkgDesc.hasTestFiles) {
        packageTest(pkgInfo, testConfig, pkgDesc.hasProdFiles)
    } else {
        true
    }
}

func parallelCompileTests(
    linkMap: HashMap<PackageFqName, Array<String>>,
    testPkgsMap: HashMap<PackageFqName, PkgDescTest>,
    testConfig: TestConfig
): Bool {
    let logger = BoundedFileLogger(testPkgsMap.size)
    logger.start()

    var testFlag: Bool = true
    let testLogPath: Path = Path(testConfig.globalConfig.targetDir).join(".test-logs")
    let sem = Semaphore(maxParallelSize)
    let testFut = ArrayList<Future<Bool>>()
    for ((pkgFqName, pkgDesc) in testPkgsMap) {
        sem.acquire()
        testFut.add(spawn { =>
            try {
                if (pkgDesc.hasTestsInProdFiles && !pkgDesc.hasTestFiles) {
                    // Propagate dummy compilation failures through the test future.
                    DummyTestFile.generateSources(testConfig.globalConfig.targetDir, pkgDesc.fqname.value)
                    return DummyTestFile.compile(testConfig, pkgDesc, linkMap)
                }
                let rootPkgName: String = getRootPkgName(swapOrgName(pkgDesc.fqname.value))
                let outLogFile = testLogPath.join(rootPkgName).join("${swapOrgName(pkgDesc.fqname.value)}.outlog").toString()
                let errLogFile = testLogPath.join(rootPkgName).join("${swapOrgName(pkgDesc.fqname.value)}.errlog").toString()
                let pkgInfo = PkgTestInfo(
                    pkgDesc.fqname,
                    pkgDesc.srcDir,
                    linkOptions: linkMap[pkgDesc.fqname],
                    modulePath: pkgDesc.modulePath,
                    outLogFile: outLogFile,
                    errLogFile: errLogFile
                )
                let flag = packageTestIfNeeded(pkgInfo, testConfig, pkgDesc)
                logger.log((pkgInfo.outLogFile, pkgInfo.errLogFile))
                return flag
            } catch (e: Exception) {
                eprintln(tr("Error: failed to compile tests for `${pkgFqName}` at ${pkgDesc.srcDir.allPaths}: ${e.message}",
                    "错误：编译位于 ${pkgDesc.srcDir.allPaths} 的 `${pkgFqName}` 的测试失败：${e.message}"))
                return false
            } finally {
                sem.release()
                logger.release()
            }
        })
    }

    // Compile test runner
    sem.acquire()
    testFut.add(
        spawn {
            =>
            try {
                TestRunner.generateSources(testConfig)
                return TestRunner.compile(testConfig)
            } finally {
                sem.release()
            }
        })

    for (f in testFut) {
        try {
            let res = f.get() // Wait for the thread to complete
            if (!res) {
                testFlag = false
            }
        } catch (e: Exception) {
            testFlag = false
        }
    }

    if (!logger.unsafeWait()) {
        testFlag = false
    }
    return testFlag
}

class DummyTestFile {
    static func generateSources(targetDir: String, packageName: String): Unit {
        let path = Path(targetDir).join(UNITTEST_BIN).join("._${packageName}_test.cj")
        File.writeTo(path, "package ${packageName}".toArray())
    }

    static func compile(testConfig: TestConfig, pkgDesc: PkgDescTest, linkMap: HashMap<PackageFqName, Array<String>>): Bool {
        let fqname = pkgDesc.fqname
        let cmdList = ArrayList<String>()
        if (testConfig.isCov) {
            cmdList.add("--coverage")
        }
        cmdList.add(all: [])
        cmdList.add(
            Path(testConfig.globalConfig.targetDir).join(UNITTEST_BIN).join("._${fqname}_test.cj").toString())
        cmdList.add(all: ["-o", getOutput(testConfig.globalConfig.targetDir, fqname.value, testConfig.isCrossCompile)])

        let pkgInfo = PkgTestInfo(
            fqname,
            pkgDesc.srcDir,
            linkOptions: linkMap.get(fqname) ?? Array<String>(),
            modulePath: pkgDesc.modulePath
        )
        addOptionsForSeparateCompilation(pkgInfo, testConfig)
        cmdList.add("--test-only")
        cmdList.add(all: pkgInfo.linkOptions)

        if (pkgDesc.srcDir.isMultiplatform) {
            let rootName = getRootPkgName(fqname.value)
            let suffix = pkgDesc.srcDir.product.outputSuffix.toString()
            let cjopath = getPath(testConfig.globalConfig.targetDir, rootName, suffix)
            cmdList.add(all: ["--import-path", cjopath])
        } else {
            cmdList.add(all: ["--import-path", testConfig.globalConfig.targetDir])
        }

        for (p in testConfig.globalConfig.cjPathList where directoryExists(p)) {
            cmdList.add(all: ["--import-path", p])
        }

        if (testConfig.isCrossCompile) {
            cmdList.add("--target=${crossCompileTarget}")
        }
        if (testConfig.wasmThreads) {
            cmdList.add("--wasm-threads")
        }

        let envBuilder = EnvironmentBuilder()
        envBuilder.prepend(LD_PATH, testConfig.globalConfig.ldPath)
        let env = getVariables()

        if (testConfig.isVerbose || testConfig.profile.verbose) {
            println(tr("Compiling dummy test file: ${getCmdStr(envBuilder.asCliStrings(env), compileTool(), cmdList)}",
                "正在编译占位测试文件：${getCmdStr(envBuilder.asCliStrings(env), compileTool(), cmdList)}"))
        }

        let (compilerTool, compilerArgs) = cjcCompileCommand(cmdList)
        return execAndToTerminal(
            compilerTool,
            compilerArgs.toArray(),
            envBuilder: envBuilder,
            originalEnv: env,
            workingDirectory: wasmTestCompilerDirectory(pkgDesc.modulePath, testConfig)
        )
    }
}

// Support structure which contains only the information from ResolveItem struct relevant to compilation and
// execution of the tests
@Derive[Hashable]
struct PkgDescTest {
    PkgDescTest(
        let fqname: PackageFqName,
        @DeriveExclude let srcDir: CJMPSource,
        @DeriveExclude let modulePath: String,
        @DeriveExclude let wasmJsAssets: ArrayList<String>,
        @DeriveExclude let dependencies: HashSet<String>,
        @DeriveExclude let hasTestFiles: Bool,
        @DeriveExclude let hasProdFiles: Bool,
        @DeriveExclude let hasTestsInProdFiles: Bool
    ) {}
}

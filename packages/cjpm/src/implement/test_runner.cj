// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.fs.*
import std.env.getVariables
import stdx.encoding.json.*
import stdx.serialization.serialization.*
import cjpm.util.tr
import cjpm.config.*
import cjpm.util.PackageFqName

func mkExecTestRunnerCommand(testConfig: TestConfig, pkgFullName: String, runnerArgs: Array<String>): (String, ArrayList<String>, EnvironmentBuilder) {
    let envBuilder = EnvironmentBuilder.fromEnvConfig(testConfig.envConfig)
    envBuilder.prepend(LD_PATH, testConfig.globalConfig.ldPath)

    let cmdList = ArrayList<String>()
    let output = getOutput(getCanonicalPath(testConfig.globalConfig.targetDir), pkgFullName,
        testConfig.isCrossCompile && !isWasmCrossCompile())

    cmdList.add(all: mkUnittestArgs(testConfig, includeJson: true))
    cmdList.add(all: runnerArgs)

    (output, cmdList, envBuilder)
}

func mkExecTestPackageCommand(testConfig: TestConfig, pkgFullName: String, wasmTestRunner: ?WasmRunner): TestPackageExecuteCommand {
    let output = getOutput(getCanonicalPath(testConfig.globalConfig.targetDir), pkgFullName, testConfig.isCrossCompile)
    let unittestArgs = mkUnittestArgs(testConfig, includeJson: isWasmCrossCompile())
    if (let Some(runner) <- wasmTestRunner) {
        let (command, args) = runner.command(output, unittestArgs)
        return TestPackageExecuteCommand(command, args, HashMap<String, String>())
    }
    TestPackageExecuteCommand(output, unittestArgs, HashMap<String, String>())
}

class TestRunner {
    static let PKG_FULL_NAME: String = "std.testrunner"
    // std.unittest.testRunnerEntryMain is protected. The generated runner must
    // belong to the std module to call it without exposing a public entry point.
    static let RUNNER_SOURCE = """
package ${PKG_FULL_NAME}
import std.unittest.testRunnerEntryMain
main() { testRunnerEntryMain() }"""

    static func generateSources(testConfig: TestConfig): Unit {
        let path = Path(testConfig.globalConfig.targetDir).join(UNITTEST_BIN).join("testrunner.cj")
        if (testConfig.isIncremental && fileExists(path)) {
            return
        }
        File.writeTo(path, TestRunner.RUNNER_SOURCE.toArray())
    }

    static func compile(testConfig: TestConfig): Bool {
        if (testConfig.isIncremental && isIncremental(testConfig)) {
            return true
        }
        let cmdList = ArrayList<String>()
        if (testConfig.isCov) {
            cmdList.add("--coverage")
        }
        cmdList.add(Path(testConfig.globalConfig.targetDir).join(UNITTEST_BIN).join("testrunner.cj").toString())
        cmdList.add(all: ["-o", getOutput(testConfig.globalConfig.targetDir, TestRunner.PKG_FULL_NAME, false)])

        let envBuilder = EnvironmentBuilder()
        envBuilder.prepend(LD_PATH, testConfig.globalConfig.ldPath)
        let env = getVariables()

        if (testConfig.isVerbose || testConfig.profile.verbose) {
            println(tr("Compiling test runner: ${getCmdStr(envBuilder.asCliStrings(env), compileTool(), cmdList)}",
                "正在编译测试运行程序：${getCmdStr(envBuilder.asCliStrings(env), compileTool(), cmdList)}"))
        }

        let (compilerTool, compilerArgs) = cjcCompileCommand(cmdList)
        return execAndToTerminal(
            compilerTool,
            compilerArgs.toArray(),
            envBuilder: envBuilder,
            originalEnv: env
        )
    }

    static func exec(testConfig: TestConfig, tests: ExecutableTestProject): Bool {
        // Wasm guests cannot participate in the native runner's file-based protocol.
        // Run each validated package through its Node runner with the same test options.
        if (isWasmCrossCompile()) {
            let envBuilder = EnvironmentBuilder.fromEnvConfig(testConfig.envConfig)
            envBuilder.prepend(LD_PATH, testConfig.globalConfig.ldPath)
            let env = getVariables()
            var success = true
            for (testModule in tests.testModules) {
                for (pkg in testModule.testPackages) {
                    let cmd = pkg.executeCommand
                    if (!execAndToTerminal(cmd.command, cmd.args, envBuilder: envBuilder, originalEnv: env)) {
                        success = false
                    }
                }
            }
            return success
        }
        let path = Path(testConfig.globalConfig.targetDir).join(UNITTEST_BIN)
        if (!directoryExists(path.toString())) {
            Directory.create(path, recursive: true)
        }
        let configFile = File.createTemp(path)
        try {
            let json = tests.toJson()
            configFile.write(json.toArray())
            let (command, args, envBuilder) = mkExecTestRunnerCommand(testConfig, TestRunner.PKG_FULL_NAME,
                ["--internal-testrunner-input-path=${configFile.info.path}"])
            let env = getVariables()
            if (testConfig.isVerbose || testConfig.profile.verbose) {
                let cmdStr = getCmdStr(envBuilder.asCliStrings(env), command, args)
                println("Executing test runner: ${cmdStr}; with input: ${json}")
            }
            execAndToTerminal(command, args.toArray(), envBuilder: envBuilder, originalEnv: env)
        } finally {
            configFile.close()
            remove(configFile.info.path)
        }
    }

    private static func isIncremental(testConfig: TestConfig): Bool {
        try {
            let binDir = Path(testConfig.globalConfig.targetDir).join(UNITTEST_BIN)
            let (binary, source) = runnerTimestamps(binDir)
            let cached = testConfig.incrementalCache[".testrunner"]
            return source == cached["fileTimeStamp"] && binary == cached["binTimeStamp"]
        } catch (e: Exception) {
            return false
        }
    }
}

func execAllTests(testPkgsMap: HashMap<PackageFqName, PkgDescTest>, testConfig: TestConfig): Bool {
    if (!testConfig.skipBuild && (testConfig.noRun || testConfig.isVerbose)) {
        println(tr("   Finished `test` profile compilation", "   `test` 配置编译完成"))
        // Note: Currently IDE relies on the message below to find correct path to test executable.
        println("   Executable files at `${Path(testConfig.globalConfig.targetDir).join(UNITTEST_BIN)}`")
    }

    if (testConfig.noRun || (testConfig.isCrossCompile && !isWasmCrossCompile())) {
        return true
    }
    var runner: ?WasmRunner = None
    if (isWasmCrossCompile()) {
        let binDir = Path(testConfig.globalConfig.targetDir).join(UNITTEST_BIN)
        runner = resolveWasmRunner(binDir.toString(), crossCompileTarget) ?? return false
    }

    // Execute valid packages and collect coverage even when another package failed.
    let (valid, tests) = makeExecutableTests(testConfig, testPkgsMap.values(), runner)
    let passed = TestRunner.exec(testConfig, tests)
    let covered = collectAllCovData(testConfig, testPkgsMap.values())
    return deleteDirectory(BUILD_GCNO_OUTPUT) && deleteDirectory(TEST_GCNO_OUTPUT) && valid && passed && covered
}

func makeExecutableTests(testConfig: TestConfig, pkgFullNames: Collection<PkgDescTest>,
    runner: ?WasmRunner): (Bool, ExecutableTestProject) {
    let moduleNameToPackages = HashMap<String, ArrayList<ExecutableTestPackage>>()
    var successFlag = true
    for (pkgDesc in pkgFullNames) {
        if (!pkgDesc.hasTestFiles && !pkgDesc.hasTestsInProdFiles) {
            continue
        }
        if (!validateOutputAndReport(testConfig.globalConfig.targetDir, pkgDesc.fqname.value, testConfig.isCrossCompile)) {
            successFlag = false
            continue
        }
        let rootPkgName = getRootPkgName(pkgDesc.fqname.value)
        let executeCommand = mkExecTestPackageCommand(testConfig, pkgDesc.fqname.value, runner)
        let packageInfo = ExecutableTestPackage(pkgDesc.fqname.value, executeCommand)
        if (let Some(packages) <- moduleNameToPackages.get(rootPkgName)) {
            packages.add(packageInfo)
        } else {
            moduleNameToPackages.add(rootPkgName, ArrayList([packageInfo]))
        }
    }
    let modules = ArrayList<ExecutableTestModule>()
    for ((rootPkgName, packages) in moduleNameToPackages) {
        modules.add(ExecutableTestModule(rootPkgName, packages.toArray()))
    }
    (successFlag, ExecutableTestProject(modules.toArray()))
}

public func getUnittestOutput(output: String, isCross: Bool): String {
    if (isCross) {
        return makeTargetExeName(output, crossCompileTarget)
    }
    return makeExeName(output)
}

// Keep this wire format in sync with std.unittest. Only the runner deserializes it.
struct ExecutableTestProject <: Serializable<ExecutableTestProject> {
    ExecutableTestProject(let testModules: Array<ExecutableTestModule>) {}
    static let API_VERSION = 2

    public func serialize(): DataModel {
        DataModelStruct()
            .add(field<Int64>("apiVersion", API_VERSION))
            .add(field<Array<ExecutableTestModule>>("testModules", testModules))
    }

    public static func deserialize(_: DataModel): ExecutableTestProject {
        throw Exception("Implemented in std.unittest")
    }

    func toJson(): String {
        this.serialize().toJson().toString()
    }
}

struct ExecutableTestModule <: Serializable<ExecutableTestModule> {
    ExecutableTestModule(let name: String, let testPackages: Array<ExecutableTestPackage>) {}

    public func serialize(): DataModel {
        DataModelStruct()
            .add(field<String>("name", name))
            .add(field<Array<ExecutableTestPackage>>("testPackages", testPackages))
    }

    public static func deserialize(_: DataModel): ExecutableTestModule {
        throw Exception("Implemented in std.unittest")
    }
}

struct ExecutableTestPackage <: Serializable<ExecutableTestPackage> {
    ExecutableTestPackage(let name: String, let executeCommand: TestPackageExecuteCommand) {}

    public func serialize(): DataModel {
        DataModelStruct()
            .add(field<String>("name", name))
            .add(field<TestPackageExecuteCommand>("executeCommand", executeCommand))
    }

    public static func deserialize(_: DataModel): ExecutableTestPackage {
        throw Exception("Implemented in std.unittest")
    }
}

struct TestPackageExecuteCommand <: Serializable<TestPackageExecuteCommand> {
    TestPackageExecuteCommand(
        public let command: String,
        public let args: Array<String>,
        public let env: Map<String, String>
    ) {}

    public func serialize(): DataModel {
        DataModelStruct()
            .add(field<String>("command", command))
            .add(field<Array<String>>("args", args))
            .add(field<HashMap<String, String>>("env", HashMap<String, String>(env)))
    }

    public static func deserialize(_: DataModel): TestPackageExecuteCommand {
        throw Exception("Implemented in std.unittest")
    }
}

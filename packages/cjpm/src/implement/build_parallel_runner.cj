// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.env.getVariables
import std.fs.*
import std.regex.Regex
import std.sync.*
import std.time.*

import stdx.serialization.serialization.*
import stdx.encoding.json.*

import cjpm.config.*
import cjpm.util.*

private func getCompilePackageDesc(compileTask: CompileTask): String {
    if (compileTask.isMultiplatform) {
        tr("`${compileTask.sourceSetDir}` part of package `${compileTask.fullName}`",
            "包 `${compileTask.fullName}` 的 `${compileTask.sourceSetDir}` 部分")
    } else {
        "package `${compileTask.fullName}`"
    }
}

func callCompiler(compileTask: CompileTask, args: ArrayList<String>, envBuilder: EnvironmentBuilder, buildConfig: BuildConfig): Bool {
    // Only an observed successful compiler exit can make this task succeed.
    var execCmdFlag: Bool = false

    specifyCjcJobs(args, buildConfig.cjcJobs)
    configureJobserverEnvironment(envBuilder)

    let env = getVariables()
    let commandStr = getCmdStr(envBuilder.asCliStrings(env), compileTool(), args)
    let pkgDesc = getCompilePackageDesc(compileTask)
    if (buildConfig.isVerbose) {
        let verbose = "Compiling ${pkgDesc}: ${commandStr}\n"
        writeFile(compileTask.outLogFile, verbose, Append)
    }

    if (compileTask.shouldProfileCompilation) {
        addStartTime(compileTask.fullName, commandStr)
    }

    let outFilePath = compileTask.outLogFile
    let errFilePath = compileTask.errLogFile
    let (outFile, errFile) = try {
        (File(outFilePath, OpenMode.Append), File(errFilePath, OpenMode.Append))
    } catch (e: Exception) {
        eprintln(e.message)
        eprintln(tr("Error: create '${outFilePath}' failed", "错误：创建 '${outFilePath}' 失败"))
        return false
    }

    try {
        let workDir: ?Path = if (isWasmJsTarget(compileTask.target)) { Some(Path(compileTask.modulePath)) } else { None }
        let (compilerTool, compilerArgs) = cjcCompileCommand(args)
        if (let Some(returnCode) <- execAndToFile(compilerTool, compilerArgs, outFile, errFile,
            envBuilder: envBuilder, originalEnv: env, workingDirectory: workDir)) {
            execCmdFlag = (returnCode == 0)
            if (execCmdFlag) {
                if (compileTask.shouldProfileCompilation) {
                    moveCjcProfToCjpmDir(compileTask, buildConfig.globalConfig.compilePerformanceTargetDir)
                }
            } else {
                let errmesg = tr("Error: failed to compile ${pkgDesc}, return code is ${returnCode}\n",
                    "错误：编译 ${pkgDesc} 失败，返回码为 ${returnCode}\n")
                errFile.write(errmesg.toArray())
            }
        } else {
            errFile.write(tr("Error: failed to compile ${pkgDesc} with exception occurred\n",
                "错误：编译 ${pkgDesc} 失败，发生异常\n").toArray())
        }
    } catch (e: Exception) {
        eprintln(tr("Error: failed to write error log into ${errFilePath}: ${e.message}",
            "错误：将错误日志写入 ${errFilePath} 失败：${e.message}"))
        execCmdFlag = false
    }
    outFile.close()
    errFile.close()

    if (compileTask.shouldProfileCompilation) {
        addEndTime(compileTask.fullName)
    }
    return execCmdFlag
}

// COMPILER PROFILING
private func moveCjcProfToCjpmDir(compileTask: CompileTask, profcompilePerformancePath: String): Unit {
    let profSuffixArray: Array<String> = [".mem.prof", ".time.prof", ".info.prof"]
    for (profSuffix in profSuffixArray) {
        let pkgNameProfPath = Path(compileTask.targetPath).join(compileTask.fullName + profSuffix)
        if (exists(pkgNameProfPath)) {
            let path: String = match (compileTask.isMultiplatform) {
                case true => prepareSourceSetPerformPath(profcompilePerformancePath, compileTask)
                case _ => profcompilePerformancePath
            }
            let profPath = Path(path).join(compileTask.fullName + profSuffix)
            copy(pkgNameProfPath, to: profPath, overwrite: true)
            remove(pkgNameProfPath)
        } else {
            eprintln(tr("Error: cannot find ${pkgNameProfPath.toString()} file",
                "错误：找不到文件 ${pkgNameProfPath.toString()}"))
        }
    }
    return
}

private class FeatureMapping <: Serializable<FeatureMapping> {
    private static let PATH_FIELD = "path"
    private static let FEATURES_FIELD = "features"

    FeatureMapping(
        public let path: String,
        public let features: HashSet<Feature>
    ) {}

    public func serialize(): DataModel {
        DataModelStruct()
            .add(Field(PATH_FIELD, path.serialize()))
            .add(Field(FEATURES_FIELD, features.serialize()))
    }

    public static func deserialize(dm: DataModel): FeatureMapping {
        let dms = match (dm) {
            case dms: DataModelStruct => dms
            case _ => throw DataModelException("this data is not DataModelStruct")
        }
        let _path = String.deserialize(dms.get(PATH_FIELD))
        let _features = HashSet<Feature>.deserialize(dms.get(FEATURES_FIELD))
        return FeatureMapping(_path, _features)
    }
}

private let PROF_MAPPING_MUTEX = Mutex()

func prepareSourceSetPerformPath(profilerPath: String, compileTask: CompileTask): String {
    assertion { => compileTask.sourceSetDir.endsWith("product") }

    var sourceSetPath: String = compileTask.sourceSetDir
    if (compileTask.product) {
        sourceSetPath = sourceSetPath.trimEnd("product")
    } else {
        sourceSetPath = sourceSetPath.trimEnd("nonproduct")
    }
    // sourceSet path begins with './' or '.\\'
    let path = Path(profilerPath)
        .join(compileTask.rootPkgName)
        .join(sourceSetPath.trimStart(".${Path.Separator}"))

    synchronized(PROF_MAPPING_MUTEX) {
        if (!exists(path)) {
            createDirectory(path.toString())
            writeDataToMapping(compileTask, profilerPath,
                Path(".")
                    .join(compileTask.rootPkgName)
                    .join(sourceSetPath.trimStart(".${Path.Separator}"))
                    .toString())
        }
    }
    return path.toString()
}

private func writeDataToMapping(compileTask: CompileTask, profilerPath: String, sourceSetPath: String): Unit {
    let path = Path(profilerPath)
        .join(compileTask.rootPkgName)
        .join("mapping.json")

    let fm = FeatureMapping(sourceSetPath.trimEnd(Path.Separator), compileTask.sourceSetFeatures)
    if (!fileExists(path)) {
        let dm = [fm].serialize()
        let json = dm.toJson()
        createAndWriteFile(path.toString(), json.toJsonString())
    } else {
        let data = readJsonFileOrEmpty(path)
        let dmSeq: DataModelSeq = match (data) {
            case dms: DataModelSeq => dms
            case _ => throw Exception("this data is not DataModelSeq")
        }
        dmSeq.add(fm.serialize())
        let json = dmSeq.toJson()
        writeFile(path.toString(), json.toJsonString(), OpenMode.Write)
    }
    return
}

private func addStartTime(fullName: String, cmdArgs: String): Unit {
    synchronized(CACHE_MUTEX) {
        SHOW_CACHE.add(PkgInfo(fullName, "B", DateTime.now().toUnixTimeStamp().toMilliseconds()))
        COMMAND_CACHE.add(CommandInfo(fullName, cmdArgs))
    }
    return
}

private func addEndTime(fullName: String): Unit {
    synchronized(CACHE_MUTEX) {
        SHOW_CACHE.add(PkgInfo(fullName, "E", DateTime.now().toUnixTimeStamp().toMilliseconds()))
    }
    return
}

// COMPILER PARALLELIZATION
private let cjcJobsOption = Regex("^(-j(=?[0-9]+)?|--jobs(=[0-9]+)?)$")

func specifyCjcJobs(args: ArrayList<String>, cjcParallelConfig: CjcParallelConfig): Unit {
    if (let Specific(jobs) <- cjcParallelConfig) {
        for (arg in args) {
            if (cjcJobsOption.matches(arg)) {
                return
            }
        }
        args.add("-j${jobs}", at: 0)
    }
}

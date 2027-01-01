// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.collection.concurrent.*
import std.fs.*

import stdx.serialization.serialization.*
import stdx.encoding.json.*

import cjpm.config.*
import cjpm.util.*

extend DepModel {
    func scanPkgInfo(pkgSource: CJMPSource, timeStamp: Int64, isTest!: Bool = false, compileOptions!: String = ""): Result<RequiresPackages, Array<ScanDependencyError>> {
        if (pkgSource.allPaths.size > 1) {
            let paths = pkgSource.allPaths
            return paths.iterator().allResult { it =>
                scanDependency(it, isTest: isTest, compileOptions: compileOptions).mapErr { e => [ e ] }
            }.flatMap { scans: Array<RequiresPackages> =>
                let name = scans[0].packageName
                let isMacro = scans[0].isMacroPackage
                let errors = ArrayList<String>()
                let anyDifferent = scans |> any { it => it.packageName != name || it.isMacroPackage != isMacro  }
                if (anyDifferent) {
                    errors.add(tr("Multiplatform package contains different package headers.",
                        "多平台包包含不同的包头。"))
                    for ((i, scan) in scans.iterator().enumerate()) {
                        errors.add("  `${scan.packageName}` at `${paths[i]}`")
                    }
                }

                for ((i, source) in pkgSource._sources.iterator().enumerate()) {
                    let expectedFeatures = source.features
                    let expectedProduct = source.configuredProduct
                    let specifiedProduct = scans[i].product
                    let specifiedFeatures = scans[i].features
                    if (!(specifiedFeatures.contains(all: expectedFeatures)) ||
                        !(expectedFeatures.contains(all: specifiedFeatures))) {
                            let stringify = { it: Iterable<Feature> =>
                                if (let str <- (it |> collectString(delimiter: ", ")) && !str.isEmpty()) {
                                    str
                                } else { "<none>" }
                            }
                            errors.add(
                                "Feature header `${stringify(specifiedFeatures)}` of package `${name}` is different from expected `${stringify(expectedFeatures)}`"
                            )
                    }
                    if (expectedProduct != specifiedProduct) {
                        let errormesg = if (!expectedProduct) {
                            "Feature header of package `${name}` is missing `@NonProduct` annotation"
                        } else {
                            "Package `${name}` should be compiled as product, but feature header annotation `@NonProduct` is present in source code"
                        }
                        errors.add(errormesg)
                    }
                }

                if (errors.size != 0) {
                    return Err<RequiresPackages, Array<ScanDependencyError>>([MultiplatformMergeError(errors |> collectString(delimiter: '\n'))])
                } else {
                    let result = RequiresPackages()
                    result.packageName = name
                    result.accessLevel = scans[0].accessLevel
                    result.isMacroPackage = isMacro
                    result.mockUsed = scans |> any { it => it.mockUsed }
                    result.testUsed = scans |> any { it => it.testUsed }
                    result.dependencies = scans.iterator().flatMap { it => it.dependencies.iterator() }  |> collectArrayList
                    result.stdDependencies = scans.iterator().flatMap { it => it.stdDependencies.iterator() } |> collectArrayList
                    result.features = HashSet() // Isn't necessary further
                    result.timeStamp = (scans.map { it => it.timeStamp } |> max) ?? 0
                    return Ok<RequiresPackages, Array<ScanDependencyError>>(result)
                }
            }
        }
        let pkgPath = pkgSource.allPaths[0]
        let pkgPathString = pkgPath.toString()
        // Dependency edges and production test markers consume source contents,
        // not just the latest modification second in the package.
        let sourceHash = pkgSource.files()
            .filter { it => it.path.extensionName == "cj" && (isTest || !it.name.endsWith("_test.cj")) }
            .map { it =>
                let path = it.path.toString()
                let source = String.fromUtf8(File.readFrom(it.path))
                "${path.size}:${path}${source.size}:${source}"
            } |> unorderedHash
        let options = scanDependencyArguments(pkgPath, isTest, compileOptions).iterator()
            .map { it => "${it.size}:${it}" } |> collectString(delimiter: "")
        let fingerprint = "${sourceHash}:${options}"
        let cache = if (isTest) { pkgTestDepCacheMap } else { pkgBuildDepCacheMap }
        if (let Some(cached) <- cache.get(pkgPathString) && fingerprint == cached.sourceFingerprint) {
            return Ok(cached)
        }
        scanDependency(pkgPath, isTest: isTest, compileOptions: compileOptions).inspect { dep =>
            dep.timeStamp = timeStamp
            dep.sourceFingerprint = fingerprint
            cache.add(pkgPathString, dep)
        }.mapErr { e => [ e ] }
    }

    // read incremental cache of bin-dependencies and pkg-dependencies
    func loadDepIncrementalCache(): Unit {
        let depCachePath = Path(this.globalConfig.targetDir).join(DEP_INCREMENTAL_CACHE).toString()
        if (!fileExists(depCachePath)) {
            return
        }

        var buf = String.fromUtf8(File.readFrom(depCachePath))
        var dm = DataModel.fromJson(JsonValue.fromStr(buf))

        match (dm) {
            case data: DataModelStruct =>
                this.binDepCacheMap = ConcurrentHashMap(
                    HashMap<String, RequiresPackages>.deserialize(data.get("bin")))
                this.pkgBuildDepCacheMap = ConcurrentHashMap(
                    HashMap<String, RequiresPackages>.deserialize(data.get("pkg-build")))
                this.pkgTestDepCacheMap = ConcurrentHashMap(
                    HashMap<String, RequiresPackages>.deserialize(data.get("pkg-test")))

            case _ =>
                throw Exception("this data is not DataModelStruct")
        }
    }

    // update incremental cache of bin-dependencies and pkg-dependencies
    func updateDepIncrementalCache(): Unit {
        let binCachePath = Path(this.globalConfig.targetDir).join(DEP_INCREMENTAL_CACHE).toString()
        let dmCacheRoot = DataModelStruct()
            .add(field<HashMap<String, RequiresPackages>>(
                "bin", this.binDepCacheMap |> collectHashMap))
            .add(field<HashMap<String, RequiresPackages>>(
                "pkg-build", this.pkgBuildDepCacheMap |> collectHashMap))
            .add(field<HashMap<String, RequiresPackages>>(
                "pkg-test", this.pkgTestDepCacheMap |> collectHashMap))
        let cacheString = dmCacheRoot.toJson().toJsonString()
        createAndWriteFile(binCachePath, cacheString)
        return
    }
}

enum ScanDependencyError <: ToString {
    | FailedToExecute(String, String)
    | FailedToParse(String, String)
    | MultiplatformMergeError(String)

    public func toString(): String {
        match (this) {
            case FailedToExecute(cmd, error) =>
                let sb = StringBuilder()
                sb.append(error)
                sb.append("\n")
                sb.append(tr("Error: failed to obtain package import information, please execute '${cmd}' to check",
                    "错误：获取包导入信息失败，请执行 '${cmd}' 进行检查"))
                sb.toString()
            case FailedToParse(cmd, out) =>
                let sb = StringBuilder()
                sb.append(tr("Error: failed to parse package import information, please execute '${cmd}' to check",
                    "错误：解析包导入信息失败，请执行 '${cmd}' 进行检查"))
                sb.append("\n")
                sb.append(out)
                sb.toString()
            case MultiplatformMergeError(str) => str
        }
    }
}

private func scanDependencyArguments(packagePath: Path, isTest: Bool, compileOptions: String): ArrayList<String> {
    let arguments = ArrayList<String>()
    arguments.add(all: ["-p", "${packagePath}"])
    arguments.add("--scan-dependency")

    if (isTest) {
        arguments.add("--test")
    }
    arguments.add(all: extractCfgOption(compileOptions))
    return arguments
}

func scanDependency(packagePath: Path, isTest!: Bool = false, compileOptions!: String = ""): Result<RequiresPackages, ScanDependencyError> {
    let arguments = scanDependencyArguments(packagePath, isTest, compileOptions)
    let cmd: String = compileTool() + " " + String.join(arguments.toArray(), delimiter: " ")
    let (scanFlag, out, error) = execWithOutput(compileTool(), arguments)

    if (!scanFlag) {
        return Err(FailedToExecute(cmd, error))
    }

    try {
        Ok(RequiresPackages.deserialize(DataModel.fromJson(JsonValue.fromStr(out))))
    } catch (e: GetResultException) { // The features, specified in package are incorrect
        let sb = StringBuilder()
        sb.append(e.message.trimAscii())
        sb.append("\n\n")
        sb.append(out)
        Err(FailedToParse(cmd, sb.toString()))
    } catch (_: Exception) {
        Err(FailedToParse(cmd, out))
    }
}

// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.fs.*
import stdx.encoding.json.*
import stdx.serialization.serialization.*
import cjpm.config.*
import cjpm.util.{PackageFqName, unorderedHash}

// The cache reader and writer must select the same CJO and compare numeric timestamps.
private func testBinaryTimestamp(binDir: Path, fqname: PackageFqName, isCross: Bool): ?String {
    let regular = binDir.join("${fqname}.cjo")
    let test = binDir.join("${fqname}$test.cjo")
    let cjo = if (fileExists(regular)) { regular } else if (fileExists(test)) { test } else { return None }
    let binary = binDir.join(getUnittestOutput(fqname.value, isCross))
    max(modifiedSeconds(cjo), modifiedSeconds(binary)).toString()
}

private func modifiedSeconds(path: Path): Int64 {
    FileInfo(path).lastModificationTime.toUnixTimeStamp().toSeconds()
}

func runnerTimestamps(binDir: Path): (String, String) {
    let cjo = binDir.join("${TestRunner.PKG_FULL_NAME}.cjo")
    let binary = binDir.join(makeExeName(TestRunner.PKG_FULL_NAME))
    let source = binDir.join("testrunner.cj")
    (max(modifiedSeconds(cjo), modifiedSeconds(binary)).toString(), modifiedSeconds(source).toString())
}

func rebuildTestPkgs(testConfig: TestConfig, fqname: PackageFqName): Bool {
    try {
        let binDir = Path(testConfig.globalConfig.targetDir).join(UNITTEST_BIN)
        let stamp = testBinaryTimestamp(binDir, fqname, testConfig.isCrossCompile) ?? return true
        stamp != testConfig.incrementalCache[fqname.value]["binTimeStamp"]
    } catch (e: Exception) {
        true
    }
}

func rebuildWasmTest(testConfig: TestConfig, pkg: PkgDescTest): Bool {
    if (!testConfig.isCrossCompile || !isWasmCrossCompile()) {
        return false
    }
    let cache = testConfig.incrementalCache.get(pkg.fqname.value)
    if (cache?.get("wasmThreads") != Some(testConfig.wasmThreads.toString())) {
        return true
    }
    if (!isWasmJsTarget(crossCompileTarget)) {
        return false
    }
    if (pkg.dependencies.any { dep => testConfig.rebuildList.contains(dep) }) { return true }
    let hash = wasmJsTestFingerprint(testConfig, pkg) ?? return true
    cache?.get("wasmJsFingerprint") != Some(hash)
}

func wasmJsTestFingerprint(testConfig: TestConfig, pkg: PkgDescTest): ?String {
    let output = getOutput(testConfig.globalConfig.targetDir, pkg.fqname.value, true)
    let product = hashWasmJsTestProduct(output) ?? return None
    let assets = wasmAssetCacheOptions(pkg.modulePath, pkg.wasmJsAssets)
    assets.add(all: wasmDependencyAssetCacheOptions(pkg.dependencies, testConfig.packageDepMap))
    Some("${product}:${unorderedHash(assets)}")
}

// Every test compilation consumes its test sources, including mixed packages.
func rebuildTestSources(testConfig: TestConfig, pkgSrcDir: CJMPSource, pkgName: PackageFqName): Bool {
    try {
        let pkg = testConfig.packageDepMap[pkgName.value]
        if (pluginCacheKey(pkg) != (testConfig.incrementalCache[pkgName.value].get("plugins") ?? "")) {
            return true
        }
        return getTestSourceHash(pkgSrcDir) != testConfig.incrementalCache[pkgName.value]["testSourceHash"]
    } catch (e: Exception) {
        // Old caches lack this input and must be upgraded by recompiling tests.
        return true
    }
}

// Pure test packages also depend on rebuilt production packages.
func rebuildPureTestDependencies(testConfig: TestConfig, pkgName: PackageFqName): Bool {
    if (!testConfig.testPkgs.contains(pkgName.value)) {
        return false
    }

    testConfig.packageDepMap[pkgName.value].requires.any { dep => testConfig.rebuildList.contains(dep) }
}

// Load test incremental cache
func loadTestIncremental(testConfig: TestConfig): Unit {
    let testCachePath: Path = Path(testConfig.globalConfig.targetDir).join(UNITTEST_BIN).join(INCREMENTAL_CACHE)
    if (!fileExists(testCachePath)) {
        return
    }

    // load json file
    // format: pkgName -> (testSourceHash, binTimeStamp); runner keeps its timestamp
    try {
        let buf = String.fromUtf8(File.readFrom(testCachePath))
        testConfig.incrementalCache = HashMap<String, HashMap<String, String>>.deserialize(
            DataModel.fromJson(JsonValue.fromStr(buf)))
    } catch (e: Exception) {
        return
    }

    return
}

// Save test incremental cache
func saveTestIncremental(testConfig: TestConfig, testPkgsMap: HashMap<PackageFqName, PkgDescTest>): Bool {
    let testBinPath: Path = Path(testConfig.globalConfig.targetDir).join(UNITTEST_BIN)
    let (binary, source) = runnerTimestamps(testBinPath)
    testConfig.incrementalCache.add(".testrunner",
        HashMap<String, String>([("binTimeStamp", binary), ("fileTimeStamp", source)]))
    for ((pkgFqName, pkgDesc) in testPkgsMap) {
        let pkgCache = HashMap<String, String>()
        pkgCache.add("binTimeStamp", testBinaryTimestamp(testBinPath, pkgDesc.fqname, testConfig.isCrossCompile) ?? "")
        // Record the same test-source input consumed by incremental selection.
        pkgCache.add("plugins", pluginCacheKey(testConfig.packageDepMap[pkgDesc.fqname.value]))
        pkgCache.add("testSourceHash", getTestSourceHash(pkgDesc.srcDir))
        if (testConfig.isCrossCompile && isWasmCrossCompile()) {
            pkgCache.add("wasmThreads", testConfig.wasmThreads.toString())
        }
        if (testConfig.isCrossCompile && isWasmJsTarget(crossCompileTarget) &&
            let Some(hash) <- wasmJsTestFingerprint(testConfig, pkgDesc)) {
            pkgCache.add("wasmJsFingerprint", hash)
        }
        testConfig.incrementalCache.add(pkgDesc.fqname.value, pkgCache)
    }
    let cacheStr = testConfig.incrementalCache.serialize().toJson().toJsonString()
    return createAndWriteFile(testBinPath.join(INCREMENTAL_CACHE).toString(), cacheStr)
}

// Hash file identity and contents, rather than a maximum timestamp. This
// detects additions, removals and same-timestamp edits independent of order.
func getTestSourceHash(pkgSrcDir: CJMPSource): String {
    let files = pkgSrcDir.files()
        .filter { info => info.path.toString().endsWith("_test.cj") }
        .map { info =>
            let name = info.path.toString()
            let source = String.fromUtf8(File.readFrom(info.path))
            "${name.size}:${name}${source.size}:${source}"
        }
    return (files |> unorderedHash).toString()
}

// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.fs.Path
import cjpm.config.*

// Append native data for cross-compile.
func appendNativeData(buildConfig: BuildConfig, data: ModuleResolve): Unit {
    if (!buildConfig.isCrossCompile) {
        return
    }

    for (item in data.resolves) {
        // macro packages are executeed on native platform
        if (buildConfig.packageList.isMacro(item.fullName)) {
            item.nativePlatform = true
            // if user didn't explicitly asked to cross compile macro package
            // via `compile-macros-for-target`, we don't do it
            if (!buildConfig.targetMacroMods.contains(item.rootPkgName) &&
                !buildConfig.targetMacroPkgs.contains(item.fullName)) {
                item.targetPlatform = false
            }
        // regular `package` is used by `macro package`
        } else if (buildConfig.pkgRequireByMacro.contains(item.fullName)) {
            item.nativePlatform = true
        }
    }

    // Native compiler plugins execute on the host; propagate host requirements transitively.
    let nativeRequired = HashSet<String>()
    for (i in (data.resolves.size - 1)..=0 : -1) {
        let item = data.resolves[i]
        if (item.pluginTarget == Some("native") || nativeRequired.contains(item.fullName)) {
            item.nativePlatform = true
            for (dep in item.requires) { nativeRequired.add(dep) }
            if (let Some(superCfg) <- item.superPkgCfg) {
                for (sub in superCfg.subPkgSet) { nativeRequired.add(sub) }
            }
        }
    }
    return
}

// A dynamic Wasm module is a final product. Dependencies and packages under test link as archives.
func wasmOutputType(item: ResolveItem, buildConfig: BuildConfig): OutputType {
    if (item.outputType != Dynamic || item.isMacroPackage) {
        return item.outputType
    }
    let isRoot = item.fullName == buildConfig.globalConfig.rootName ||
        (COMMON_INFO.inWorkspace && item.fullName == item.rootPkgName &&
            COMMON_INFO.currentMembers.contains(getCanonicalPath(item.modulePath)))
    let isDependency = buildConfig.requiresMap.values().iterator().any { requires => requires.contains(item.fullName) }
    if (isRoot && !isDependency && !buildConfig.requiredForTests) { Dynamic } else { Static }
}

func wasmGuestImportPaths(targetDir: String, nativeDir: String, packages: Collection<ResolveItem>,
    nativeBins: HashMap<String, BinDeps>, guestBins: HashMap<String, BinDeps>): ArrayList<String> {
    let paths = ArrayList<String>([targetDir])
    paths.add(all: getPackageRequires(guestBins))
    for (pkg in packages where pkg.isMacroPackage) {
        let hostDir = Path(nativeDir).join(swapOrgName(pkg.rootPkgName))
        paths.add(hostDir.join(pkg.packagePath.product.outputSuffix.toString()).toString())
    }
    for ((_, binaries) in nativeBins) {
        for ((_, pkg) in binaries.packageRequires where pkg.isMacroPackage) {
            paths.add(pkg.cjPath)
        }
    }
    paths
}

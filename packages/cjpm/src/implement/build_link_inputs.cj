// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.sort.*
import std.convert.*
import std.fs.*

import cjpm.config.*
import cjpm.util.tr

func isExternalLinkInputPath(token: String): Bool {
    if (token.isEmpty() || token.startsWith("-")) {
        return false
    }
    let lower = token.toAsciiLower()
    lower.endsWith(".o") || lower.endsWith(".a") || lower.endsWith(".obj") || lower.endsWith(".lib")
}

func isDarwinLoaderPlaceholder(token: String): Bool {
    token == "@executable_path" || token.startsWith("@executable_path/") ||
    token == "@loader_path" || token.startsWith("@loader_path/") ||
    token == "@rpath" || token.startsWith("@rpath/")
}

func resolveLinkInputPath(token: String, rootPath: String, modulePath: String, baseDir!: ?String = None): Path {
    let raw = Path(token)
    if (raw.isAbsolute()) {
        return raw
    }
    if (let Some(parentDir) <- baseDir && !parentDir.isEmpty()) {
        let fromParent = Path(parentDir).join(token)
        if (exists(fromParent)) {
            return fromParent
        }
    }
    let fromRoot = Path(rootPath).join(token)
    if (exists(fromRoot)) {
        return fromRoot
    }
    if (!modulePath.isEmpty()) {
        let fromModule = Path(modulePath).join(token)
        if (exists(fromModule)) {
            return fromModule
        }
    }
    return fromRoot
}

func fingerprintLinkInputFile(path: Path): String {
    try {
        let file = FileInfo(canonicalize(path))
        if (!file.isRegular()) {
            return "missing"
        }
        if (let Some(hash) <- hashArtifactFile(file.path)) {
            return "${file.size}:${hash}"
        }
        return "missing"
    } catch (_: Exception) {
        return "missing"
    }
}

private func resolvePrebuiltBinLibFiles(info: RequiresPackagesInfo, compileTask: CompileTask): ArrayList<Path> {
    let files = ArrayList<Path>()
    let processedLibName = swapOrgName(info.libName)
    let dir = Path(info.libPath)
    let isLto = compileTask.combineFlags.isLto
    let iosCombineBitcodeOnly = isIosLtoCombineLinkTask(compileTask)
    let ltoFile = dir.join(makeLtoName(processedLibName))
    if (fileExists(ltoFile) && (iosCombineBitcodeOnly || isLto)) {
        files.add(ltoFile)
        return files
    }
    if (iosCombineBitcodeOnly) {
        return files
    }
    let candidates = [
        dir.join(makeCangjieStaticlibName(processedLibName)),
        dir.join("lib${processedLibName}.so"),
        dir.join("lib${processedLibName}.dll"),
        dir.join("lib${processedLibName}.dylib")
    ]
    var found = false
    for (candidate in candidates) {
        if (fileExists(candidate)) {
            files.add(candidate)
            found = true
        }
    }
    if (!found && fileExists(ltoFile)) {
        files.add(ltoFile)
    }
    return files
}

private func resolveCLibFiles(dir: String, libName: String): ArrayList<Path> {
    let files = ArrayList<Path>()
    let base = Path(dir)
    if (libName.startsWith(":")) {
        let explicit = base.join(libName.removePrefix(":"))
        if (fileExists(explicit)) {
            files.add(explicit)
        }
        return files
    }
    let candidates = [
        base.join("lib${libName}.a"),
        base.join("lib${libName}.so"),
        base.join("lib${libName}.dylib"),
        base.join("lib${libName}.dll"),
        base.join("${libName}.lib"),
        base.join("${libName}.a"),
        base.join("${libName}.so"),
        base.join("${libName}.dylib"),
        base.join("${libName}.dll")
    ]
    for (candidate in candidates) {
        if (fileExists(candidate)) {
            files.add(candidate)
        }
    }
    return files
}

func externalDependencyCacheOptions(compileTask: CompileTask, buildConfig: BuildConfig): ArrayList<String> {
    let out = ArrayList<String>()
    let linkStrategy = resolveCompileTaskLinkStrategy(compileTask)
    let linksDeps = compileTask.outputType != Obj && match (linkStrategy) {
        case NoLink => false
        case _ => true
    }

    let depNames = getDepSet(compileTask, buildConfig)
    if (let ModuleCombineLink <- linkStrategy) {
        for (forcedLib in compileTask.subPkgSet) {
            depNames.add(all: getDepSet(forcedLib, buildConfig))
        }
    }

    let binDepMap = selectBinDepMap(compileTask, buildConfig)
    let resolvedBins = HashMap<String, RequiresPackagesInfo>()
    for ((_, eachModuleDepMap) in binDepMap) {
        for (depName in eachModuleDepMap.packageRequiresSort) {
            if (depNames.contains(depName) && !resolvedBins.contains(depName)) {
                resolvedBins[depName] = eachModuleDepMap.packageRequires[depName]
            }
        }
    }
    let binNames = ArrayList<String>(resolvedBins.keys())
    sort(binNames, by: cmpStr, stable: true)
    for (depName in binNames) {
        let info = resolvedBins[depName]
        let cjoPath = Path(info.libPath).join("${swapOrgName(depName)}.cjo")
        if (fileExists(cjoPath)) {
            out.add("cjpm-bindep-cjo:${depName.size}:${depName}:${fingerprintLinkInputFile(cjoPath)}")
        }
        if (info.isMacroPackage || linksDeps) {
            for (libFile in resolvePrebuiltBinLibFiles(info, compileTask)) {
                let libStr = libFile.toString()
                out.add("cjpm-bindep-lib:${libStr.size}:${libStr}:${fingerprintLinkInputFile(libFile)}")
            }
        }
    }

    if (linksDeps && !isIosModuleLtoCombineRootCompileTask(compileTask)) {
        let cLibNameList = ArrayList<String>([compileTask.rootPkgName])
        for (depName in buildConfig.packageList.all) {
            if (depNames.contains(depName)) {
                cLibNameList.add(getRootPkgName(depName))
            }
        }
        let cLibArgs = getCLibLinkStr(getCLibLinkMap(compileTask, buildConfig), cLibNameList)
        let searchDirs = ArrayList<String>()
        let seenFiles = HashSet<String>()
        let cLibEntries = ArrayList<String>()
        var currentDir: ?String = None
        let args = cLibArgs.iterator()
        while (let Some(token) <- args.next()) {
            if (token == "-L") {
                let dir = args.next() ?? break
                currentDir = Some(dir)
                if (!searchDirs.contains(dir)) { searchDirs.add(dir) }
                continue
            }
            if (token.startsWith("-l") && token.size > 2) {
                let libName = token.removePrefix("-l")
                let dirsToCheck = ArrayList<String>()
                if (let Some(dir) <- currentDir) {
                    dirsToCheck.add(dir)
                }
                for (dir in searchDirs where !dirsToCheck.contains(dir)) {
                    dirsToCheck.add(dir)
                }
                for (dir in dirsToCheck) {
                    for (libFile in resolveCLibFiles(dir, libName)) {
                        let libStr = libFile.toString()
                        if (seenFiles.add(libStr)) {
                            cLibEntries.add("cjpm-ffi-lib:${libStr.size}:${libStr}:${fingerprintLinkInputFile(libFile)}")
                        }
                    }
                }
            }
        }
        sort(cLibEntries, by: cmpStr, stable: true)
        out.add(all: cLibEntries)
    }

    return out
}

class ResponseFileException <: Exception {
    ResponseFileException(path: Path, reason: String) {
        super(tr("Cannot expand response file '${path}': ${reason}; disabling incremental reuse",
            "无法展开响应文件 '${path}'：${reason}；禁用增量复用"))
    }
}

func collectLinkInputCacheOptions(tokens: ArrayList<String>, rootPath: String, modulePath: String,
    out: ArrayList<String>, visitedRsp: HashSet<String>, rspDir!: ?String = None): Unit {
    let options = tokens.iterator()
    while (let Some(token) <- options.next()) {
        if (token == "-rpath" || token == "-install_name") {
            options.next()
            continue
        }
        if (token == "--dynamic-list" || token == "--version-script" || token == "-exported_symbols_list") {
            if (let Some(scriptPath) <- options.next()) {
                let resolved = resolveLinkInputPath(scriptPath, rootPath, modulePath)
                out.add("cjpm-link-script:${scriptPath.size}:${scriptPath}:${fingerprintLinkInputFile(resolved)}")
            }
            continue
        }
        if (token.startsWith("--dynamic-list=") && token.size > 15) {
            let scriptPath = token[15..]
            let resolved = resolveLinkInputPath(scriptPath, rootPath, modulePath)
            out.add("cjpm-link-script:${scriptPath.size}:${scriptPath}:${fingerprintLinkInputFile(resolved)}")
            continue
        }
        if (token.startsWith("--version-script=") && token.size > 17) {
            let scriptPath = token[17..]
            let resolved = resolveLinkInputPath(scriptPath, rootPath, modulePath)
            out.add("cjpm-link-script:${scriptPath.size}:${scriptPath}:${fingerprintLinkInputFile(resolved)}")
            continue
        }
        if (token.startsWith("-exported_symbols_list=") && token.size > 23) {
            let scriptPath = token[23..]
            let resolved = resolveLinkInputPath(scriptPath, rootPath, modulePath)
            out.add("cjpm-link-script:${scriptPath.size}:${scriptPath}:${fingerprintLinkInputFile(resolved)}")
            continue
        }
        if (token.startsWith("@") && token.size > 1 && !isDarwinLoaderPlaceholder(token)) {
            let rspPath = token[1..]
            let resolved = resolveLinkInputPath(rspPath, rootPath, modulePath, baseDir: rspDir)
            let nested = try {
                let path = canonicalize(resolved)
                if (!visitedRsp.add(path.toString())) { continue }
                if (!FileInfo(path).isRegular()) { throw IllegalArgumentException("Not a regular file") }
                let content = String.fromUtf8(File.readFrom(path))
                let args = splitLinkOptionTokens(content, strict: true)
                out.add("cjpm-link-rsp:${rspPath.size}:${rspPath}:${content.size}:${content.hashCode()}")
                args
            } catch (e: Exception) {
                throw ResponseFileException(resolved, e.message)
            }
            collectLinkInputCacheOptions(nested, rootPath, modulePath, out, visitedRsp,
                rspDir: resolved.parent.toString())
            continue
        }
        if (isExternalLinkInputPath(token)) {
            let resolved = resolveLinkInputPath(token, rootPath, modulePath)
            out.add("cjpm-link-input:${token.size}:${token}:${fingerprintLinkInputFile(resolved)}")
        }
    }
}

func linkInputCacheOptions(linkOption: String, rootPath: String, modulePath: String): ArrayList<String> {
    let out = ArrayList<String>()
    if (linkOption.isEmpty()) {
        return out
    }
    let visitedRsp = HashSet<String>()
    collectLinkInputCacheOptions(splitLinkOptionTokens(linkOption), rootPath, modulePath, out, visitedRsp)
    return out
}

func appendWasmJsAssetArgs(args: ArrayList<String>, assets: ArrayList<String>): Unit {
    for (asset in assets) {
        args.add("--wasm-js-asset")
        args.add(asset)
    }
}

func wasmAssetCacheOptions(modulePath: String, assets: ArrayList<String>): ArrayList<String> {
    let res = ArrayList<String>()
    for (asset in assets) {
        let path = Path(modulePath).join(asset)
        let contentHash = hashArtifactFile(path)?.toString() ?? "missing"
        res.add("cjpm-wasm-js-asset:${modulePath.size}:${modulePath}${asset.size}:${asset}:${contentHash}")
    }
    res
}

func wasmDependencyAssetCacheOptions(dependencies: Iterable<String>,
    packages: HashMap<String, ResolveItem>): ArrayList<String> {
    let options = ArrayList<String>()
    for (name in dependencies) {
        if (let Some(pkg) <- packages.get(name) && !pkg.isMacroPackage) {
            options.add(all: wasmAssetCacheOptions(pkg.modulePath, pkg.wasmJsAssets))
        }
    }
    options
}

// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import cjpm.config.*
import cjpm.util.tr
import std.collection.*
import std.env.*
import std.fs.*
import std.sort.sort
import stdx.crypto.digest.SHA256
import stdx.encoding.hex.toHexString
import stdx.encoding.json.*

func pluginDigest(bytes: Array<Byte>): String {
    let digest = SHA256()
    digest.write(bytes)
    toHexString(digest.finish()).toAsciiLower()
}

// cjcj exposes its interfaces to native plugins, while the running compiler supplies the symbols.
func pluginSdkFlags(): ArrayList<String> {
    let flags = ArrayList<String>()
    let home = Path(resolveCangjieHome() ?? return flags)
    let (platform, arch) = getTargetKeywords(targetConfigName)
    let roots = ArrayList<Path>([home.join("share/cjcj/cjo")])
    for (name in ["modules", "lib"]) {
        let base = home.join(name)
        if (!directoryExists(base.toString())) { continue }
        roots.add(base)
        let entries = try { Directory.readFrom(canonicalize(base)) } catch (_: FSException) { continue }
        for (dir in entries where dir.isDirectory() && (dir.name == "cjcj" || dir.name == targetConfigName ||
            checkRuntimeLibDir(dir.name, platform, arch))) {
            roots.add(dir.path)
            roots.add(dir.path.join("cjcj"))
            roots.add(dir.path.join("cjcj/cjo"))
        }
    }
    for (root in roots) {
        if (exists(root.join("meta_transformation@cjcj")) || exists(root.join("plugin@cjcj")) ||
            exists(root.join("meta_transformation@cjcj.cjo")) || exists(root.join("plugin@cjcj.cjo")) || exists(root.join("cjcj.plugin.cjo")) ||
            exists(root.join("cjcj.plugin"))) {
            flags.add(all: ["--import-path", root.toString()])
        }
    }
    flags
}

func configurePluginTarget(toml: TomlInfo, config: BuildConfig): Bool {
    config.globalConfig.pluginTarget = config.pluginTarget
    if (toml.pkg.outputType != CompilerPlugin) {
        if (config.pluginTarget.isSome() && !toml.isWorkSpaceConfig) {
            eprintln(tr("Error: '--plugin-target' requires output-type = 'compiler-plugin'",
                "错误：'--plugin-target' 要求 output-type 为 'compiler-plugin'"))
            return false
        }
        return true
    }
    let wasm = (config.pluginTarget ?? toml.pkg.pluginTarget) == "wasm"
    if (wasm) {
        let preview2 = crossCompileTarget == WASM_WASIP2_TARGET ||
            (crossCompileTarget.isEmpty() && toml.targetConfigMap.contains(WASM_WASIP2_TARGET))
        crossCompileTarget = if (preview2) { WASM_WASIP2_TARGET } else { WASM_WASI_TARGET }
    } else {
        crossCompileTarget = ""
    }
    config.isCrossCompile = wasm
    config.globalConfig.isCross = wasm
    true
}

private func pluginFileName(name: String, target: String): String {
    if (target == "wasm") { makeTargetExeName(name, WASM_WASI_TARGET) }
    else { makeTargetDylibName(name, targetConfigName) }
}

func writePluginManifests(config: BuildConfig, packages: ArrayList<ResolveItem>): Bool {
    if (config.requiredForTests) { return true }
    for (pkg in packages where pkg.isPluginRoot()) {
        let target = if (pkg.outputType == Exe) { "wasm" } else { "native" }
        let artifact = Path(config.globalConfig.originDir).join(pluginFileName(pkg.fullName, target))
        try {
            let manifest = JsonObject()
            manifest.put("id", JsonString(pkg.pluginId ?? pkg.rootPkgName))
            manifest.put("version", JsonString(pkg.version))
            manifest.put("target", JsonString(target))
            manifest.put("artifact", JsonString(artifact.toString()))
            manifest.put("sha256", JsonString(pluginDigest(File.readFrom(artifact))))
            let path = "${artifact}.plugin.json"
            let data = manifest.toString()
            if (fileExists(path) && String.fromUtf8(File.readFrom(path)) == data) { continue }
            if (!createAndWriteFile(path + ".tmp", data)) { return false }
            rename(path + ".tmp", to: path, overwrite: true)
        } catch (e: Exception) {
            eprintln(tr("Error: cannot write plugin manifest for '${artifact}': ${e.message}",
                "错误：无法写入插件 '${artifact}' 的清单：${e.message}"))
            return false
        }
    }
    true
}

private class PluginArtifact {
    PluginArtifact(let path: String, let id: String, let hash: String) {}
}

private func readPluginArtifact(path: String, id: String): PluginArtifact {
    if (!fileExists(path)) {
        throw Exception(tr("compiler plugin file '${path}' does not exist", "编译器插件文件 '${path}' 不存在"))
    }
    let hash = pluginDigest(File.readFrom(path))
    let manifest = path + ".plugin.json"
    if (fileExists(manifest)) {
        try {
            if (let Some(data) <- (JsonValue.fromStr(String.fromUtf8(File.readFrom(manifest))) as JsonObject)) {
                // A replaced binary may have a stale sidecar. Never use its hash as the cache input.
                let sidecarHash = match (data.get("sha256")) {
                    case Some(s: JsonString) => Some(s.getValue())
                    case _ => None<String>
                }
                if (sidecarHash == Some(hash)) {
                    let sidecarId = match (data.get("id")) {
                        case Some(s: JsonString) => s.getValue()
                        case _ => id
                    }
                    return PluginArtifact(path, sidecarId, hash)
                }
            }
        } catch (_: Exception) {
            // Optional sidecar is malformed or unreadable; fall back to the verified binary digest.
        }
    }
    PluginArtifact(path, id, hash)
}

// An edit can leave a byte-identical optimized binary. Track source contents too,
// including subpackages, without relying on filesystem timestamps.
private func collectPluginSources(dir: String, inputs: ArrayList<String>): Unit {
    for (entry in Directory.readFrom(dir)) {
        if (entry.isDirectory() && !entry.isSymbolicLink()) {
            collectPluginSources(entry.path.toString(), inputs)
        } else if (entry.isRegular() && entry.name.endsWith(".cj") && !entry.name.endsWith("_test.cj")) {
            inputs.add("${entry.path}:${pluginDigest(File.readFrom(entry.path))}")
        }
    }
}

private func buildSourcePlugin(name: String, plugin: CompilerPluginConfig, base: String,
    config: BuildConfig): PluginArtifact {
    let path = if (let Some(local) <- plugin.source.path) {
        getPath(base, replaceEnvVars(local))
    } else {
        let (checkout, _, _) = downloadGitDep(name, plugin.source) ??
            throw Exception(tr("failed to fetch git plugin '${name}'", "无法获取 git 插件 '${name}'"))
        checkout
    }
    let toml = loadModuleFile(path) ?? throw Exception(tr("cannot read plugin package at '${path}'",
        "无法读取 '${path}' 中的插件包"))
    if (toml.pkg.outputType != CompilerPlugin) {
        throw Exception(tr("'${path}' must declare output-type = 'compiler-plugin'",
            "'${path}' 必须声明 output-type = 'compiler-plugin'"))
    }
    let target = plugin.target ?? toml.pkg.pluginTarget
    let identity = pluginDigest(canonicalize(path).toString().toArray())
    let cache = Path(config.globalConfig.originDir).join("compiler-plugins").join(name).join(target).join(identity)
    // A child invocation isolates host/guest targets, workspace membership, scripts and dependency resolution.
    let stack = getVariable("CJPM_PLUGIN_STACK") ?? ""
    if (stack.split(",").contains(identity)) {
        throw Exception(tr("circular compiler plugin dependency at '${path}'", "编译器插件 '${path}' 存在循环依赖"))
    }
    let env = EnvironmentBuilder()
    env.replace("CJPM_PLUGIN_STACK", "${stack},${identity}")
    let args = ArrayList<String>(["build", "-i", "--target-dir", cache.toString(), "--plugin-target=${target}"])
    if (config.isVerbose) { args.add("-V") }
    if (config.globalConfig.isSkipScript) { args.add("--skip-script") }
    if (!execAndToTerminal(getCommand(), args.toArray(), workingDirectory: Path(path), envBuilder: env)) {
        throw Exception(tr("failed to build compiler plugin '${name}'", "编译器插件 '${name}' 构建失败"))
    }
    let moduleName = if (toml.pkg.organization.isEmpty() || toml.pkg.name.contains("::")) { toml.pkg.name }
        else { "${toml.pkg.organization}::${toml.pkg.name}" }
    let artifact = cache.join(pluginFileName(moduleName, target)).toString()
    // Consumers default to the entry key when the package did not explicitly declare plugin-id.
    let resolved = readPluginArtifact(artifact, toml.pkg.pluginId ?? name)
    let sources = getPath(path, toml.pkg.srcDir.value)
    let inputs = ArrayList<String>([resolved.hash])
    if (directoryExists(sources)) { collectPluginSources(sources, inputs) }
    let sorted = inputs.toArray()
    sort(sorted)
    PluginArtifact(artifact, if (toml.pkg.pluginId.isSome()) { resolved.id } else { name },
        pluginDigest(String.join(sorted, delimiter: "\n").toArray()))
}

func effectivePlugins(root: TomlInfo, pkg: ResolveItem): HashMap<String, CompilerPluginConfig> {
    if (!root.isWorkSpaceConfig || root.compilerPlugins.isEmpty() ||
        !COMMON_INFO.members.contains(getCanonicalPath(pkg.modulePath))) {
        return pkg.compilerPlugins
    }
    let plugins = pkg.compilerPlugins.clone()
    for ((name, plugin) in root.compilerPlugins where !plugins.contains(name)) { plugins[name] = plugin }
    plugins
}

func resolveCompilerPlugins(config: BuildConfig, root: TomlInfo, packages: ArrayList<ResolveItem>): Bool {
    if (root.compilerPlugins.isEmpty() && config.cliPluginFlags.isEmpty() &&
        !packages.iterator().any { p => p.pluginTarget.isSome() || !p.compilerPlugins.isEmpty() }) {
        return true
    }
    let resolved = HashMap<String, PluginArtifact>()
    let cliHashes = ArrayList<String>()
    for (index in 0..config.cliPluginFlags.size : 2 where config.cliPluginFlags[index] == "--plugin") {
        let path = config.cliPluginFlags[index + 1]
        try {
            cliHashes.add(pluginDigest(File.readFrom(path)))
        } catch (e: Exception) {
            eprintln(tr("Error: cannot read compiler plugin '${path}': ${e.message}",
                "错误：无法读取编译器插件 '${path}'：${e.message}"))
            return false
        }
    }
    let sdk = if (packages.iterator().any { p => p.pluginTarget == Some("native") }) {
        pluginSdkFlags()
    } else { ArrayList<String>() }
    for (pkg in packages) {
        if (pkg.pluginTarget == Some("native")) { pkg.pluginArgs.add(all: sdk) }
        let plugins = effectivePlugins(root, pkg)
        let names = plugins.keys().toArray()
        sort(names)
        for (name in names) {
            let plugin = plugins[name]
            if (!plugin.matches(pkg.rootPkgName, pkg.fullName)) { continue }
            let base = if (pkg.compilerPlugins.contains(name)) { pkg.modulePath } else { config.globalConfig.rootPath }
            let key = "${base.size}:${base}${name}"
            try {
                if (!resolved.contains(key)) {
                    resolved[key] = if (let Some(file) <- plugin.artifact) {
                        readPluginArtifact(getPath(base, replaceEnvVars(file)), name)
                    } else {
                        buildSourcePlugin(name, plugin, base, config)
                    }
                }
                let artifact = resolved[key]
                pkg.pluginArgs.add(all: plugin.arguments(artifact.path, artifact.id))
                pkg.pluginHashes.add(artifact.hash)
            } catch (e: Exception) {
                eprintln(tr("Error: compiler-plugins.${name}: ${e.message}",
                    "错误：compiler-plugins.${name}：${e.message}"))
                return false
            }
        }
        pkg.pluginArgs.add(all: config.cliPluginFlags)
        pkg.pluginHashes.add(all: cliHashes)
    }
    true
}

// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.fs.*
import std.env.*
import std.sort.*
import stdx.encoding.json.*
import cjpm.util.tr
import cjpm.config.*

/*
 * The directive protocol of build scripts.
 *
 * A build script talks to cjpm by printing `cjpm::KEY=VALUE` lines (`cjpm:KEY=VALUE` is accepted as an
 * alias). This file holds the parts that do not depend on the resolver or the compile plan: parsing,
 * the input environment, the rerun fingerprint and the execution of one script.
 */

const BUILD_SCRIPT_RECORD = ".cjpm-build-out.json"
const BUILD_SCRIPT_OUT_ROOT = "build-script-out"
const BUILD_SCRIPT_RECORD_VERSION = "1"

private let LINK_LIB_KINDS = HashSet<String>(["static", "dylib", "framework"])
private let LINK_SEARCH_KINDS = HashSet<String>(["native", "dependency", "framework", "all"])

// Everything one run of a build script asked for.
class BuildScriptOutput {
    let rerunPaths = ArrayList<String>()
    let rerunEnvs = ArrayList<String>()
    let linkLibs = ArrayList<(String, String)>()
    let linkSearches = ArrayList<(String, String)>()
    let linkArgs = ArrayList<String>()
    let cjcArgs = ArrayList<String>()
    let cjcCfgs = ArrayList<(String, String)>()
    let cjcEnvs = ArrayList<(String, String)>()
    let metadata = ArrayList<(String, String)>()
    let warnings = ArrayList<String>()
    let errors = ArrayList<String>()
    // Directives which are known but malformed. They abort the build like `cjpm::error`.
    let invalid = ArrayList<String>()
    // Accepted lines as printed; the record stores them and parses them again on reuse.
    let directives = ArrayList<String>()
    var links = ""
    var outDir = ""
    // Changes whenever the script is executed again.
    var runStamp = ""

    func hasRerunDirective(): Bool {
        return !rerunPaths.isEmpty() || !rerunEnvs.isEmpty()
    }

    func isEmpty(): Bool {
        return directives.isEmpty()
    }

    func addLine(rawLine: String): Unit {
        let line = rawLine.trimAsciiEnd()
        let body = if (line.startsWith("cjpm::")) {
            line.removePrefix("cjpm::")
        } else if (line.startsWith("cjpm:")) {
            line.removePrefix("cjpm:")
        } else {
            return
        }
        directives.add(line)
        if (let Some((key, value)) <- splitAssignment(body)) {
            addDirective(line, key, value)
        } else {
            invalid.add(tr("`${line}`: expected `cjpm::KEY=VALUE`", "`${line}`：应为 `cjpm::KEY=VALUE`"))
        }
    }

    private func addDirective(line: String, key: String, value: String): Unit {
        match (key) {
            case "warning" =>
                warnings.add(value)
                return
            case "error" =>
                errors.add(value)
                return
            case _ => ()
        }
        if (value.isEmpty()) {
            invalid.add(tr("`${line}`: the value is empty", "`${line}`：值为空"))
            return
        }
        match (key) {
            case "rerun-if-changed" => rerunPaths.add(value)
            case "rerun-if-env-changed" => rerunEnvs.add(value)
            case "link-lib" | "rustc-link-lib" => addLinkLib(line, value)
            case "link-search" => linkSearches.add(splitKind(value, LINK_SEARCH_KINDS) ?? ("all", value))
            case "link-arg" => linkArgs.add(value)
            case "cjc-arg" => cjcArgs.add(value)
            case "cjc-cfg" => addCfg(line, value)
            case "cjc-env" => addPair(line, value, cjcEnvs)
            case "metadata" => addPair(line, value, metadata)
            case _ => warnings.add(tr("unknown build script directive `${line}`", "未知的构建脚本指令 `${line}`"))
        }
    }

    private func addLinkLib(line: String, value: String): Unit {
        if (let Some(lib) <- splitKind(value, LINK_LIB_KINDS)) {
            linkLibs.add(lib)
        } else if (value.contains("=")) {
            invalid.add(tr("`${line}`: the library kind must be static, dylib or framework",
                "`${line}`：库类型必须是 static、dylib 或 framework"))
        } else {
            linkLibs.add(("", value))
        }
    }

    // cjc only understands `--cfg KEY=VALUE`, so a bare key is passed as `KEY=true`.
    private func addCfg(line: String, value: String): Unit {
        let (key, rawValue) = splitAssignment(value) ?? (value, "true")
        let cfgValue = if (rawValue.size >= 2 && rawValue.startsWith("\"") && rawValue.endsWith("\"")) {
            rawValue.removePrefix("\"").removeSuffix("\"")
        } else {
            rawValue
        }
        if (key.isEmpty() || cfgValue.isEmpty()) {
            invalid.add(tr("`${line}`: expected `KEY` or `KEY=VALUE`", "`${line}`：应为 `KEY` 或 `KEY=VALUE`"))
            return
        }
        cjcCfgs.add((key, cfgValue))
    }

    private func addPair(line: String, value: String, pairs: ArrayList<(String, String)>): Unit {
        match (splitAssignment(value)) {
            case Some((key, pairValue)) where !key.isEmpty() => pairs.add((key, pairValue))
            case _ => invalid.add(tr("`${line}`: expected `NAME=VALUE`", "`${line}`：应为 `NAME=VALUE`"))
        }
    }
}

private func splitAssignment(text: String): ?(String, String) {
    let index = text.indexOf("=") ?? return None
    return (text[0..index], text[index + 1..])
}

private func splitKind(value: String, kinds: HashSet<String>): ?(String, String) {
    let (kind, name) = splitAssignment(value) ?? return None
    if (!kinds.contains(kind) || name.isEmpty()) {
        return None
    }
    return (kind, name)
}

func parseBuildScriptOutput(text: String): BuildScriptOutput {
    let output = BuildScriptOutput()
    for (line in text.split("\n")) {
        output.addLine(line)
    }
    return output
}

// `DEP_<LINKS>_<KEY>`: upper case, every non-alphanumeric character becomes `_`.
func depMetadataName(links: String, key: String): String {
    return "DEP_${envIdentifier(links)}_${envIdentifier(key)}"
}

private func envIdentifier(text: String): String {
    let sb = StringBuilder()
    for (c in text.runes()) {
        sb.append(if (c.isAsciiLetter() || c.isAsciiNumber()) { c.toAsciiUpperCase() } else { r'_' })
    }
    return sb.toString()
}

// The `CJPM_CFG_TARGET_*` view of a target triple.
struct BuildScriptTarget {
    let os: String
    let arch: String
    let env: String

    init(triple: String) {
        let text = triple.toAsciiLower()
        let machine = text[..(text.indexOf("-") ?? text.size)]
        this.arch = match (machine) {
            case "arm64" => "aarch64"
            case "amd64" | "x64" => "x86_64"
            case name where name.startsWith("aarch64") => "aarch64"
            case name where name.startsWith("arm") => "arm"
            case name where name.startsWith("wasm32") => "wasm32"
            case name => name
        }
        let system = text.removePrefix(machine)
        this.os = if (system.contains("android")) {
            "android"
        } else if (system.contains("ohos")) {
            "ohos"
        } else if (system.contains("ios")) {
            "ios"
        } else if (system.contains("darwin") || system.contains("macos")) {
            "macos"
        } else if (system.contains("windows") || system.contains("mingw")) {
            "windows"
        } else if (system.contains("wasi")) {
            "wasi"
        } else if (system.contains("linux")) {
            "linux"
        } else {
            "none"
        }
        this.env = match (this.os) {
            case "windows" => if (system.contains("msvc")) { "msvc" } else { "mingw" }
            case "linux" =>
                if (system.contains("musl")) {
                    "musl"
                } else if (system.contains("gnu")) {
                    "gnu"
                } else {
                    ""
                }
            case "ios" => if (system.contains("sim")) { "sim" } else { "" }
            case _ => ""
        }
    }

    prop isWindows: Bool {
        get() { os == "windows" }
    }

    prop isUnix: Bool {
        get() {
            match (os) {
                case "linux" | "macos" | "ios" | "android" | "ohos" => true
                case _ => false
            }
        }
    }

    prop family: String {
        get() {
            if (isWindows) {
                "windows"
            } else if (isUnix) {
                "unix"
            } else if (arch == "wasm32") {
                "wasm"
            } else {
                ""
            }
        }
    }

    prop pointerWidth: String {
        get() {
            match (arch) {
                case "arm" | "wasm32" | "i686" | "i386" | "riscv32" => "32"
                case _ => "64"
            }
        }
    }
}

// What a build script gets to know about the package and the build, see `toEnv`.
class BuildScriptInputs {
    var outDir = ""
    var targetDir = ""
    var target = ""
    var host = ""
    var numJobs = "1"
    var optLevel = "0"
    var isDebug = false
    var manifestDir = ""
    var links = ""
    var pkgName = ""
    var pkgVersion = ""
    var cjc = ""
    var ar = ""
    var sdkRoot = ""
    // (links, key, value) of the direct dependencies.
    let depMetadata = ArrayList<(String, String, String)>()

    func toEnv(): ArrayList<(String, String)> {
        let triple = BuildScriptTarget(target)
        let env = ArrayList<(String, String)>()
        env.add(("OUT_DIR", outDir))
        env.add(("CJPM_TARGET_DIR", targetDir))
        env.add(("TARGET", target))
        env.add(("HOST", host))
        env.add(("NUM_JOBS", numJobs))
        env.add(("OPT_LEVEL", optLevel))
        env.add(("DEBUG", isDebug.toString()))
        env.add(("PROFILE", if (isDebug) { "debug" } else { "release" }))
        env.add(("CJPM_MANIFEST_DIR", manifestDir))
        if (!links.isEmpty()) {
            env.add(("CJPM_MANIFEST_LINKS", links))
        }
        env.add(("CJPM_PKG_NAME", pkgName))
        env.add(("CJPM_PKG_VERSION", pkgVersion))
        env.add(("CJPM_CJC", cjc))
        if (!ar.isEmpty()) {
            env.add(("CJPM_AR", ar))
        }
        env.add(("CJPM_SDK_ROOT", sdkRoot))
        env.add(("CJPM_CFG_TARGET_OS", triple.os))
        env.add(("CJPM_CFG_TARGET_ARCH", triple.arch))
        env.add(("CJPM_CFG_TARGET_ENV", triple.env))
        env.add(("CJPM_CFG_TARGET_FAMILY", triple.family))
        env.add(("CJPM_CFG_TARGET_POINTER_WIDTH", triple.pointerWidth))
        if (triple.isUnix) {
            env.add(("CJPM_CFG_UNIX", "1"))
        }
        if (triple.isWindows) {
            env.add(("CJPM_CFG_WINDOWS", "1"))
        }
        for ((depLinks, key, value) in depMetadata) {
            env.add((depMetadataName(depLinks, key), value))
        }
        return env
    }
}

// The optimization level as seen by the script: the command line wins over `compile-option`.
func buildScriptOptLevel(cliLevel: ?String, compileOption: String, isDebug: Bool): String {
    if (let Some(level) <- cliLevel) {
        return level
    }
    var level = if (isDebug) { "0" } else { "2" }
    let options = extractOptionByString(compileOption).iterator()
    while (let Some(option) <- options.next()) {
        if (CJC_STRING_OPTIONS.contains(option)) {
            options.next()
        } else if (isOptimizationOption(option)) {
            level = if (option == "-O") { "1" } else { option[2..] }
        }
    }
    return level
}

// One executable script together with the environment it is run in.
class BuildScriptContext {
    let moduleName: String
    let manifestDir: String
    let scriptPath: String
    let scriptExe: String
    let links: String
    let outDir: String
    let env: ArrayList<(String, String)>
    // Output directories which must not count as package content.
    let watchExcludes = HashSet<String>()
    var isVerbose = false

    init(moduleName!: String, manifestDir!: String, scriptPath!: String, scriptExe!: String, links!: String,
        outDir!: String, env!: ArrayList<(String, String)>) {
        this.moduleName = moduleName
        this.manifestDir = manifestDir
        this.scriptPath = scriptPath
        this.scriptExe = scriptExe
        this.links = links
        this.outDir = outDir
        this.env = env
    }

    prop recordPath: String {
        get() { Path(outDir).join(BUILD_SCRIPT_RECORD).toString() }
    }

    // Inputs owned by cjpm. NUM_JOBS only affects speed and therefore never causes a rerun.
    func fingerprintInputs(): ArrayList<String> {
        let inputs = ArrayList<String>(["script=${stampFile(scriptExe)}"])
        for ((name, value) in env where name != "NUM_JOBS") {
            inputs.add("${name}=${value}")
        }
        return inputs
    }

    func stampWatched(path: String): String {
        let full = resolveAgainst(manifestDir, path)
        // The script itself is renamed while cjpm compiles the package it lives in.
        if (full == scriptPath && !exists(full)) {
            return stampFile(full + ".bak")
        }
        return stampTree(full, HashSet<String>())
    }

    // Default watch when the script prints no rerun directive: every file of the package.
    func stampPackage(): String {
        let entries = ArrayList<String>()
        collectPackageFiles(manifestDir, entries)
        return summarize(entries)
    }

    private func collectPackageFiles(dir: String, entries: ArrayList<String>): Unit {
        for (item in Directory.readFrom(dir)) {
            let path = item.path.toString()
            if (item.isSymbolicLink()) {
                entries.add("${path}|${stampFile(path)}")
            } else if (item.isDirectory()) {
                if (!isOutputDirectory(dir, item.name, path) && !exists(Path(path).join("cjpm.toml"))) {
                    collectPackageFiles(path, entries)
                }
            } else if (item.name != "cjpm.lock") {
                let name = if (path == scriptPath + ".bak") { scriptPath } else { path }
                entries.add("${name}|${stampFile(path)}")
            }
        }
    }

    private func isOutputDirectory(parent: String, name: String, path: String): Bool {
        if (name == ".git" || name == BUILD_SCRIPT_DIR || (parent == manifestDir && name == "target")) {
            return true
        }
        return watchExcludes.contains(path)
    }
}

func resolveAgainst(base: String, path: String): String {
    if (Path(path).isAbsolute()) {
        return path
    }
    return Path(base).join(path).normalize().toString()
}

private func summarize(entries: ArrayList<String>): String {
    sort(entries)
    return "n${entries.size}:${String.join(entries.toArray(), delimiter: "\n").hashCode()}"
}

// An unreadable path is "missing", which is never up to date.
func stampFile(path: String): String {
    try {
        let info = FileInfo(path)
        let stamp = "f${info.size}:${info.lastModificationTime.toUnixTimeStamp().toSeconds()}"
        if (!info.isRegular()) {
            return stamp
        }
        // A same-size rewrite can keep the whole-second mtime. Stream every regular file.
        let hash = hashArtifactFile(info.path) ?? return "missing"
        return "${stamp}:${hash}"
    } catch (_: Exception) {
        return "missing"
    }
}

private func stampTree(path: String, visited: HashSet<String>): String {
    if (!directoryExists(path)) {
        return stampFile(path)
    }
    // Directory.readFrom rejects symbolic links, so list the directory they point to.
    let directory = getCanonicalPath(path)
    if (!visited.add(directory)) {
        return "visited"
    }
    let entries = ArrayList<String>()
    try {
        for (item in Directory.readFrom(directory)) {
            let child = item.path.toString()
            entries.add("${child}|${stampTree(child, visited)}")
        }
    } catch (_: FSException) {
        return "missing"
    }
    return summarize(entries)
}

// The cached result of the previous run, stored as OUT_DIR/.cjpm-build-out.json.
class BuildScriptRecord {
    let inputs = ArrayList<String>()
    // Empty unless the whole package is watched.
    var packageStamp = ""
    let paths = ArrayList<(String, String)>()
    let envs = ArrayList<(String, ?String)>()
    let directives = ArrayList<String>()

    static func create(context: BuildScriptContext, output: BuildScriptOutput): BuildScriptRecord {
        let record = BuildScriptRecord()
        record.inputs.add(all: context.fingerprintInputs())
        record.directives.add(all: output.directives)
        for (path in output.rerunPaths) {
            record.paths.add((path, context.stampWatched(path)))
        }
        for (name in output.rerunEnvs) {
            record.envs.add((name, getVariable(name)))
        }
        if (!output.hasRerunDirective()) {
            record.packageStamp = context.stampPackage()
        }
        return record
    }

    // None when the previous run is still valid, otherwise what made it stale.
    func staleReason(context: BuildScriptContext): ?String {
        let current = context.fingerprintInputs()
        if (current.size != inputs.size) {
            return "build environment"
        }
        for (i in 0..current.size where current[i] != inputs[i]) {
            return (splitAssignment(current[i]) ?? (current[i], ""))[0]
        }
        for ((name, value) in envs) {
            if (getVariable(name) != value) {
                return name
            }
        }
        for ((path, stamp) in paths) {
            if (stamp == "missing" || context.stampWatched(path) != stamp) {
                return path
            }
        }
        if (!packageStamp.isEmpty() && context.stampPackage() != packageStamp) {
            return context.manifestDir
        }
        return None
    }

    func save(path: String): Unit {
        let root = JsonObject()
        root.put("version", JsonString(BUILD_SCRIPT_RECORD_VERSION))
        root.put("inputs", stringArray(inputs))
        root.put("package", JsonString(packageStamp))
        let pathArray = JsonArray()
        for ((name, stamp) in paths) {
            pathArray.add(stringArray(ArrayList<String>([name, stamp])))
        }
        root.put("rerun-if-changed", pathArray)
        let envArray = JsonArray()
        for ((name, value) in envs) {
            // An unset variable differs from an empty one.
            envArray.add(stringArray(match (value) {
                case Some(text) => ArrayList<String>([name, text])
                case None => ArrayList<String>([name])
            }))
        }
        root.put("rerun-if-env-changed", envArray)
        root.put("directives", stringArray(directives))
        File.writeTo(path, root.toJsonString().toArray())
    }

    // An absent, damaged or outdated record simply means that the script has to run.
    static func load(path: String): ?BuildScriptRecord {
        if (!fileExists(path)) {
            return None
        }
        try {
            let root = JsonValue.fromStr(String.fromUtf8(File.readFrom(path))).asObject()
            if (root["version"].asString().getValue() != BUILD_SCRIPT_RECORD_VERSION) {
                return None
            }
            let record = BuildScriptRecord()
            record.inputs.add(all: readStrings(root["inputs"]))
            record.packageStamp = root["package"].asString().getValue()
            for (item in root["rerun-if-changed"].asArray().getItems()) {
                let pair = readStrings(item)
                record.paths.add((pair[0], pair[1]))
            }
            for (item in root["rerun-if-env-changed"].asArray().getItems()) {
                let pair = readStrings(item)
                record.envs.add((pair[0], pair.get(1)))
            }
            record.directives.add(all: readStrings(root["directives"]))
            return record
        } catch (_: Exception) {
            return None
        }
    }

    private static func stringArray(items: ArrayList<String>): JsonArray {
        let array = JsonArray()
        for (item in items) {
            array.add(JsonString(item))
        }
        return array
    }

    private static func readStrings(value: JsonValue): ArrayList<String> {
        let items = ArrayList<String>()
        for (item in value.asArray().getItems()) {
            items.add(item.asString().getValue())
        }
        return items
    }
}

private func printBuildScriptWarnings(context: BuildScriptContext, output: BuildScriptOutput): Unit {
    for (message in output.warnings) {
        eprintln(tr("Warning: ${context.moduleName}: ${message}", "警告：${context.moduleName}：${message}"))
    }
    if (context.links.isEmpty() && !output.metadata.isEmpty()) {
        eprintln(tr("Warning: ${context.moduleName}: `cjpm::metadata` is ignored because `[package] links` is not set",
            "警告：${context.moduleName}：未设置 `[package] links`，忽略 `cjpm::metadata`"))
    }
}

// Report `cjpm::error` and malformed directives. Returns false when the build has to stop.
func reportBuildScriptErrors(moduleName: String, output: BuildScriptOutput): Bool {
    for (message in output.errors) {
        eprintln(tr("Error: ${moduleName}: ${message}", "错误：${moduleName}：${message}"))
    }
    for (message in output.invalid) {
        eprintln(tr("Error: ${moduleName}: invalid build script directive ${message}",
            "错误：${moduleName}：无效的构建脚本指令 ${message}"))
    }
    return output.errors.isEmpty() && output.invalid.isEmpty()
}

/**
 * Bring the directives of one package up to date. `run` executes the compiled script with the given
 * environment and returns (success, stdout, stderr); it is not called when the previous run is still valid.
 * Returns None after the failure has been reported.
 */
func executeBuildScript(context: BuildScriptContext,
    run: (ArrayList<(String, String)>) -> (Bool, String, String)): ?BuildScriptOutput {
    if (let Some(record) <- BuildScriptRecord.load(context.recordPath)) {
        match (record.staleReason(context)) {
            case None =>
                if (context.isVerbose) {
                    println(tr("Build script of `${context.moduleName}` is up to date",
                        "`${context.moduleName}` 的构建脚本无需重新执行"))
                }
                let output = parseBuildScriptOutput(String.join(record.directives.toArray(), delimiter: "\n"))
                printBuildScriptWarnings(context, output)
                return finishOutput(context, output)
            case Some(reason) =>
                if (context.isVerbose) {
                    println(tr("Rerun build script of `${context.moduleName}`: `${reason}` changed",
                        "重新执行 `${context.moduleName}` 的构建脚本：`${reason}` 已变更"))
                }
        }
    }
    // A failed run must not leave a record which looks valid.
    if (!createDirectory(context.outDir) || !deleteFile(context.recordPath)) {
        return None
    }

    let (success, stdout, stderr) = run(context.env)
    let output = parseBuildScriptOutput(stdout)
    printBuildScriptWarnings(context, output)
    if (!reportBuildScriptErrors(context.moduleName, output)) {
        return None
    }
    if (!success) {
        eprintln(stderr)
        eprintln(tr("Error: failed to run build script of `${context.moduleName}` in path ${context.manifestDir}",
            "错误：在路径 ${context.manifestDir} 中执行 `${context.moduleName}` 的构建脚本失败"))
        return None
    }
    try {
        BuildScriptRecord.create(context, output).save(context.recordPath)
    } catch (e: Exception) {
        eprintln(tr("Error: failed to write ${context.recordPath}: ${e.message}",
            "错误：写入 ${context.recordPath} 失败：${e.message}"))
        return None
    }
    return finishOutput(context, output)
}

func finishOutput(context: BuildScriptContext, output: BuildScriptOutput): BuildScriptOutput {
    output.links = context.links
    output.outDir = context.outDir
    output.runStamp = stampFile(context.recordPath)
    for (i in 0..output.linkSearches.size) {
        let (kind, path) = output.linkSearches[i]
        output.linkSearches[i] = (kind, resolveAgainst(context.manifestDir, path))
    }
    return output
}

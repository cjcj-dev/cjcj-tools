// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.fs.*
import std.io.ByteBuffer
import std.regex.*
import stdx.serialization.serialization.*
import stdx.encoding.json.*
import stdx.compress.*
import stdx.compress.tar.{TarEntryType, TarReader}
import stdx.compress.zlib.{DecompressInputStream, WrapType}
import cjpm.util.tr
import cjpm.config.*
import stdx.crypto.common.CryptoException

let README_FILE = "README.md"
let README_ZH_FILE = "README_zh.md"
let META_DATA_FILE = "meta-data.json"

/*
 * Make tarball of current module for publish
 *
 * STEPS:
 * 1. Verify configuration in cjpm.toml;
 * 2. Run 'cjpm build/test' to verify module;
 * 3. Run cjlint for source code;
 * 4. Make tarball, excluding specific files.
 */
public func doBundle(bundleConfig: BundleConfig): Bool {
    printBundle(tr("cjpm bundle: start bundling...", "cjpm bundle：开始打包……"), bundleConfig.isVerbose)

    let tomlInfo: TomlInfo = loadModuleFile(DIR_CURRENT) ?? return false
    printBundle(tr("cjpm bundle: checking related configuration of current module...",
        "cjpm bundle：正在检查当前模块的相关配置……"), bundleConfig.isVerbose)

    // verify some configuration
    if (!verifyBundleToml(tomlInfo)) {
        return false
    }

    // make and check meta-data
    let metaData = MetaData(
        tomlInfo.pkg.organization,
        tomlInfo.pkg.name,
        tomlInfo.pkg.version,
        tomlInfo.pkg.description,
        "src",
        tomlInfo.pkg.outputType == OutputType.Exe,
        tomlInfo.pkg.authors,
        tomlInfo.pkg.repositroy,
        tomlInfo.pkg.homepage,
        tomlInfo.pkg.documentation,
        tomlInfo.pkg.tag,
        tomlInfo.pkg.category,
        tomlInfo.pkg.license,
        tomlInfo.pkg.cjcVersion,
        ArtifactIndex(
            tomlInfo.pkg.organization,
            tomlInfo.pkg.name,
            tomlInfo.pkg.version,
            ArrayList<IndexDep>(),
            ArrayList<IndexDep>(),
            ArrayList<IndexDep>(),
            "",
            false,
            tomlInfo.pkg.cjcVersion,
            INDEX_VERSION_BYTE
        ),
        META_DATA_VERSION_BYTE
    )
    if (!metaData.checkMetaData(tomlInfo)) {
        return false
    }

    // Verify build/test
    printBundle(tr("cjpm bundle: checking build and test...", "cjpm bundle：正在检查构建和测试……"), bundleConfig.isVerbose)
    if (!checkBuildTest(bundleConfig, tomlInfo)) {
        return false
    }

    // Verify cjlint rules
    printBundle(tr("cjpm bundle: checking lint warnings...", "cjpm bundle：正在检查 lint 告警……"), bundleConfig.isVerbose)
    if (bundleConfig.isLint && !doLint(tomlInfo, bundleConfig.isVerbose)) {
        return false
    }

    // make tarball
    return makeTarball(bundleConfig, tomlInfo, metaData)
}

/*
 * Verify configuration in cjpm.toml
 *
 * 1. Workspace cannot be bundled and published;
 * 2. Readme.md is necessary;
 * 3. All types of dependencies should be in central repository.
 */
func verifyBundleToml(tomlInfo: TomlInfo): Bool {
    if (tomlInfo.isWorkSpaceConfig) {
        eprintln(tr("Error: cannot bundle a workspace", "错误：无法打包工作空间"))
        return false
    }

    // check readme
    if (!verifyReadme()) {
        eprintln(tr("Error: a valid artifact should contain a README.md or README_zh.md in root directory",
            "错误：有效的制品应在根目录包含 README.md 或 README_zh.md"))
        return false
    }

    // check description
    if (tomlInfo.pkg.description.isEmpty()) {
        println(tr("Error: a valid artifact should have a description in field 'package.description'",
            "错误：有效的制品应在 'package.description' 字段中提供描述"))
        return false
    }

    return true
}

/*
 * Ensure that published module can be successfully built or tested
 *
 * 1. Run 'cjpm test', except for --skip-test;
 * 2. Run 'cjpm build -i' when --skip-test or when output-type is 'executable'.
 */
func checkBuildTest(bundleConfig: BundleConfig, tomlInfo: TomlInfo): Bool {
    // cjpm clean
    if (!doClean(DIR_CURRENT, "", false)) {
        return false
    }

    // cjpm test
    if (bundleConfig.isTest) {
        let testConfig = TestConfig()
        testConfig.isVerbose = bundleConfig.isVerbose
        if (!doTest(Array<String>(), testConfig)) {
            eprintln(tr("Error: running 'cjpm test' failed", "错误：运行 'cjpm test' 失败"))
            return false
        }
    }

    // cjpm build -i
    if (!bundleConfig.isTest || tomlInfo.pkg.outputType == OutputType.Exe) {
        let buildConfig = BuildConfig()
        buildConfig.isVerbose = bundleConfig.isVerbose
        buildConfig.isIncremental = true
        buildConfig.globalConfig.isPureBuild = true
        if (!doBuild(buildConfig)) {
            eprintln(tr("Error: running 'cjpm build -i' failed", "错误：运行 'cjpm build -i' 失败"))
            return false
        }
    }

    return true
}

/*
 * Make tar.gz of current module, and renamed as name.cjp
 *
 * 1. File list: files in 'include' and not in 'exclude';
 * 2. Make tarball;
 * 3. Save tarball and meta-data.
 */
func makeTarball(bundleConfig: BundleConfig, tomlInfo: TomlInfo, metaData: MetaData): Bool {
    bundleConfig.currentDir = getCanonicalPath(DIR_CURRENT)
    bundleConfig.targetDir = getOriginTargetDirectory(TARGET, DIR_CURRENT, "", tomlInfo.pkg.targetDir, true) ?? return false
    bundleConfig.scriptDir = getScriptDirectory(BUILD_SCRIPT_DIR, bundleConfig.currentDir, tomlInfo.pkg.scriptDir, false) ?? return false

    // make tarball
    printBundle(tr("cjpm bundle: making tarball of source code...", "cjpm bundle：正在生成源码压缩包……"), bundleConfig.isVerbose)
    if (!compressCjp(bundleConfig, tomlInfo, metaData)) {
        return false
    }

    // write meta-data
    printBundle(tr("cjpm bundle: making meta-data of source code...", "cjpm bundle：正在生成源码元数据……"), bundleConfig.isVerbose)
    let metaDataJson = metaData.serialize().toJson().toJsonString()
    try {
        File.writeTo(Path(bundleConfig.targetDir).join(META_DATA_FILE), metaDataJson.toArray())
    } catch (e: Exception) {
        eprintln(e.message)
        eprintln(tr("Error: failed to make ${META_DATA_FILE}", "错误：生成 ${META_DATA_FILE} 失败"))
        return false
    }

    return true
}

/*
 * compress files in specific file list
 */
func compressCjp(bundleConfig: BundleConfig, tomlInfo: TomlInfo, metaData: MetaData): Bool {
    // get file list
    let fileSet = HashSet<String>()
    getBundleFileList(DIR_CURRENT, fileSet, bundleConfig, tomlInfo)

    // compress
    let tarPath = getPath(bundleConfig.targetDir, "${tomlInfo.pkg.name}-${tomlInfo.pkg.version}.cjp")
    let targetCopyDir = Path(bundleConfig.targetDir).join("${tomlInfo.pkg.name}-${tomlInfo.pkg.version}").toString()

    try {
        for (filePath in fileSet) {
            if (!createDirectory(targetCopyDir + Path(filePath).parent.toString().removePrefix(bundleConfig.currentDir))) {
                return false
            }
            copy(filePath, to: targetCopyDir + filePath.removePrefix(bundleConfig.currentDir), overwrite: true)
        }
        TarGzip.archive(
            fromDir: targetCopyDir,
            destFile: tarPath,
            includeBaseDirectory: true
        )
    } catch (e: Exception) {
        eprintln(e.message)
        eprintln(tr("Error: failed to make tarball for current module", "错误：为当前模块生成压缩包失败"))
        return false
    } finally {
        deleteDirectory(targetCopyDir)
    }

    // generate check sum
    try {
        if (!metaData.index.genFileCheckSum(tarPath)) {
            eprintln("Error: failed to generate check-sum of artifact package '${tarPath}")
            return false
        }
    } catch (e: CryptoException) { 
        eprintln(tr("Error: ${e.message}", "错误：${e.message}"))
        eprintln(tr("Error: please ensure that openssl has been correctly installed and configured according to the \"Usage Instruction\" section of the documentation",
            "错误：请确认已按照文档中“使用说明”一节正确安装并配置 openssl"))
        return false
    } catch (e: Exception) {
        eprintln(tr("Error: ${e.message}", "错误：${e.message}"))
        eprintln("Error: failed to generate check-sum of artifact package '${tarPath}")
        return false
    }

    return true
}

/*
 * Get file list that should be bundled. Conditions are:
 * 1. cjpm.toml and README.md will always be bundled;
 * 2. Binary files should not be bundled;
 * 3. Files matched with any rules in 'package.exclude' should not be bundled;
 * 4. Files matched with any rules in 'package.include' should be bundled; if 'package.include' is empty, all files will be matched;
 * 5. cjpm.lock, cangjie-repo.toml, target directory and script-cache directory should not be bundled.
 */
func getBundleFileList(dir: String, fileSet: HashSet<String>, bundleConfig: BundleConfig, tomlInfo: TomlInfo): Unit {
    // deal with files
    for (fileInfo in getFileList(dir)) {
        // hidden check
        if (fileInfo.isHidden()) {
            continue
        }

        // binary check
        if (isBinary(fileInfo)) {
            continue
        }

        let fileCanonicalPath = getCanonicalPath(fileInfo.path.toString())
        let fileRelativePath = fileCanonicalPath.
            removePrefix(bundleConfig.currentDir).
            removePrefix(PATH_SPLIT_CHAR).
            replace("\\", "/")

        if (shouldBundlePath(fileRelativePath, tomlInfo)) {
            fileSet.add(fileCanonicalPath)
        }
    }

    // deal with directories
    for (dirInfo in getDirectoryList(dir)) {
        if (dirInfo.isHidden()) {
            continue
        }

        let dirPath = getCanonicalPath(dirInfo.path.toString())
        if ((dirPath == bundleConfig.targetDir) || (dirPath == bundleConfig.scriptDir) ||
            (dirPath == getCanonicalPath(FINAL_CJPM_CONFIG_INFO.repository[REPO_CACHE_NAME].path))) {
            continue
        }
        getBundleFileList(dirPath, fileSet, bundleConfig, tomlInfo)
    }
}

func shouldBundlePath(fileRelativePath: String, tomlInfo: TomlInfo): Bool {
    // cjpm.toml and README.md
    if ((fileRelativePath == CONFIG_FILE_NAME) || (fileRelativePath == README_FILE) || (fileRelativePath == README_ZH_FILE)) {
        return true
    }

    // cjpm.lock && cangjie-repo.toml
    if ((fileRelativePath == LOCK_FILE_NAME) || (fileRelativePath == REPO_CONFIG_FILE_NAME)) {
        return false
    }

    // include check
    var isInclude = false
    if (tomlInfo.pkg.includeRules.isEmpty()) {
        isInclude = true
    } else {
        for (rule in tomlInfo.pkg.includeRules) {
            if (isPathIncluded(fileRelativePath, rule)) {
                isInclude = true
                break
            }
        }
    }
    
    if (!isInclude) {
        return false
    }

    // exclude check
    for (rule in tomlInfo.pkg.excludeRules) {
        if (isPathIncluded(fileRelativePath, rule)) {
            return false
        }
    }

    return true
}

/*
 * Verify binary files
 * Judgement: files with letter '0x00' in it
 */
func isBinary(fileInfo: FileInfo): Bool {
    try {
        let fileArr: Array<Byte> = File.readFrom(fileInfo.path)
        return fileArr.contains(0x00)
    } catch (_: Exception) {
        return true
    }
}

/*
 * Normalize bundle include/exclude rules before pattern matching.
 * Path.normalize() collapses redundant separators, removes '.' segments,
 * and resolves '..' without io; glob metacharacters are kept as literal path
 * characters. Trailing '/' is restored when the original rule had one, since
 * normalize() strips trailing separators.
 */
func normalizeBundleRule(rule: String): String {
    let trimmed = rule.trimAscii()
    if (trimmed.isEmpty()) {
        return trimmed
    }

    let hadTrailingSlash = trimmed.endsWith("/")
    var normalized = Path(trimmed.replace("\\", "/")).normalize().toString().replace("\\", "/")

    if (hadTrailingSlash && !normalized.endsWith("/")) {
        normalized += "/"
    }
    return normalized
}

/*
 * Check whether a relative file path matches an include/exclude glob rule.
 * 'path' must use forward slashes; the rule is normalized before glob-to-regex
 * conversion.
 */
func isPathIncluded(path: String, rule: String): Bool {
    if (rule.isEmpty() || rule.startsWith("#")) {
        return false
    }

    var regexRule = ""
    var processedpattern = normalizeBundleRule(rule)

    // process rules start with '/'
    if (processedpattern.startsWith("/")) {
        regexRule = "^"
        processedpattern = processedpattern[1..]
    } else if (processedpattern.startsWith("./")) {
        regexRule = "^"
        while (processedpattern.startsWith("./")) {
            processedpattern = processedpattern.removePrefix("./")
        }
    } else {
        regexRule = "^(.*/)?"
    }

    // Rules like "./", "././" normalize to empty or "." and mean the entire project tree.
    if (processedpattern.isEmpty() || processedpattern == ".") {
        return Regex("^.*$").matches(path)
    }

    let pattern = processedpattern.toRuneArray()
    var i = 0
    while (i < pattern.size) {
        let ch = pattern[i]

        match (ch) {
            case r'*' =>
                if (i + 1 < pattern.size && pattern[i + 1] == r'*') {
                    // deal with '**'
                    if (i + 2 < pattern.size && pattern[i + 2] == r'/') {
                        // deal with '/**/'
                        regexRule += "(.*/)?"
                        i += 2
                    } else {
                        // deal with '**/'
                        regexRule += ".*"
                        i += 1
                    }
                } else {
                    regexRule += "[^/]*"
                }
            case r'?' =>
                regexRule += "[^/]"
            case r'[' =>
                while (i < pattern.size && pattern[i] != r']') {
                    regexRule += "${pattern[i]}"
                    i += 1
                }
                if (i < pattern.size) {
                    regexRule += "]"
                }
            case r'.' => regexRule += "\\${ch}"
            case r'+' => regexRule += "\\${ch}"
            case r'^' => regexRule += "\\${ch}"
            case r'$' => regexRule += "\\${ch}"
            case r'|' => regexRule += "\\${ch}"
            case r'{' => regexRule += "\\${ch}"
            case r'}' => regexRule += "\\${ch}"
            case r'(' => regexRule += "\\${ch}"
            case r')' => regexRule += "\\${ch}"
            case r'\\' => regexRule += "\\${ch}"
            case _ =>
                regexRule += "${ch}"
        }

        i += 1
    }

    if (processedpattern.endsWith("/")) {
        regexRule += ".*$"
    } else {
        regexRule += "(/.*)?$"
    }

    return Regex(regexRule, [RegexFlag.Unicode]).matches(path)
}

func printBundle(logStr: String, isVerbose: Bool): Unit {
    if (isVerbose) {
        println(logStr)
    }
}

func verifyReadme(): Bool {
    let root = Path(DIR_CURRENT)
    if (fileExistsWithExactName(root.join(README_FILE))) {
        return true
    }
    return fileExistsWithExactName(root.join(README_ZH_FILE))
}

// Limit diagnostics to printable, single-line text, even for invalid archive names.
private func cjpEntryLabel(name: String, kind: TarEntryType): String {
    let label = StringBuilder()
    for (c in name.runes()) {
        if (label.size >= 96) {
            label.append("...")
            break
        }
        label.append(if (c >= r' ' && c <= r'~' && c != r'\'') { c } else { r'?' })
    }
    return "'${label.toString()}' (${kind})"
}

private func validCjpPath(name: String, packageDir: Path, staging: Path): Bool {
    if (name.isEmpty() || name.contains("\\") || name.contains(":") || name.contains("\0") ||
        !Path(name).isRelative() || name.split("/").iterator().any({part => part == ".."})) {
        return false
    }
    let target = staging.join(name).normalize().toString()
    let root = packageDir.toString()
    return target == root || target.startsWith(root + Path.Separator)
}

/**
 * Validate the entire source package before extraction.
 * @throws Exception if an archive entry has an invalid path or an unsupported type.
 */
private func checkCjpEntries(buffer: Array<UInt8>, staging: Path, packageName: String): Unit {
    let packageDir = staging.join(packageName).normalize()
    let gzip = DecompressInputStream(ByteBuffer(buffer), wrap: GzipFormat)
    let entries = TarReader(gzip)
    try {
        for (entry in entries) {
            if (!validCjpPath(entry.name, packageDir, staging)) {
                throw Exception("Invalid cjp entry path: ${cjpEntryLabel(entry.name, entry.entryType)}")
            }
            match (entry.entryType) {
                case TarEntryType.Directory | TarEntryType.RegularFile |
                    TarEntryType.V7RegularFile | TarEntryType.ContiguousFile => continue
                case _ =>
                    let reason = if (entry.entryType == TarEntryType.Symlink) {
                        "Symbolic links are not allowed in cjp packages"
                    } else {
                        "Unsupported entry type in cjp package"
                    }
                    throw Exception("${reason}: ${cjpEntryLabel(entry.name, entry.entryType)}")
            }
        }
    } finally {
        gzip.close()
    }
}

// uncompress cjp package
func uncompressCjp(org: String, name: String, version: String, buffer: Array<UInt8>, localRepo: String): (Bool, String) {
    // prepare temp directory
    let finalDirName = "${name}-${version}"
    let repositoryTempPath = Path(localRepo).join("source").
        join(if (org.isEmpty()) { "default" } else { org }).
        join("temp-${finalDirName}").
        toString()
    let packageDir = Path(repositoryTempPath).join(finalDirName)
    try {
        // prepare base directory
        let ready = if (deleteDirectory(repositoryTempPath)) { createDirectory(repositoryTempPath) } else { false }
        if (!ready) {
            return (false, "${finalDirName} load failed with error while uncompressing and saving repository cache")
        }

        let staging = canonicalize(Path(repositoryTempPath))
        checkCjpEntries(buffer, staging, finalDirName)
        TarGzip.extract(fromStream: ByteBuffer(buffer), destDir: repositoryTempPath, overwrite: false)
        if (!FileInfo(packageDir).isDirectory() || canonicalize(packageDir).parent != staging) {
            return (false, tr("${finalDirName} load failed with incorrect content in cjp package",
                "${finalDirName} 加载失败：cjp 包内容不正确"))
        }
        // An explicit update may refresh the same version. Keep the old cache until validation succeeds.
        let finalRepositoryPath = Path(repositoryTempPath).parent.join(finalDirName)
        if (directoryExists(finalRepositoryPath.toString()) && !deleteDirectory(finalRepositoryPath.toString())) {
            return (false, "${finalDirName} load failed while replacing repository cache")
        }
        rename(packageDir, to: finalRepositoryPath, overwrite: true)
        return (true, tr("${finalDirName} load success", "${finalDirName} 加载成功"))
    } catch (e: Exception) {
        eprintln(e.message)
        return (false, "${finalDirName} load failed with error while uncompressing and saving repository cache")
    } finally {
        // delete temp directory
        deleteDirectory(repositoryTempPath)
    }
}

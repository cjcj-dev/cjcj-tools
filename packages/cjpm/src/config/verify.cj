// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.config

import std.collection.*
import std.convert.*
import std.regex.*
import std.fs.*

import cjpm.util.tr
import cjpm.util.Result

// Regexp root package name.
let EXAMPLE_ROOT_PACKAGE_NAME: String = "cjDemo"
let EXAMPLE_ORG_NAME: String = "cjOrg"
let EXAMPLE_NAME_WITH_ORG: String = "cjOrg::cjDemo"
let EXAMPLE_ENV_NAME: String = "CJ_ENV_NAME"
// Basic string for version.
let FORMAT_OF_VERSION: String = "(([1-9][0-9]+)|[0-9])\\.(([1-9][0-9]+)|[0-9])\\.(([1-9][0-9]+)|[0-9])"
// Regexp version.
public let REGEXP_VERSION: String = "^${FORMAT_OF_VERSION}\\z"
let EXAMPLE_MODULE_VERSION: String = "1.0.0"
// Regexp repo-dependency require.
let REGEXP_REQUIRE_UNIT: String = "((${FORMAT_OF_VERSION})|((\\(|([\\(\\[]\\s*${FORMAT_OF_VERSION}))\\s*,\\s*(\\)|(${FORMAT_OF_VERSION}\\s*[\\)\\]]))))"
let REGEXP_DEP_REQUIRE: String = "^(\\s*${REGEXP_REQUIRE_UNIT}\\s*(,\\s*${REGEXP_REQUIRE_UNIT}\\s*)*)$"
// Regexp version.
let REGEXP_NAME_VERSION: String = "^(_*[a-zA-Z][_a-zA-Z0-9]*::)?(_*[a-zA-Z][_a-zA-Z0-9]*)-${FORMAT_OF_VERSION}$"
public let EXAMPLE_NAME_VERSION: String = "cjModDemo-1.0.0"
let EXAMPLE_CJC_VERSION: String = "1.0.0"
// regexp c library name.
let REGEXP_C_LIB_NAME: String = "^[A-Za-z0-9\\._\\-#%\\+,=@\\[\\]\\^\\{\\}~]+$"
// Regexp condition value.
let REGEXP_PKG_VALUE: String = "_*[a-zA-Z][_a-zA-Z0-9]*"
let REGEXP_CONDITON_VALUE: String = "^${REGEXP_PKG_VALUE}\\z"
let REGEXP_FULL_PKG_CONDITION_VALUE: String = "^${REGEXP_PKG_VALUE}(\\.${REGEXP_PKG_VALUE})*$"
let EXAMPLE_CONDITON_VALUE: String = "cfg_1"

// Regexp command injection.
@When[os == "Linux" || os == "macOS"]
let REGEXP_COMMAND_INJECTION = "[|;&$><`!\n\\\\]+"
@When[os == "Windows"]
let REGEXP_COMMAND_INJECTION = "[|;&$><`!\n]+"

// Check root package name in cjpm.toml.
public func nameCheck(text: String, path: String): Bool {
    if (text.size == 0) {
        eprintln(tr("Error: the 'name' field in ${path} can't be empty", "错误：${path} 中的 'name' 字段不能为空"))
        return false
    }
    let matched = Regex(REGEXP_CONDITON_VALUE)
    match (matched.find(text)) {
        case Some(_) => return true
        case None => eprintln(tr("Error: the 'name' field '${text}' in ${path} is wrong, " +
            "the example is '${EXAMPLE_ROOT_PACKAGE_NAME}'",
            "错误：${path} 中的 'name' 字段 '${text}' 不正确，示例：'${EXAMPLE_ROOT_PACKAGE_NAME}'"))
    }
    return false
}

// Check root package organization in cjpm.toml.
public func organizationCheck(text: String, path: String): Bool {
    if (text.size == 0) {
        return true
    }
    let matched = Regex(REGEXP_CONDITON_VALUE)
    match (matched.find(text)) {
        case Some(_) => return true
        case None => eprintln(tr("Error: the 'organization' field '${text}' in ${path} is wrong, " +
            "the example is '${EXAMPLE_ORG_NAME}'",
            "错误：${path} 中的 'organization' 字段 '${text}' 不正确，示例：'${EXAMPLE_ORG_NAME}'"))
    }
    return false
}

// Analyse the package name, split org and name
public func analyzingPackageName(pkgName: String): (String, String) {
    if (pkgName.contains("::")) {
        let tomlNameArr= pkgName.split("::", 2)
        return (tomlNameArr[0], tomlNameArr[tomlNameArr.size - 1])
    }
    return ("", pkgName)
}

public func dependenciesNameCheck(text: String, path: String): Bool {
    let (org, name) = analyzingPackageName(text)
    if (name.size == 0) {
        eprintln(tr("Error: the name of dependency in ${path} can't be empty",
            "错误：${path} 中的依赖名不能为空"))
        return false
    }

    let matched = Regex(REGEXP_CONDITON_VALUE)
    if ((org.isEmpty() || matched.find(org).isSome()) && matched.find(name).isSome()) {
        return true
    }

    eprintln(tr("Error: the name of dependency '${text}' in ${path} is wrong, " +
        "the example is '${EXAMPLE_ROOT_PACKAGE_NAME}' or '${EXAMPLE_NAME_WITH_ORG}'",
        "错误：${path} 中的依赖名 '${text}' 不正确，示例：'${EXAMPLE_ROOT_PACKAGE_NAME}' 或 '${EXAMPLE_NAME_WITH_ORG}'"))
    return false
}

public func keepPkgVisibilityPkgCheck(buildConfig: BuildConfig) {
    if (let Some(keepPkgs) <- buildConfig.keepPkgVisibility) {
        var recordKeepPkgsSet: HashSet<String> = HashSet<String>()
        for (fullName in keepPkgs) {
            // check whether pkg is duplicated within profile.build.lto.keep-pkg-visibility
            if (!recordKeepPkgsSet.contains(fullName)) {
                recordKeepPkgsSet.add(fullName)
            } else {
                println(tr("Warning: The package '${fullName}' is duplicated within " +
                    "field 'profile.build.lto.keep-pkg-visibility'",
                    "警告：包 '${fullName}' 在 'profile.build.lto.keep-pkg-visibility' 字段中重复"))
            }

            // check whether the package is associated with the project
            if (!buildConfig.packageList.all.contains(fullName) && !buildConfig.binDepMap.contains(fullName) &&
                !buildConfig.crossBinDepMap.contains(fullName)) {
                println(tr("Warning: The package '${fullName}' was not in the project, " +
                    "which is specified in field 'profile.build.lto.keep-pkg-visibility'",
                    "警告：'profile.build.lto.keep-pkg-visibility' 字段中指定的包 '${fullName}' 不在项目中"))
            }
        }
    }
}

public func keepPkgVisibilityNameCheck(text: String): Bool {
    let (org, name) = analyzingPackageName(text)
    if (name.size == 0) {
        eprintln(tr("Error: the name of package in field 'profile.build.lto.keep-pkg-visibility' can't be empty",
            "错误：'profile.build.lto.keep-pkg-visibility' 字段中的包名不能为空"))
        return false
    }

    let matched = Regex(REGEXP_FULL_PKG_CONDITION_VALUE)
    if ((org.isEmpty() || matched.find(org).isSome()) && matched.find(name).isSome()) {
        return true
    }

    eprintln(tr("Error: the name of organization or package '${text}' in field 'profile.build.lto.keep-pkg-visibility'" +
        " does not follow naming conventions, " +
        "the example is '${EXAMPLE_ROOT_PACKAGE_NAME}' or '${EXAMPLE_NAME_WITH_ORG}'",
        "错误：'profile.build.lto.keep-pkg-visibility' 字段中的组织名或包名 '${text}' 不符合命名规范，示例：'${EXAMPLE_ROOT_PACKAGE_NAME}' 或 '${EXAMPLE_NAME_WITH_ORG}'"))
    return false
}

// Check initial root package name.
public func nameCheck(text: String): Bool {
    if (text.size == 0) {
        eprintln(tr("Error: the 'name' field can't be empty", "错误：'name' 字段不能为空"))
        return false
    }
    var matched = Regex(REGEXP_CONDITON_VALUE)
    match (matched.find(text)) {
        case Some(_) => return true
        case None => eprintln(tr("Error: the 'name' field '${text}' is wrong, " +
            "the example is '${EXAMPLE_ROOT_PACKAGE_NAME}'",
            "错误：'name' 字段 '${text}' 不正确，示例：'${EXAMPLE_ROOT_PACKAGE_NAME}'"))
    }
    return false
}

func cLibNameCheck(text: String, path: String): Bool {
    if (text.size == 0) {
        eprintln(tr("Error: the c-library name can't be empty which is listed in 'ffi.c' field at ${path}",
            "错误：${path} 的 'ffi.c' 字段中列出的 C 库名不能为空"))
        return false
    }
    let matched = Regex(REGEXP_C_LIB_NAME)
    match (matched.find(text)) {
        case Some(_) => return true
        case None => eprintln(tr("Error: the c-library name '${text}' is wrong " +
            "which is listed in 'ffi.c' field at ${path}",
            "错误：${path} 的 'ffi.c' 字段中列出的 C 库名 '${text}' 不正确"))
    }
    return false
}

private let versionPattern = Regex(REGEXP_VERSION)
private let requirementPattern = Regex(REGEXP_DEP_REQUIRE)
private let longComponent = Regex("[0-9]{19,}")

// After syntax validation, only components with at least 19 digits can exceed Int64.Max.
// Check every endpoint in a requirement, including those in later alternatives.
private func versionComponentsInRange(text: String): Bool {
    for (component in longComponent.findAll(text)) {
        if (Int64.tryParse(component.matchString()).isNone()) { return false }
    }
    return true
}

public func isValidVersion(text: String): Bool {
    versionPattern.matches(text) && versionComponentsInRange(text)
}

func isValidRequirement(text: String): Bool {
    requirementPattern.matches(text) && versionComponentsInRange(text)
}

// Check version in cjpm.toml.
func versionCheck(text: String, path: String): Bool {
    if (text.isEmpty()) {
        eprintln(tr("Error: the 'version' field in ${path} can't be empty",
            "错误：${path} 中的 'version' 字段不能为空"))
        return false
    }
    if (isValidVersion(text)) { return true }
    eprintln(tr("Error: the 'version' field '${text}' in ${path} is wrong, " +
        "the example is '${EXAMPLE_MODULE_VERSION}'",
        "错误：${path} 中的 'version' 字段 '${text}' 不正确，示例：'${EXAMPLE_MODULE_VERSION}'"))
    return false
}

// Check name:version args
public func nameVersionCheck(text: String): Bool {
    Regex(REGEXP_NAME_VERSION).matches(text) && versionComponentsInRange(text.split("-", 2)[1])
}

// Check central dependencies version in cjpm.toml.
func centralVersionCheck(name: String, text: String, path: String): Bool {
    if (name.isEmpty()) {
        eprintln(tr("Error: name of dependency from central repository in ${path} can't be empty",
            "错误：${path} 中的中心仓依赖名不能为空"))
        return false
    }
    if (isValidRequirement(text)) { return true }
    eprintln(tr("Error: version '${text}' for central repository dependency '${name}' in ${path} " +
        "is wrong, the example is '1.2.3', '[1.2.3, 1.4.5)' or '(, 1.0.0), [2.0.0, )'",
        "错误：${path} 中的中心仓依赖 '${name}' 的版本 '${text}' 不正确，示例：'1.2.3'、'[1.2.3, 1.4.5)' 或 '(, 1.0.0), [2.0.0, )'"))
    return false
}

// Check cjc_version in cjpm.toml.
func cjcVersionCheck(text: String, path: String): Bool {
    if (text.isEmpty()) {
        eprintln(tr("Error: the '${FILE_VERSION}' field in ${path} can't be empty",
            "错误：${path} 中的 '${FILE_VERSION}' 字段不能为空"))
        return false
    }
    if (isValidVersion(text)) { return true }
    eprintln(tr("Error: the '${FILE_VERSION}' field '${text}' in ${path} is wrong, " +
        "the example is '${EXAMPLE_CJC_VERSION}'",
        "错误：${path} 中的 '${FILE_VERSION}' 字段 '${text}' 不正确，示例：'${EXAMPLE_CJC_VERSION}'"))
    return false
}

// Check output_type in cjpm.toml.
func outputTypeCheck(text: String, path: String): Bool {
    if (!OutputType.fromString(text).isValid) {
        eprintln(tr("Error: the 'output-type' field in ${path} is wrong, optional value are '${Static}/${Dynamic}/${Exe}/${CompilerPlugin}'.",
            "错误：${path} 中的 'output-type' 字段不正确，可选值为 '${Static}/${Dynamic}/${Exe}/${CompilerPlugin}'。"))
        return false
    }
    return true
}

// Check the 'lto' field in cjpm.toml.
@When[os == "Linux"]
public func ltoValueCheck(text: String, path: String): Bool {
    if (text.isEmpty()) {
        return true
    }

    if (!LTO_TYPE_LIST.contains(text)) {
        let options: String = String.join(LTO_TYPE_LIST, delimiter: "/")
        eprintln(tr("Error: the 'lto' field in ${path} is wrong, optional value are '${options}'",
            "错误：${path} 中的 'lto' 字段不正确，可选值为 '${options}'"))
        return false
    }

    return true
}

@When[os != "Linux"]
public func ltoValueCheck(_: String, _: String): Bool {
    return true
}

public func safeCheck(text: String, path: String): Bool {
    safeCheckResult(text, path: path)
        .inspectErr { err => eprintln(tr("Error: ${err}", "错误：${err}")) }
        .isOk
}

public func safeCheckResult(text: String, path!: String = ""): Result<String, String> {
    let hasPath: Bool = !path.isEmpty()
    if (Regex(REGEXP_COMMAND_INJECTION).matches(text)) {
        var errorString: String = tr("the '${text}' contains illegal characters", "'${text}' 包含非法字符")
        if (hasPath) {
            errorString += " in ${path}"
        }
        return Err(errorString)
    }
    return Ok(text)
}

// Check the '--name' value of 'cjpm run'. It is joined to the binary output directory, so only names that cjpm itself
// gives to executables are accepted: an output or package name, optionally scoped as 'name@org' or 'org::name'.
public func isValidExecutableName(name: String): Bool {
    if (let Some(index) <- name.indexOf("::")) {
        return isExecutableNamePart(name[..index], false) && isExecutableNamePart(name[index + 2..], true)
    }
    if (let Some(index) <- name.indexOf("@")) {
        // The organization comes last here, so an explicit file suffix follows it.
        var organization = name[index + 1..]
        for (suffix in [".exe", ".wasm"] where organization.endsWith(suffix)) {
            organization = organization[..organization.size - suffix.size]
            break
        }
        return isExecutableNamePart(name[..index], true) && isExecutableNamePart(organization, false)
    }
    return isExecutableNamePart(name, true)
}

// Matches '_*[a-zA-Z][_a-zA-Z0-9]*'; 'isOutput' also allows '-' and single '.' after the first letter. The bytes are
// compared directly because '$' in a regular expression would let a trailing line feed through.
func isExecutableNamePart(part: String, isOutput: Bool): Bool {
    var hasLetter = false
    for (byte in part) {
        if ((byte >= b'a' && byte <= b'z') || (byte >= b'A' && byte <= b'Z')) {
            hasLetter = true
        } else if (byte == b'_') {
            continue
        } else if (!hasLetter) {
            return false
        } else if (byte >= b'0' && byte <= b'9') {
            continue
        } else if (!isOutput || (byte != b'-' && byte != b'.')) {
            return false
        }
    }
    return hasLetter && !part.contains("..")
}

public func sourcePathCheck(path: Path): Bool {
    !Regex(REGEXP_COMMAND_INJECTION).matches(path.toString())
}

public func customizedOptionCheck(option: String, path: String): Bool {
    let hasPath: Bool = !path.isEmpty()
    if (option.size <= 1) {
        var errorString: String = tr("Error: the length of customized key must be greater than 1",
            "错误：自定义键的长度必须大于 1")
        if (hasPath) {
            errorString += " in ${path}"
        }
        eprintln(errorString)
        return false
    }
    var matched = Regex(REGEXP_CONDITON_VALUE)
    match (matched.find(option)) {
        case Some(_) => return true
        case None =>
            var errorString: String = tr("Error: the customized key '${option}'",
                "错误：自定义键 '${option}'")
            if (hasPath) {
                errorString += " in ${path}"
            }
            errorString += tr(" is wrong, the example is '${EXAMPLE_CONDITON_VALUE}'",
                " 不正确，示例：'${EXAMPLE_CONDITON_VALUE}'")
            eprintln(errorString)
    }
    return false
}

// Check dependencies 'path' field in cjpm.toml.
func depPathCheck(text: String, errLoc: String, modulePath: String, moduleName: String): Bool {
    if (text.isEmpty()) {
        eprintln(tr("Error: the path can't be empty which is listed in ${errLoc}",
            "错误：${errLoc} 中列出的路径不能为空"))
        return false
    }
    let depPath: String = getPath(modulePath, text)
    if (!directoryExists(depPath)) {
        eprintln(tr("Error: the path '${text}' of module '${moduleName}' does not exist which is listed in ${errLoc}",
            "错误：${errLoc} 中列出的模块 '${moduleName}' 的路径 '${text}' 不存在"))
        return false
    }
    return true
}

public func srcDirCheck(text: String, path: String, configPath: String): Bool {
    if (!safeCheck(text, configPath)) {
        return false
    }
    let srcDirPath = getPath(path, text)
    if (!directoryExists(srcDirPath)) {
        eprintln(tr("Error: path of src directory '${text}' in ${configPath} does not exist",
            "错误：${configPath} 中的源码目录 '${text}' 不存在"))
        return false
    }
    let curDirPath = getCanonicalPath(path)
    if (!srcDirPath.startsWith(curDirPath)) {
        eprintln(tr("Error: src file directory ${text} must be contained in module directory. " +
            "Please check field 'src-dir' in ${configPath}",
            "错误：源码目录 ${text} 必须位于模块目录内。请检查 ${configPath} 中的 'src-dir' 字段"))
        return false
    }
    return true
}

public func envNameCheck(envName: String, cmd: String, configFilePath: String): Bool {
    var matched = Regex(REGEXP_CONDITON_VALUE)
    match (matched.find(envName)) {
        case Some(_) => return true
        case None => eprintln(tr("Error: environment name '${envName}' in profile '${cmd}' in ${configFilePath} " +
            "is wrong, the example is '${EXAMPLE_ENV_NAME}'",
            "错误：${configFilePath} 中 profile '${cmd}' 的环境变量名 '${envName}' 不正确，示例：'${EXAMPLE_ENV_NAME}'"))
    }
    return false
}

public func fixCompileOption(compileOption: String, configFilePath: String): String {
    var res = compileOption
    res = fixTestOption(res, configFilePath)
    return res
}

func fixTestOption(compileOption: String, configFilePath: String): String {
    var flag = true
    var res = compileOption
    if (res == "--test") {
        res = ""
        flag = false
    }
    if (res.contains(" --test ")) {
        res = res.replace(" --test ", " ")
        flag = false
    }
    if (res.startsWith("--test ")) {
        res = res.removePrefix("--test ")
        flag = false
    }
    if (res.endsWith(" --test")) {
        res = res.removeSuffix(" --test")
        flag = false
    }

    if (!flag) {
        eprintln(tr("Warning: '--test' in compile option of '${configFilePath}' will be ignored, " +
            "test configuration will be automatically added by 'cjpm test'",
            "警告：'${configFilePath}' 编译选项中的 '--test' 将被忽略，'cjpm test' 会自动添加测试配置"))
    }

    return res
}

// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.command

import std.collection.*
import std.regex.*
import cjpm.util.*
import cjpm.config.*

func getArgValue(argMap: HashMap<String, String>, longOpt: String, shortOpt: String): (String, Bool) {
    if (argMap.contains(longOpt)) {
        return (argMap[longOpt], true)
    }
    if (argMap.contains(shortOpt)) {
        return (argMap[shortOpt], true)
    }
    return ("", false)
}

func getArgValue(argMap: HashMap<String, String>, opt: String): (String, Bool) {
    if (argMap.contains(opt)) {
        return (argMap[opt], true)
    }
    return ("", false)
}

func getBoolOption(argMap: HashMap<String, String>, arg: String): Bool {
    return argMap.contains(arg)
}

func getBoolOption(argMap: HashMap<String, String>, shortArg: String, longArg: String): Bool {
    return (argMap.contains(shortArg) || argMap.contains(longArg))
}

public func getParseOption(sysArgs: Array<String>, shortArg: String, longArgList: Array<String>,
    values!: ?ArrayList<(String, String)> = None):
    (HashMap<String, String>, Array<String>) {
    let longOptions = HashMap<String, Bool>()
    for (spec in longArgList where !spec.isEmpty()) {
        let name = "--" + spec.removePrefix("--")
        let key = name[0..(name.indexOf("=") ?? name.size)]
        if (!longOptions.contains(key)) {
            longOptions.add(key, key != name)
        }
    }
    let argMap = HashMap<String, String>()
    let unparsed = ArrayList<String>()
    var index = 0
    while (index < sysArgs.size) {
        let arg = sysArgs[index]
        index++
        if (let Some((key, takesValue, suffix)) <- matchOption(arg, shortArg, longOptions)) {
            if (let Some(value) <- suffix) {
                values?.add((key, value))
                argMap.add(key, value)
                continue
            }
            if (!takesValue) {
                argMap.add(key, "")
                continue
            }
            // Legacy cjpm permits an option value that starts with '-'.
            if (index < sysArgs.size) {
                values?.add((key, sysArgs[index]))
                argMap.add(key, sysArgs[index])
                index++
                continue
            }
        }
        unparsed.add(arg)
    }
    return (argMap, unparsed.toArray())
}

func matchOption(arg: String, shortArg: String, longOptions: HashMap<String, Bool>):
    ?(String, Bool, ?String) {
    if (arg.startsWith("--") && arg.size > 2) {
        let split = arg.indexOf("=") ?? arg.size
        let key = arg[0..split]
        let takesValue = longOptions.get(key) ?? return None
        let hasValue = split < arg.size
        // cjc takes this value only in the joined form, so the bare option must not consume the next argument.
        if (!hasValue && key == "--pgo-gen") {
            return Some((key, false, None))
        }
        if (hasValue && !takesValue) {
            return None
        }
        return Some((key, takesValue, if (hasValue) { Some(arg[split + 1..]) } else { None }))
    }
    if (!arg.startsWith("-") || arg.size < 2 || arg == "--") {
        return None
    }
    let offset = shortArg.indexOf(arg[1]) ?? return None
    let takesValue = offset + 1 < shortArg.size && shortArg[offset + 1] == b':'
    if (arg.size > 2 && !takesValue) {
        return None
    }
    return Some((arg[0..2], takesValue, if (arg.size > 2) { Some(arg[2..]) } else { None }))
}

public func hasHelpCommand(cmdHandler: Handle): Bool {
    if (cmdHandler.isHelp()) {
        cmdHandler.printHelp()
        if (cmdHandler.arguments.size > 1) {
            eprintln(tr("Warning: cjpm doesn't do job in show usage mode", "警告：显示用法时 cjpm 不会执行其他任务"))
        }
        return true
    }
    return false
}

func handleTargetDirOption(argMap: HashMap<String, String>): Option<String> {
    let (newDir, dirFlag) = getArgValue(argMap, "--target-dir")
    if (dirFlag) {
        if (newDir.isEmpty()) {
            eprintln(tr("Error: the target directory can't be empty", "错误：目标目录不能为空"))
            return None
        }
        if (!safeCheck(newDir, "target-dir")) {
            return None
        }
    }
    return Some(newDir)
}

func handleEnableFeaturesOption(argMap: HashMap<String, String>): Result<Array<Feature>, Array<CJMPError>> {
    let flag = "enable-features"
    let (featureString, featuresFlag) = getArgValue(argMap, "--${flag}")
    if (featuresFlag && !safeCheck(featureString, flag)) {
        return Err([])
    }
    if (featureString.isEmpty()) {
        return Ok([])
    }

    featureString.trimAscii().split(",", removeEmpty: true).allResult { it =>
        QName.fromString(it)
            .mapErr { e => ErrorWrapper(None, e) }
            .flatMap { it => Feature.create(it) }.mapErr { e => [ e ] } }
}

func handleFilterOption(argMap: HashMap<String, String>): Option<String> {
    let flag = "filter"
    let (filterOptions, filterFlag) = getArgValue(argMap, "--${flag}")
    if (filterFlag && !safeCheck(filterOptions, flag)) {
        return None
    }
    if (filterOptions.isEmpty()) {
        return None
    }
    return Some(filterOptions)
}

func handleTagsOption(argMap: HashMap<String, String>, isInclude!: Bool = true): Option<String> {
    let flag = if (isInclude) {
        "include-tags"
    } else {
        "exclude-tags"
    }
    let (tagsOptions, tagsFlag) = getArgValue(argMap, "--${flag}")
    if (tagsFlag && !safeCheck(tagsOptions, flag)) {
        return None
    }
    if (tagsOptions.isEmpty()) {
        return None
    }
    return Some(tagsOptions)
}

public func handleMemberOption(argMap: HashMap<String, String>): Option<String> {
    let (member, memFlag) = getArgValue(argMap, "--member", "-m")
    if (memFlag) {
        if (member.isEmpty()) {
            eprintln(tr("Error: the member value can't be empty", "错误：成员模块的值不能为空"))
            return None
        }
    }
    return Some(member)
}

func handleCrossTarget(argMap: HashMap<String, String>): Option<Bool> {
    let (target, crossCompileFlag) = getArgValue(argMap, "--target")
    if (crossCompileFlag) {
        let (hasTarget, validTarget) = crossCompileCheck(target)
        if (!hasTarget) {
            return None
        }
        return Some(validTarget)
    }
    return Some(crossCompileFlag)
}

func handleWasmThreads(argMap: HashMap<String, String>, isCrossCompile: Bool): ?Bool {
    let enabled = getBoolOption(argMap, "--wasm-threads")
    if (enabled && (!isCrossCompile || !isWasmCrossCompile())) {
        eprintln(tr("Error: '--wasm-threads' requires a Wasm target (wasm32-wasi or wasm32-js)",
            "错误：'--wasm-threads' 需要 Wasm 目标平台（wasm32-wasi 或 wasm32-js）"))
        return None
    }
    if (enabled && isWasmComponentTarget(crossCompileTarget)) {
        eprintln(tr("Error: '--wasm-threads' is not supported for ${crossCompileTarget}, components have no shared memory",
            "错误：${crossCompileTarget} 不支持 '--wasm-threads'，组件没有共享内存"))
        return None
    }
    Some(enabled)
}

func crossCompileCheck(target: String): (Bool, Bool) {
    if (target.size == 0) {
        eprintln(tr("Error: the cross-compile target can't be empty", "错误：交叉编译目标平台不能为空"))
        return (false, false)
    }

    let invalidTargetMessage =
        tr("Error: the cross-compile target '${target}' is wrong, the example is 'aarch64-hm-gnu'",
            "错误：交叉编译目标平台 '${target}' 不正确，示例：'aarch64-hm-gnu'")
    if (target == "." || target.contains("..")) {
        eprintln(invalidTargetMessage)
        return (false, false)
    }
    for (segment in target.split("-")) {
        if (segment == ".") {
            eprintln(invalidTargetMessage)
            return (false, false)
        }
    }

    let REGEXP_CROSS_COMPILE = "^([-_a-zA-Z0-9.]*)$"
    var matched = Regex(REGEXP_CROSS_COMPILE)
    match (matched.find(target)) {
        case Some(_) =>
            // Wasm aliases use one canonical spelling for cjc, the target directory and [target.*] lookup;
            // every other wasm triple is rejected explicitly instead of being passed through.
            if (isWasmFamilyTarget(target)) {
                match (canonicalWasmTarget(target)) {
                    case Some(canonical) =>
                        crossCompileTarget = canonical
                        return (true, true)
                    case None =>
                        eprintln(unsupportedWasmTargetMessage(target))
                        return (false, false)
                }
            }
            if (target == targetConfigName) {
                eprintln(tr("Warning: the current platform is '${target}', the '--target' option will be ignored",
                    "警告：当前平台就是 '${target}'，选项 '--target' 将被忽略"))
                return (true, false)
            }
            if (normalizeTarget(target) == normalizeTarget(targetConfigName)) {
                eprintln(tr("Warning: target '${target}' is equivalent to the local target " +
                    "'${targetConfigName}', cjpm will perform native-compilation instead of cross-compilation",
                    "警告：目标平台 '${target}' 等同于本地平台 '${targetConfigName}'，cjpm 将执行本地编译而不是交叉编译"))
                return (true, false)
            }
            crossCompileTarget = target
            return (true, true)
        case None => eprintln(invalidTargetMessage)
    }

    return (false, false)
}

public func lackConfigInfo(): Bool {
    !FINAL_CJPM_CONFIG_INFO.isValid
}

public func findCjc(): Unit {
    targetConfigName = state.cjcInfo.target.toString()
}

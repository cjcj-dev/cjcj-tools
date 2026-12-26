// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjcov

import std.collection.*
import std.env.getVariable
import std.fs.*
import std.regex.*
import cjcov.util.*
import cjcov.core.*

// Support the include and exclude path in the form of regular expressions with '*'.
let PATH_REGEX_PATTERN = #"^[-\\/._a-zA-Z0-9]*\*.*$"#

func clearJunkFiles(path: String, rootArr: ArrayList<String>): Unit {
    deleteFileWithSuffix(path, ".html", false)
    for (rootPath in rootArr) {
        deleteFileWithSuffix(rootPath, ".gcov", true)
    }

    return
}

public func checkIncludeExcludeParams(params: ArrayList<String>): ArrayList<String> {
    var res: ArrayList<String> = ArrayList<String>()
    var curPath = toCanonical(".")
    for (param in params) {
        var path = param.removeSuffix(getSep())
        path = convertPath(path)
        if (Regex(PATH_REGEX_PATTERN).find(path)?.matchString() == Some(path)) {
            var sep = getSep()

            // -e ".//dir1/*_test.cj" will be converted to -e 'currentAbspath/dir1/.*_test\.cj'
            // -e ".\\dir1\*_test.cj" will be converted to -e 'currentAbspath\dir1\.*_test\.cj'
            res.add(path.replace("." + sep, curPath).replace(sep + sep, sep))
            continue
        }

        if (exists(path)) {
            path = toCanonical(path)
        }

        // If the path contains a regular expression, the path does not need to be processed as an absolute path.
        res.add(path)
    }

    return res
}

func checkRootOption(options: Command, curPath: String): Bool {
    var rootArrSize = options.rootArr.size
    if (rootArrSize == 0) {
        options.rootArr.add(curPath)
    } else {
        for (i in (0..rootArrSize)) {
            var root = options.rootArr[i].removeSuffix(getSep())
            root = convertPath(root)
            if (!directoryExists(root)) {
                eprintln(tr("path: ${root} does not exist.", "路径 ${root} 不存在。"))
                return false
            }
            options.rootArr[i] = toCanonical(root)
        }
    }

    return true
}

func checkSourceOption(options: Command): Bool {
    var sourceArrSize = options.sourceArr.size
    for (i in (0..sourceArrSize)) {
        var source = options.sourceArr[i].removeSuffix(getSep())
        source = convertPath(source)
        if (!directoryExists(source)) {
            eprintln(tr("path: ${source} does not exist.", "路径 ${source} 不存在。"))
            return false
        }
        options.sourceArr[i] = toCanonical(source)
    }

    return true
}

func checkIncludeAndExclude(options: Command): Bool {
    options.excludeArr = checkIncludeExcludeParams(options.excludeArr)
    options.includeArr = checkIncludeExcludeParams(options.includeArr)

    var duplicateElements = getDuplicateElements(options.excludeArr, options.includeArr)
    if (duplicateElements.size != 0) {
        eprintln(tr("--exclude and --include have duplicate paths, duplicate elements: ${duplicateElements}",
            "--exclude 与 --include 包含重复的路径：${duplicateElements}"))
        return false
    }

    return true
}

func checkOutputOption(options: Command, curPath: String): Bool {
    // If the output path is not specified, it defaults to the current path, path is converted to absolute path finally.
    var optionOutput = options.output.removeSuffix(getSep())
    optionOutput = convertPath(optionOutput)
    if (optionOutput.size == 0) {
        options.output = curPath
    } else {
        if (!directoryExists(optionOutput)) {
            // If user specify the output path, but the parent path does not exist, return an error, otherwise create the specified output path
            var optionOutputPath: Path = if (Path(optionOutput).isRelative()) {
                Path(curPath).join(optionOutput)
            } else {
                Path(optionOutput)
            }
            let errorInfo = "The directory " + optionOutput +
                " does not have parent directory, the special directory such as '/' is supposed to have no parent directory."
            var parent = optionOutputPath.parent
            if (parent.isEmpty()) {
                throw FSException(errorInfo)
            }
            if (!directoryExists(parent.toString())) {
                eprintln(tr("parent path: ${parent} which is assigned by --output does not exist.",
                    "--output 指定的路径的父目录 ${parent} 不存在。"))
                return false
            }
            try {
                Directory.create(optionOutput)
            } catch (e: FSException) {
                eprintln(tr("create outputpath: ${optionOutput} failed.\nException: ${e.toString()}",
                    "创建输出路径 ${optionOutput} 失败。\n异常：${e.toString()}"))
                return false
            }
        }

        options.output = toCanonical(optionOutput)
    }

    return true
}

public func initCmdOptions(options: Command): (Bool, Command) {
    var curPath = toCanonical(".")

    if (!checkRootOption(options, curPath) || !checkSourceOption(options) || !checkIncludeAndExclude(options) ||
        !checkOutputOption(options, curPath)) {
        return (false, options)
    }

    clearJunkFiles(options.output, options.rootArr)

    var logDir = options.output + getSep() + "cjcov_logs"
    if (directoryExists(logDir)) {
        remove(logDir, recursive: true)
    }

    try {
        Directory.create(logDir)
    } catch (e: FSException) {
        eprintln(tr("create log directory: ${logDir} failed.\nException: ${e.toString()}",
            "创建日志目录 ${logDir} 失败。\n异常：${e.toString()}"))
        return (false, options)
    }
    return (true, options)
}

@When[os == "Windows"]
func setCjcovEnv() {
    let cangjieHome = getVariable("CANGJIE_HOME") ?? ""
    let llvmBin = cangjieHome + #"\third_party\llvm\bin"#
    let llvmLib = cangjieHome + #"\third_party\llvm\lib"#
    if (directoryExists(llvmBin)) {
        modifyEnv("PATH", llvmBin, separator: ";")
    }
}

@When[os == "Linux" || os == "macOS"]
func setCjcovEnv() {
    let cangjieHome = getVariable("CANGJIE_HOME") ?? ""
    let llvmBin = cangjieHome + "/third_party/llvm/bin"
    let llvmLib = cangjieHome + "/third_party/llvm/lib"
    if (directoryExists(llvmBin)) {
        modifyEnv("PATH", llvmBin)
    }

    if (directoryExists(llvmLib)) {
        modifyEnv("LD_LIBRARY_PATH", llvmLib)
    }
}

func covBuild(options: Command): Bool {
    var ret: Bool = true

    ret = generateGcovFiles(options)
    if (!ret) {
        // Error info has been reported before.
        return false
    }

    var allGcovFiles: HashSet<String> = HashSet<String>()
    for (rootPath in options.rootArr) {
        allGcovFiles.add(all: HashSet<String>(getAllFilesWithSuffix(rootPath, ".gcov", true)))
    }

    if (allGcovFiles.size == 0) {
        println(tr("There are no *.gcov files, coverage reports will not be generated.",
            "没有 *.gcov 文件，不会生成覆盖率报告。"))
        return false
    }

    var mergeGcovData = processAllGcov(allGcovFiles, options)

    var covdata: HashMap<String, CoverageData> = HashMap<String, CoverageData>()
    for ((srcFileName, data) in mergeGcovData) {
        printCoverageData(options, srcFileName, data)
        covdata[srcFileName] = CoverageData(srcFileName, data)
    }

    if (covdata.size == 0) {
        eprintln(tr("generate html failed.", "生成 html 失败。"))
        return false
    }

    if (options.xml) {
        genXmlReport(covdata, options)
    }

    if (options.json) {
        genJsonReport(covdata, options)
    }

    ret = genHtmlReport(covdata, options)
    if (!ret) {
        eprintln(tr("generate html failed.", "生成 html 失败。"))
        return false
    }

    println(tr("generate html success.", "生成 html 成功。"))

    if (!options.keep) {
        ret = clearFiles(allGcovFiles.toArray())
        if (!ret) {
            eprintln(tr("delete gcov files: ${allGcovFiles} failed.", "删除 gcov 文件 ${allGcovFiles} 失败。"))
            return false
        }
    }

    return true
}

@When[backend == "cjnative"]
func checkLLVMCov(): Int64 {
    setCjcovEnv()
    let (flag, _, _) = subprocessCallWithOutput("llvm-cov", ArrayList<String>.of("--version"))
    if (!flag) {
        eprintln(tr("llvm-cov not found, please set CANGJIE_HOME or install llvm.", "找不到 llvm-cov，请设置 CANGJIE_HOME 或安装 llvm。"))
        return 1
    }
    return 0
}

main(args: Array<String>): Int64 {
    let sysArgs = extractLocaleOption(args) ?? return 1
    var argMap: HashMap<String, String> = HashMap<String, String>()

    // If only one system parameter gived, return a default Command class.
    // Cjlint(G.CHK.01) can not check cross-function, so put the size check of 'sysArgs' here.
    if (sysArgs.size > 0) {
        argMap = getParseOption(sysArgs)

        // If get a input like this: "cjcov abcxxxse", then print the simple usage.
        // If just get a input line this: "cjcov", the program should keep running.
        if (argMap.size == 0) {
            print(getSimpleUsage())
            return 1
        }
    }

    var optionsOrigin = Command(argMap)

    // Refer to the linux grep command display format, -v|--version has the highest priority, -h|--help has the next highest priority.
    if (optionsOrigin.version) {
        println(getCjVersion())
        return 0
    }

    if (optionsOrigin.help) {
        print(getCjcovHelp())
        return 0
    }

    if (checkLLVMCov() != 0) {
        return 1
    }

    var (ret, options) = initCmdOptions(optionsOrigin)
    if (!ret) {
        eprintln(tr("parse cmd failed, input args: ${sysArgs} ", "解析命令行失败，输入参数：${sysArgs} "))
        return 1
    }

    if (!covBuild(options)) {
        return 1
    }

    return 0
}

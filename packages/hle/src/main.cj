// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package hle

import std.argopt.*
import std.fs.*
import std.collection.*
import std.collection.concurrent.*
import std.env.*
import std.time.*
import std.sync.*
import stdx.serialization.serialization.*
import stdx.encoding.json.*
import std.process.*
import hle.tool.*
import hle.entry.*
import std.fs.{exists, FileInfo}
import std.regex.*

const OS_WINDOWS = "Windows"
const OS_OTHERS = "Others"
@When[os == "Windows"]
const OS = OS_WINDOWS
@When[os != "Windows"]
const OS = OS_OTHERS
let mtx = Mutex()
let cla = CommandLineArg()
let HELP_INFO = """
Usage: main [options]

Description:
    This tool is designed to generate cangjie bindings for .d.ts or .d.ets files.

Options:
  -i <file>             The absolute path of the input d.ts or d.ets file (required if -d is not used)
  -r <file>             The absolute path of the typescript compiler source code
  -d <directory>        The absolute path of the directory containing d.ts or d.ets file (required if -i is not used)
  -o <directory>        The directory to save the binding code (optional, defaults to the current directory)
  -c                    Generate C to Cangjie bindings
  --clang-args          Clang arguments; use single or double quotes around values with spaces
  --no-detect-include-path  Disable automatic include path detection
  -b <file>             The absolute path of the binding file
  -j <file>             The absolute path of the d.ts or d.ets file analyzer (optional)
  --module-name <name>  Customize the generated Cangjie package name (optional)
  --lib                 Generate bindings for third-party library (optional)
  --lang <auto|zh|en>   Language of messages (default: auto)
  --help                Display this help information

Examples:
  main -i /path/to/input.d.ts -o /path/to/output -j /path/to/analysis.js
        Process the specified d.ts file, use the d.ts file analyzer, and output to the specified directory
  main -d /path/to/input/folder -o /path/to/output -j /path/to/analysis.js
        Process the d.ts or d.ets file in the specified folder, use the d.ts file analyzer, and output to the specified directory
  main -d /path/to/input/folder -o /path/to/output -j /path/to/analysis.js --module-name=ohos.hilog
        Process the d.ts or d.ets file in the specified folder, use the d.ts file analyzer, customize the package name, and output to the specified directory
"""
let HELP_INFO_ZH = """
用法：main [选项]

说明：
    此工具用于为 .d.ts 或 .d.ets 文件生成仓颉绑定代码。

选项：
  -i <file>             输入的 d.ts 或 d.ets 文件的绝对路径（未使用 -d 时必需）
  -r <file>             typescript 编译器源码的绝对路径
  -d <directory>        d.ts 或 d.ets 文件所在目录的绝对路径（未使用 -i 时必需）
  -o <directory>        保存绑定代码的目录（可选，默认为当前目录）
  -c                    生成 C 到仓颉的绑定代码
  --clang-args          传递给 clang 的参数，含空格的值用单引号或双引号括起
  --no-detect-include-path  禁用自动检测 include 路径
  -b <file>             绑定文件的绝对路径
  -j <file>             d.ts 或 d.ets 文件分析器的绝对路径（可选）
  --module-name <name>  自定义生成的仓颉包名（可选）
  --lib                 为三方库生成绑定代码（可选）
  --lang <auto|zh|en>   消息的语言（默认：auto）
  --help                显示此帮助信息

示例：
  main -i /path/to/input.d.ts -o /path/to/output -j /path/to/analysis.js
        处理指定的 d.ts 文件，使用 d.ts 文件分析器，并输出到指定目录
  main -d /path/to/input/folder -o /path/to/output -j /path/to/analysis.js
        处理指定目录中的 d.ts 或 d.ets 文件，使用 d.ts 文件分析器，并输出到指定目录
  main -d /path/to/input/folder -o /path/to/output -j /path/to/analysis.js --module-name=ohos.hilog
        处理指定目录中的 d.ts 或 d.ets 文件，使用 d.ts 文件分析器，自定义包名，并输出到指定目录
"""

func printHelp(): Unit {
    println(tr(HELP_INFO, HELP_INFO_ZH))
}

main(arguments: Array<String>): Int64 {
    let args = extractLocaleOption(arguments) ?? return 1
    let start = MonoTime.now()

    let argSpecs = [
        Long("module-name", RequiredValue),
        Long("clang-args", RequiredValue),
        Long("lib", NoValue),
        Long("no-detect-include-path", NoValue),
        Long("help", NoValue),
        Short(r'r', RequiredValue),
        Short(r'i', RequiredValue),
        Short(r'o', RequiredValue),
        Short(r'j', RequiredValue),
        Short(r'd', RequiredValue),
        Short(r'b', RequiredValue),
        Short(r'h', NoValue),
        Short(r'c', NoValue)
    ]
    let pa = parseArguments(args, argSpecs)
    if (pa.options.contains("help") || pa.options.contains("h")) {
        printHelp()
        return 0
    }
    if (!pa.nonOptions.isEmpty()) {
        println(tr("Error: Unknown option: '${pa.nonOptions}'\n", "错误：未知选项：'${pa.nonOptions}'\n"))
        return 1
    }
    parseCommandLine(pa)

    if (!cla.cjModuleName.isEmpty()) {
        if (!isValidCJPackageName(cla.cjModuleName)) {
            println(tr("Error: invalid module name '${cla.cjModuleName}', expected a Cangjie package name like 'a.b.c'",
                "错误：无效的模块名 '${cla.cjModuleName}'，应为仓颉包名，例如 'a.b.c'"))
            return 1
        }
    }

    if (cla.bindings2C) {
        cla.clangArgs = parseClangArgs(pa.options.get("clang-args") ?? "") ?? return 1
        println(tr("========Generate C to cangjie bindings Begins!========", "========开始生成 C 到仓颉的绑定代码！========"))
        let dir = Path(cla.outDir)
        println(tr("The out dir is:", "输出目录为：") + dir.toString())

        // check whether cjbind exists
        if (!(exists(cla.bindingsPath) && FileInfo(cla.bindingsPath).isRegular())) {
            println(tr("Error: generation failed! cjbind file ${cla.bindingsPath} does not exist, please download cjbind or build it first!",
                "错误：生成失败！cjbind 文件 ${cla.bindingsPath} 不存在，请先下载或构建 cjbind！"))
            return 1
        }

        var status: Int64 = 0
        if (!cla.arkpath.isEmpty()) {
            status = generateCangjieBindingsForC(cla.cjModuleName, cla.arkpath, dir.toString())
        } else {
            let fileInfos = ArrayList<FileInfo>()
            let inputDir = Path(cla.directoryPath)
            getFiles(fileInfos, inputDir, inputType: InputType.C)
            if (fileInfos.isEmpty()) {
                println(tr("Error: generation failed! Not found .h file under ${cla.directoryPath}",
                    "错误：生成失败！在 ${cla.directoryPath} 下找不到 .h 文件"))
                return 1
            }

            let futureList = ArrayList<Future<Int64>>()
            fileInfos |> forEach { fileInfo =>
                let future = spawn {
                    generateCangjieBindingsForC(cla.cjModuleName, fileInfo.path.toString(), dir.toString())
                }
                futureList.add(future)
            }
            for (f in futureList) {
                try {
                    let result = f.get()
                    if (status == 0 && result != 0) { status = result }
                } catch (e: Exception) {
                    println(e.message)
                    if (status == 0) { status = 1 }
                }
            }
        }
        println(tr("========Generate C to cangjie bindings end!========", "========C 到仓颉的绑定代码生成结束！========"))
        let end = MonoTime.now()
        println(tr("total cost of hle: ${end - start}", "hle 总耗时：${end - start}"))
        return status
    }

    // we want to get `lz4js` from `src/dtsparser/node_modules/@types/lz4js/`
    var moduleNameTemp = cla.cjModuleName

    if (!cla.directoryPath.isEmpty() && moduleNameTemp == "") {
        if (!cla.directoryPath.endsWith("/")) {
            cla.directoryPath += "/"
        }
        let dir = cla.directoryPath.split("/")
        if (dir.size >= 2) {
            moduleNameTemp = dir[dir.size - 2]
        }
    }

    // Parse one file
    if (!cla.arkpath.isEmpty()) {
        if (cla.arkpath.contains("/") && moduleNameTemp == "") {
            let dir = cla.arkpath.split("/")
            if (dir.size >= 2) {
                moduleNameTemp = dir[dir.size - 2]
            }
        }
        if (!parseOneFiles(moduleNameTemp)) { return 1 }
    }

    // Parse multiple files under a directory
    if (!cla.directoryPath.isEmpty()) {
        if (!parseMultipleFiles(moduleNameTemp)) {
            return 1
        }
    }

    let end = MonoTime.now()
    println(tr("total cost of hle: ${end - start}", "hle 总耗时：${end - start}"))
    return 0
}

// Quotes group adjacent fragments of a word. Outside single quotes, escape
// quotes and whitespace without consuming ordinary Windows path separators.
func parseClangArgs(value: String): ?Array<String> {
    let args = ArrayList<String>()
    let word = ArrayList<Rune>()
    var quoteChar: ?Rune = None
    var escaped = false
    var started = false
    for (ch in value.runes()) {
        let space = ch == r' ' || ch == r'\t' || ch == r'\n' || ch == r'\r'
        if (escaped) {
            if (ch != r'"' && ch != r'\\' && !(quoteChar.isNone() && (space || ch == r'\''))) {
                word.add(r'\\')
            }
            word.add(ch)
            escaped = false
        } else if (ch == r'\\' && quoteChar != Some(r'\'')) {
            escaped = true
        } else if (quoteChar == Some(ch)) {
            quoteChar = None
        } else if (quoteChar.isNone() && (ch == r'"' || ch == r'\'')) {
            quoteChar = Some(ch)
        } else if (quoteChar.isNone() && space) {
            if (started) { args.add(String(word.toArray())); word.clear() }
            started = false
            continue
        } else {
            word.add(ch)
        }
        started = true
    }
    if (quoteChar.isSome()) {
        println(tr("Error: unmatched quote in --clang-args", "错误：--clang-args 中的引号未闭合"))
        return None
    }
    if (escaped) { word.add(r'\\') }
    if (started) { args.add(String(word.toArray())) }
    args.toArray()
}

func generateCangjieBindingsForC(moduleName: String, filePath: String, outDir: String): Int64 {
    if (!filePath.endsWith(".h")) {
        println(tr("Error: The input file is not a .h file: ", "错误：输入文件不是 .h 文件：") + filePath)
        return 1
    }

    let outputFileName = getFileName(filePath).replace(".h", ".cj")

    let result = if (cla.autoDect) {"--no-detect-include-path"} else {""}
    println("The command is: ${cla.bindingsPath} --auto-cstring --array-pointers-in-args --no-layout-test " + result + " -p " +
        moduleName + " -o " + outDir + outputFileName + " " + filePath + " -- " + String.join(cla.clangArgs, delimiter: " "))

    let cjbindArguments = ArrayList<String>(["--auto-cstring", "--array-pointers-in-args", "--no-layout-test"])
    if (cla.autoDect) {
        cjbindArguments.add("--no-detect-include-path")
    }
    cjbindArguments.add(all: ["-p", moduleName, "-o", outDir + outputFileName, filePath, "--"])
    cjbindArguments.add(all: cla.clangArgs)

    try {
        let returnCode = execute(cla.bindingsPath, cjbindArguments.toArray())
        if (returnCode != 0) {
            println(tr("Error: cjbind generate failed, return code is ${returnCode}.",
                "错误：cjbind 生成失败，返回码为 ${returnCode}。"))
        }
        return returnCode
    } catch (e: Exception) {
        println(e.message)
        e.printStackTrace()
        return 1
    }
}

// Resolve installed defaults from the executable, never the caller's cwd.
// Explicit -b/-j/-r retain std.argopt's original value and precedence.
func installedHlePath(relative: String): String {
    return canonicalize(Path(getCommand())).parent.parent.join(relative).toString()
}

// The SDK and standalone installs both keep the parser in dtsparser, next to bin.
func installedDtsparserPath(relative: String): String {
    return installedHlePath("dtsparser/" + relative)
}

func parseCommandLine(pa: ParsedArguments): Unit {
    let currentPath = getHomeDirectory().toString()

    cla.arkpath = (pa.options.get("i") ?? "") //  输入的 d.ts 或 d.ets 文件路径
    cla.outDir = (pa.options.get("o") ?? currentPath) //   输出的Cangjie文件目录
    if (!cla.outDir.endsWith("/")) {
        cla.outDir += "/"
    }
    cla.jsASTPath = (pa.options.get("j") ?? installedDtsparserPath("analysis.js")) //  ArkTS文件分析器路径
    cla.bindingsPath = (pa.options.get("b") ?? installedDtsparserPath("node_modules/.bin/" + if (OS == OS_WINDOWS) { "cjbind.exe" } else { "cjbind" }))
    cla.cjModuleName = (pa.options.get("module-name") ?? "")
    cla.is3rd = pa.options.contains("lib")
    cla.autoDect = pa.options.contains("no-detect-include-path")
    cla.bindings2C = pa.options.contains("c")

    @When[cjc_version < "0.59.4"]
    let pathName = pa.options.get("r") ?? installedDtsparserPath("node_modules/typescript")

    @When[cjc_version >= "0.59.4"]
    let pathName = Path(pa.options.get("r") ?? installedDtsparserPath("node_modules/typescript")).normalize().toString()

    cla.tsPath = pathName

    cla.directoryPath = (pa.options.get("d") ?? "")
}

func parseMultipleFiles(moduleNameTemp: String): Bool {
    let fileInfos = ArrayList<FileInfo>()
    let dir = Path(cla.directoryPath)
    getFiles(fileInfos, dir, inputType: InputType.ARKTS)
    if (fileInfos.isEmpty()) {
        println(tr("Error: generation failed! Not found .d.ts or .d.ets file under ${cla.directoryPath}",
            "错误：生成失败！在 ${cla.directoryPath} 下找不到 .d.ts 或 .d.ets 文件"))
        return false
    }

    let futureList = ArrayList<Future<Unit>>()
    let gconfigList = ConcurrentLinkedQueue<GlobalConfig>()
    for (f in fileInfos) {
        let future = spawn {
            parseFilesSpawn(f, dir, moduleNameTemp, gconfigList)
        }
        futureList.add(future)
    }
    for (f in futureList) {
        f.get()
    }

    // collect parent properties and methods in the whole module
    let gconfigMap = TreeMap<String, GlobalConfig>()  // TreeMap auto-sorts by key

    for (_ in 0..gconfigList.size) {
        if (let Some(gconfig) <- gconfigList.remove()) {
            gconfigMap[gconfig.module] = gconfig
        }
    }

    // Build sorted gconfigArray from TreeMap for deterministic ordering
    let gconfigArray = ArrayList<GlobalConfig>()
    for ((_, gconfig) in gconfigMap) {
        gconfigArray.add(gconfig)
    }

    // Collect parent properties/methods in deterministic order
    for (gconfig in gconfigArray) {
        gconfig.gconfigArray = gconfigArray
        gconfig.collectParentPropertiesAndMethods()
    }

    let generated = ArrayList<Future<Bool>>()
    for (gconfig in gconfigArray) {
        generated.add(spawn { generateBindings(gconfig) })
    }
    var success = true
    for (result in generated) {
        if (!result.get()) { success = false }
    }
    return success
}

func generateBindings(gconfig: GlobalConfig): Bool {
    try {
        A2CJ(gconfig).transfer()
        return true
    } catch (e: IllegalArgumentException) {
        eprintln(tr("Error: ${gconfig.module}: ${e.message}", "错误：${gconfig.module}：${e.message}"))
        return false
    }
}

func parseOneFiles(moduleNameTemp: String): Bool {
    let gconfig: GlobalConfig = GlobalConfig(cla.cjModuleName, cla.is3rd)
    parseFile(cla.arkpath, cla.outDir, cla.jsASTPath, gconfig, moduleNameTemp: moduleNameTemp,
        tsPath: cla.tsPath)
    gconfig.gconfigArray = ArrayList<GlobalConfig>([gconfig])
    gconfig.collectParentPropertiesAndMethods()
    return generateBindings(gconfig)
}

func parseFilesSpawn(f: FileInfo, dir: Path, name: String, gconfigList: ConcurrentLinkedQueue<GlobalConfig>): Unit {
    let basePath = dir.toString().replace("\\", "/")
    let moduleName = f.path.toString().replace("\\", "/")

    // Get each file's relative path to input  directory
    var relativeFilePath = ""
    let splitResult = moduleName.split(basePath)
    if (splitResult.size > 1) {
        relativeFilePath = splitResult[1]
    }
    if (relativeFilePath != "" && Rune(relativeFilePath[0]) == r'/') {
        relativeFilePath = relativeFilePath[1..relativeFilePath.size - 1]
    }

    let relativePathName = Path(relativeFilePath).parent.toString()

    let gconfig: GlobalConfig = GlobalConfig(cla.cjModuleName, cla.is3rd,
        typeDeclFileArg: getTypeDeclFile(f))
    let parts = moduleName.split("/")
    let thirdpartyName = if (parts.size >= 1) { parts[parts.size - 1] } else { moduleName }
    parseFile(moduleName, cla.outDir, cla.jsASTPath, gconfig, moduleNameTemp: name,
        thirdpartyName: thirdpartyName, relativePathName: relativePathName,
        tsPath: cla.tsPath)
    let _ = gconfigList.add(gconfig)
}

func getTypeDeclFile(file: FileInfo): String {
    let dir = file.parentDirectory ?? return "index.d.ts"
    let manifest = dir.path.join("oh-package.json5")
    if (!exists(manifest)) {
        return "index.d.ts"
    }

    // JSON5 allows comments, single quotes and bare keys. Keep strings and comments
    // intact so punctuation inside them cannot introduce another property.
    let comments = ##"//[^\r\n]*|/\*[\s\S]*?\*/"##
    let strings = ##""(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'"##
    let tokens = Regex(comments + "|" + strings + ##"|[{}\[\]:,]|[^\s{}\[\]:,/"']+"##)
    var depth = 0
    var previous = ""
    var expectDeclaration = false
    for (item in tokens.findAll(String.fromUtf8(File.readFrom(manifest)))) {
        let token = item.matchString()
        if (token.startsWith("/")) {
            continue
        }
        let quoted = token.startsWith("\"") || token.startsWith("'")
        let value = if (quoted) { token[1..token.size - 1] } else { token }
        if (expectDeclaration && quoted && value.endsWith(".d.ts")) {
            return value
        }
        if (token == "{" || token == "[") {
            depth++
        } else if (token == "}" || token == "]") {
            depth--
        }
        expectDeclaration = depth == 1 && token == ":" && (previous == "types" || previous == "typings")
        previous = value
    }
    return "index.d.ts"
}

func createDir(dir: String) {
    mtx.lock()
    if (!exists(dir)) {
        Directory.create(dir, recursive: true)
    }
    mtx.unlock()
}

func getFileName(arkpath: String): String {
    let normalizedPath = arkpath.replace("\\", "/")
    let parts = normalizedPath.split("/")
    return parts[parts.size - 1]
}

func parseFile(arkpath: String, outDir: String, jsASTPath: String, gconfig: GlobalConfig,
    moduleNameTemp!: String = "", thirdpartyName!: ?String = None, relativePathName!: String = "", tsPath!: String = "") {
    let isInvalid = !exists(arkpath) || (!arkpath.endsWith(".d.ts") && !arkpath.endsWith(".d.ets"))
    if (isInvalid) {
        throw IllegalArgumentException(tr("Invalid arkts input: ${arkpath}", "无效的 arkts 输入：${arkpath}"))
    }

    let arkFileName = getFileName(arkpath)

    let module = arkFileName.split("/")[0]
    let moduleFullName = module

    var moduleName = match (thirdpartyName) {
        case Some(v) => v
        case None =>
            if (module.startsWith("@ohos")) {
                module.replace("@ohos.", "")
            } else if (module.startsWith("@hms")) {
                module.replace("@hms.", "")
            } else {
                module
            }
    }

    let jsonDir = outDir + "json/arkts/"
    createDir(jsonDir)

    // Avoid duplicate filename in different directories, append prefix to filename
    let prefix = if (relativePathName != "") {
        relativePathName.replace("/", "_") + "_"
    } else {
        ""
    }

    println(tr("========Analyzing ${arkFileName} Begins!========", "========开始分析 ${arkFileName}！========"))
    let bundledNode = installedHlePath(if (OS == OS_WINDOWS) { "bin/node.exe" } else { "bin/node" })
    // SDK retained entries provide their selected Node through PATH. Standalone
    // packages carry Node beside hle; both use the existing Node CLI contract.
    let node = if (exists(bundledNode)) { bundledNode } else { "node" }
    execute(node, jsASTPath, arkpath, jsonDir, tsPath, prefix)

    var arkJson = ""
    if (arkFileName.endsWith(".d.ts")) {
        arkJson = jsonDir + prefix + arkFileName.replace("d.ts", "json")
    } else if (arkFileName.endsWith(".d.ets")) {
        arkJson = jsonDir + prefix + arkFileName.replace("d.ets", "json")
    }

    var fileName = ""
    if (arkFileName.endsWith(".d.ts")) {
        fileName = prefix + arkFileName.replace(".d.ts", "")
    } else if (arkFileName.endsWith(".d.ets")) {
        fileName = prefix + arkFileName.replace(".d.ets", "")
    }
    fileName = sanitizeIdentifierPart(fileName)

    if (!exists(arkJson)) {
        println(tr("Warning: ${arkJson} generation failed! ${arkFileName} is skipped.\n",
            "警告：${arkJson} 生成失败！已跳过 ${arkFileName}。\n"))
        return
    }

    //扫描整个ark json文件，将内容保存在全局变量gconfig里,gconfig的声明在globalConfig.cj
    //如若需要指定cj json，可以考虑扩容GlobalConfig 类
    let fileContent = String.fromUtf8(File.readFrom(arkJson))
    let transform = Transform(fileContent)
    let jsonContent = JsonValue.fromStr(fileContent)
    dfs(jsonContent, ArrayList<String>(), transform)

    let outCJPath = if (gconfig.is3rd) {
        outDir
    } else {
        outDir + "cj"
    }

    createDir(outCJPath)

    var name = if (gconfig.is3rd && moduleFullName != gconfig.typeDeclFile) {
        moduleNameTemp + "_" + moduleFullName
    } else {
        moduleNameTemp
    }

    var arkTSModuleName = ""
    if (!cla.directoryPath.isEmpty()) {
        if (!cla.directoryPath.endsWith("/")) {
            cla.directoryPath += "/"
        }
        let dir = cla.directoryPath.split("/")
        if (dir.size >= 2) {
            arkTSModuleName = dir[dir.size - 2]
        }
    } else {
        let dir = cla.arkpath.split("/")
        if (dir.size >= 2) {
            arkTSModuleName = dir[dir.size - 2]
        }
    }
    arkTSModuleName = if (gconfig.is3rd && moduleFullName != gconfig.typeDeclFile) {
        arkTSModuleName + "_" + removeTsSuffix(moduleName)
    } else {
        arkTSModuleName
    }
    gconfig.load(transform, prefix + moduleName, name, arkTSModuleName, outCJPath, fileName)
    gconfig.showConfig()
}

func getArrayFromJson(dataModel: DataModelStruct, key: String): JsonArray {
    return JsonArray.fromStr(dataModel.get(key).toJson().toString()).asArray()
}

func getFiles(fileInfos: ArrayList<FileInfo>, dir: Path, inputType!: InputType = InputType.ARKTS): Unit {
    let files = Directory.readFrom(dir)
    for (f in files) {
        if (f.isSymbolicLink()) {
        } else if (f.isDirectory()) {
            getFiles(fileInfos, f.path, inputType: inputType)
        } else if (f.isRegular()) {
            let fileName = f.path.fileName
            match (inputType) {
                case InputType.ARKTS =>
                    if (fileName.endsWith(".d.ts") || fileName.endsWith(".d.ets")) {
                        fileInfos.add(f)
                    }
                case InputType.C =>
                    if (fileName.endsWith(".h")) {
                        fileInfos.add(f)
                    }
            }
        }
    }
}

func analyseType(dms: DataModelStruct, transform: Transform, nameSpace: NameSpace) {
    let typeArray = getArrayFromJson(dms, "type")
    for (i in 0..typeArray.size()) {
        let result = TypeType.deserialize(DataModel.fromJson(typeArray[i]))
        transform.types.add(result.name)
        nameSpace.types.add(result)
    }
}

func analyseConst(dms: DataModelStruct, transform: Transform, nameSpace: NameSpace) {
    let constArray = getArrayFromJson(dms, "variable")
    for (i in 0..constArray.size()) {
        let result = VariableType.deserialize(DataModel.fromJson(constArray[i]))
        transform.consts.add(result.name)
        nameSpace.consts.add(result)
    }
}

func analyseEnums(dms: DataModelStruct, transform: Transform, nameSpace: NameSpace) {
    let enumArray = getArrayFromJson(dms, "enum")
    for (i in 0..enumArray.size()) {
        let result = EnumType.deserialize(DataModel.fromJson(enumArray[i]))
        transform.enums.add(result.name)
        nameSpace.enums.add(result)
    }
}

func analyseClasses(dms: DataModelStruct, transform: Transform, nameSpace: NameSpace) {
    let classArray = getArrayFromJson(dms, "class")
    for (i in 0..classArray.size()) {
        let result = ObjectType.deserialize(DataModel.fromJson(classArray[i]))
        transform.classes.add(result.name)
        if (result.parents.size > 0) {
            transform.baseClasses.add(result.parents[0])
        }
        result.nameSpace = nameSpace
        nameSpace.classes[result.name] = result
        for (parent in result.parents) {
            if (!nameSpace.childrenMap.contains(parent)) {
                nameSpace.childrenMap[parent] = ArrayList<String>()
            }
            nameSpace.childrenMap[parent].add(result.name)
        }
    }
}

func analyseInterfaces(dms: DataModelStruct, transform: Transform, nameSpace: NameSpace) {
    let interArray = getArrayFromJson(dms, "interface")
    for (i in 0..interArray.size()) {
        let result = ObjectType.deserialize(DataModel.fromJson(interArray[i]))
        transform.interfaces.add(result.name)
        if (result.parents.size > 0) {
            transform.baseInterfaces.add(result.parents[0])
        }
        result.nameSpace = nameSpace
        nameSpace.interfaces[result.name] = result
        for (parent in result.parents) {
            if (!nameSpace.childrenMap.contains(parent)) {
                nameSpace.childrenMap[parent] = ArrayList<String>()
            }
            nameSpace.childrenMap[parent].add(result.name)
        }
    }
}

func analyseGlobalVariables(dms: DataModelStruct, transform: Transform, nameSpace: NameSpace) {
    let methodArray = getArrayFromJson(dms, "method")
    for (i in 0..methodArray.size()) {
        let result = MethodType.deserialize(DataModel.fromJson(methodArray[i]))
        result.namespace = nameSpace
        nameSpace.methods.add(result)
    }

    transform.namespaces.add(nameSpace)
}

func analyseImport(dms: DataModelStruct, transform: Transform) {
    let importArray = getArrayFromJson(dms, "import")
    for (i in 0..importArray.size()) {
        let dms1 = match (DataModel.fromJson(importArray[i])) {
            case data: DataModelStruct => data
            case _ => throw IllegalArgumentException("this data is not DataModelStruct")
        }
        let dms2 = match (dms1.get("info")) {
            case data: DataModelStruct => data
            case _ => throw IllegalArgumentException("this data is not DataModelStruct")
        }
        let result = String.deserialize(dms2.get("name"))
        transform.importInfo.add(result)
    }
}

func dfs(contents: JsonValue, track: ArrayList<String>, transform: Transform): Unit {

    //解析json
    let dm = DataModel.fromJson(JsonValue.fromStr(contents.toString()))
    let dms = (dm as DataModelStruct) ?? throw IllegalArgumentException("this data is not DataModelStruct")

    let info = HashMap<String, String>.deserialize(dms.get("info"))
    if (info.size > 0) {
        track.add(info["name"]) //track用于记录namespace层级关系
    }

    let nameSpace: NameSpace = NameSpace()
    nameSpace.spacePath = String.join(track.toArray(), delimiter: "_")

    //解析type
    analyseType(dms, transform, nameSpace);

    //解析const
    analyseConst(dms, transform, nameSpace);

    //解析enums
    analyseEnums(dms, transform, nameSpace);

    //解析classes
    analyseClasses(dms, transform, nameSpace);

    //解析interfaces
    analyseInterfaces(dms, transform, nameSpace);

    //解析全局函数
    analyseGlobalVariables(dms, transform, nameSpace);

    //解析import
    analyseImport(dms, transform);

    //解析symbols
    match (dms.get("symbols")) {
        case symbols: DataModelStruct =>
            let tmpMap = HashMap<String, String>.deserialize(symbols)
            for ((k, v) in tmpMap) {
                transform.symbols[k] = v
            }
        case _ => ()
    }

    let nameSpaceArray = getArrayFromJson(dms, "module")
    if (nameSpaceArray.size() == 0) {
        return
    }
    for (i in 0..nameSpaceArray.size()) {
        dfs(nameSpaceArray[i], track, transform)
    }
}

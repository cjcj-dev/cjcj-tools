package cjhead

import std.collection.*
import std.env.getVariable
import std.regex.*
import cjcj::utils.FileUtil

let helpText = "Usage:  cjhead [OPTION...]\n\nOPTION:\n  -i,              Input file or directory\n  -o,              Output directory or file (default: .)\n  -p,              Merge each package into one .cj.d file\n  --enable-local-mode, Parse local syntax and omit local-only signatures\n  --import-path,   Cjo path to scan (repeatable)\n  --macro-path,    Macro path to resolve the macro (repeatable)\n  --exclude,       File of exclusion regular expressions\n  --target,        Target triple of the package, e.g. wasm32-js (default: host)\n  --lang,          Language of messages: auto, zh or en (default: auto)\n  -h,              Print help\n"
let helpTextZh = "用法：  cjhead [选项...]\n\n选项：\n  -i,              输入文件或目录\n  -o,              输出目录或文件（默认：.）\n  -p,              将每个包合并为一个 .cj.d 文件\n  --enable-local-mode, 只解析本地语法，并省略仅本地可见的签名\n  --import-path,   要扫描的 cjo 路径（可重复指定）\n  --macro-path,    用于解析宏的宏路径（可重复指定）\n  --exclude,       包含排除用正则表达式的文件\n  --target,        包的目标平台三元组，例如 wasm32-js（默认：本机）\n  --lang,          消息的语言：auto、zh 或 en（默认：auto）\n  -h,              显示帮助信息\n"

class HeadOptions {
    var input = ""
    var output = "."
    var packageMode = false
    var localMode = false
    var help = false
    var target = ""
    let importPaths = ArrayList<String>()
    let macroPaths = ArrayList<String>()
    let excludes = ArrayList<Regex>()

    func parse(args: Array<String>): Unit {
        if (args.isEmpty()) { help = true; return }
        var i: Int64 = 0
        while (i < args.size) {
            let arg = args[i]
            if (arg == "-h") { help = true; return }
            if (arg == "--enable-local-mode") { localMode = true; i++; continue }
            if (arg == "-p") { packageMode = true; i++; continue }
            if (!["-i", "-o", "--import-path", "--macro-path", "--exclude", "--target"].contains(arg)) {
                throw Exception(tr("Unknown option: ", "未知选项：") + arg)
            }
            if (i + 1 >= args.size) { throw Exception(tr("Missing value for ", "缺少选项值：") + arg) }
            let value = args[i + 1]
            if (arg == "-o") { output = value }
            else if (arg == "--target") { target = value }
            else {
                let path = FileUtil.GetAbsPath(value) ?? throw Exception(tr("Invalid argument value: ",
                    "无效的参数值：") + value)
                if (arg == "-i") { input = path }
                if (arg == "--import-path") { importPaths.add(path) }
                if (arg == "--macro-path") { macroPaths.add(path) }
                if (arg == "--exclude") {
                    let (ok, content, reason) = readText(path)
                    if (!ok) { throw Exception(reason) }
                    for (line in content.split("\n")) {
                        let pattern = line.trimAsciiEnd()
                        if (pattern.isEmpty()) { continue }
                        try { excludes.add(Regex(pattern)) }
                        catch (e: Exception) { println(tr("invalid regex : ", "无效的正则表达式：") + pattern + " " + e.message) }
                    }
                }
            }
            i += 2
        }
        if (input.isEmpty()) { throw Exception(tr("Missing input: -i <file or directory>",
            "缺少输入：-i <文件或目录>")) }
        if (output.isEmpty()) { throw Exception(tr("Empty output path", "输出路径为空")) }
        if ((getVariable("CANGJIE_HOME") ?? "").isEmpty()) {
            throw Exception(tr("can not find CANGJIE_HOME, please setup CANGJIE_HOME",
                "找不到 CANGJIE_HOME，请设置 CANGJIE_HOME"))
        }
    }

    func excluded(path: String): Bool {
        for (pattern in excludes) {
            if (pattern.find(path).isSome()) { return true }
        }
        return false
    }
}

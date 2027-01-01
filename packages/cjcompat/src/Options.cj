package cjcompat

import std.collection.*
import std.env.*
import std.fs.Directory
import cjcj::utils.FileUtil
import cjcj::basic.CANGJIE_VERSION

@When[os == "Windows"]
const PATH_LIST_SEPARATOR: String = ";"
@When[os != "Windows"]
const PATH_LIST_SEPARATOR: String = ":"

class Options {
    var oldPath = ""
    var newPath = ""
    var api = false
    var abi = false
    var debug = false
    var end = false
    let paths = ArrayList<String>()
    init() {}
}

func Help(): Unit {
    println(tr("Usage: cjcompat --old /path/to/old.cjo --new /path/to/new.cjo [--api] [--abi] [--import-path /path]",
        "用法：cjcompat --old /path/to/old.cjo --new /path/to/new.cjo [--api] [--abi] [--import-path /path]"))
    println(tr("Options:\n   -h                      Show usage\n   -v                      Show version\n   --old <value>           Old library CJO\n   --new <value>           New library CJO\n   --import-path <value>   Add CJO search path (repeatable)\n   --api                   Enforce API compatibility\n   --abi                   Enforce ABI compatibility\n   --lang <auto|zh|en>     Language of messages (default: auto)",
        "选项：\n   -h                      显示用法\n   -v                      显示版本\n   --old <value>           旧版本库的 CJO\n   --new <value>           新版本库的 CJO\n   --import-path <value>   添加 CJO 搜索路径（可重复指定）\n   --api                   检查 API 兼容性\n   --abi                   检查 ABI 兼容性\n   --lang <auto|zh|en>     消息的语言（默认：auto）"))
}

func ParseOptions(args: Array<String>): Options {
    let opts = Options()
    let sdk = getVariable("CANGJIE_HOME") ?? ""
    if (sdk.isEmpty() || !FileUtil.IsDir(sdk)) {
        throw Exception(tr("Can not find realpath of CANGJIE_HOME, please setup CANGJIE_HOME",
            "找不到 CANGJIE_HOME 的真实路径，请设置 CANGJIE_HOME"))
    }
    if (args.isEmpty()) { Help(); opts.end = true; return opts }
    let options = args.iterator()
    while (let Some(arg) <- options.next()) {
        match (arg) {
            case "-h" => Help(); opts.end = true; return opts
            case "-v" => println("Cangjie Compliance: 1.3.0-alpha.08\nCangjie Compiler: " + CANGJIE_VERSION)
                opts.end = true; return opts
            case "--api" => opts.api = true
            case "--abi" => opts.abi = true
            case "--printDebugInfo" => opts.debug = true
            case "--old" | "--new" | "--import-path" =>
                let value = match (options.next()) {
                    case Some(v) where !v.startsWith("--") => v
                    case _ => throw Exception(tr("Option that requires an argument: ", "选项缺少参数：") + arg)
                }
                if (arg == "--old") {
                    if (!opts.oldPath.isEmpty()) { throw Exception(tr("Argument: --old, used more than once!",
                        "参数 --old 重复指定！")) }
                    opts.oldPath = value
                } else if (arg == "--new") {
                    if (!opts.newPath.isEmpty()) { throw Exception(tr("Argument: --new, used more than once!",
                        "参数 --new 重复指定！")) }
                    opts.newPath = value
                } else { opts.paths.add(value) }
            case _ => throw Exception(tr("Illegal option: ", "非法选项：") + arg)
        }
    }
    if (!opts.oldPath.endsWith(".cjo")) { throw Exception(tr("Essential argument --old wrong or missing!",
        "必需参数 --old 错误或缺失！")) }
    if (!opts.newPath.endsWith(".cjo")) { throw Exception(tr("Essential argument --new wrong or missing!",
        "必需参数 --new 错误或缺失！")) }
    if (!opts.api && !opts.abi) { opts.api = true; opts.abi = true }
    let envPaths = getVariable("CANGJIE_PATH") ?? ""
    for (value in envPaths.split(PATH_LIST_SEPARATOR)) { if (!value.isEmpty()) { opts.paths.add(value) } }
    let modules = sdk + "/modules"
    if (FileUtil.IsDir(modules)) {
        opts.paths.add(modules)
        for (entry in Directory.readFrom(modules)) {
            if (entry.isDirectory()) { opts.paths.add(entry.path.toString()) }
        }
    }
    return opts
}

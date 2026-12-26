package cjfmt

import std.fs.*
import std.collection.*
import std.io.{readToEnd, SeekPosition}

let usage = "Usage:\ncjfmt -f fileName [-o fileName] [-l start:end] [-c config]\ncjfmt -d fileDir [-o fileDir] [-c config]\n-h Show usage\n-v Show version\n--lang <auto|zh|en> Language of messages (default: auto)"
let usageZh = "用法：\ncjfmt -f 文件名 [-o 文件名] [-l 起始行:结束行] [-c 配置文件]\ncjfmt -d 目录 [-o 目录] [-c 配置文件]\n-h 显示用法\n-v 显示版本\n--lang <auto|zh|en> 消息的语言（默认：auto）"

func parseFormattingSource(input: String, value: String, stage: String): Syntax {
    try { return Syntax(input, value) }
    catch (e: Exception) { throw Exception("${stage}: ${input}: ${e}") }
}

func formatBytes(input: String, bytes: Array<UInt8>, options: Options, args: Arguments): Array<UInt8> {
    var raw = ""
    try { raw = String.fromUtf8(bytes) }
    catch (e: Exception) {
        println(tr("Warning: invalid UTF-8; original source retained: ${input}", "警告：无效的 UTF-8，保留原始源码：${input}"))
        return bytes
    }
    let bom = if (raw.startsWith("\u{FEFF}")) { "\u{FEFF}" } else { "" }
    let text = raw[bom.size..]
    let syntax = parseFormattingSource(input, text, "reading syntax")
    var formatted = text
    if (syntax.valid) {
        try { formatted = formatSource(syntax, options, args) }
        catch (e: Exception) { throw Exception("rendering: ${input}: ${e}") }
        let checked = parseFormattingSource(input, formatted, "checking formatted syntax")
        if (!syntax.sameProgram(checked)) {
            println(tr("Warning: formatting changed syntax (${syntax.difference}); original source retained: ${input}",
                "警告：格式化改变了语法（${syntax.difference}），保留原始源码：${input}"))
            formatted = text
        }
    } else { println(tr("Warning: cannot parse; original source retained: ${input}", "警告：无法解析，保留原始源码：${input}")) }
    return (bom + formatted).toArray()
}

func formatFile(input: String, output: String, options: Options, args: Arguments): Unit {
    let source = canonicalize(input)
    if (!FileInfo(source).isRegular()) { throw FSException(tr("Source is not a regular file: '${input}'",
        "源码不是普通文件：'${input}'")) }
    let inPlace = input == output || (exists(output) && canonicalize(output) == source)
    var formatted = Array<UInt8>()
    try (file = File(source, if (inPlace) { OpenMode.ReadWrite } else { OpenMode.Read })) {
        verifyFormatSource(file, input)
        let bytes = formatBytes(input, readToEnd(file), options, args)
        if (inPlace) {
            file.seek(SeekPosition.Begin(0))
            file.write(bytes)
            file.setLength(bytes.size)
        }
        formatted = bytes
    }
    if (!inPlace) { File.writeTo(output, formatted) }
}

@When[os == "Windows"]
func verifyFormatSource(file: File, input: String): Unit {
    if (file.length < 0) { throw FSException(tr("Source is not a regular file: '${input}'",
        "源码不是普通文件：'${input}'")) }
}

@When[os != "Windows"]
func verifyFormatSource(file: File, input: String): Unit {
    // Reject non-seekable handles before reading, including when an entry was
    // changed between the directory scan and the open.
    if (file.length < 0) { throw FSException(tr("Source is not a regular file: '${input}'",
        "源码不是普通文件：'${input}'")) }
    file.seek(SeekPosition.Begin(0))
}

func formatDirectory(input: Path, output: Path, options: Options, args: Arguments,
    ancestors: HashSet<String>, outputRoot: Option<Path>): Unit {
    let identity = canonicalize(input).toString()
    if (!ancestors.add(identity)) {
        eprintln(tr("Warning: skipping directory link cycle at '${input}'", "警告：跳过位于 '${input}' 的循环目录链接"))
        return
    }
    try {
        let entries = Directory.readFrom(Path(identity))
        for (entry in entries) {
            let source = entry.path
            if (entry.isSymbolicLink() && !exists(source)) { continue }
            let target = output.join(source.fileName)
            let resolved = FileInfo(canonicalize(source))
            if (outputRoot.map { root => resolved.path == root } ?? false) { continue }
            if (resolved.isDirectory()) {
                if (ancestors.contains(resolved.path.toString())) {
                    eprintln(tr("Warning: skipping directory link cycle at '${source}'",
                        "警告：跳过位于 '${source}' 的循环目录链接"))
                    continue
                }
                if (!exists(target)) { Directory.create(target, recursive: true) }
                formatDirectory(source, target, options, args, ancestors, outputRoot)
            } else if (source.toString().endsWith(".cj")) {
                if (resolved.isRegular()) { formatFile(source.toString(), target.toString(), options, args) }
                else { eprintln(tr("Warning: skipping non-regular source '${source}'",
                    "警告：跳过非普通文件 '${source}'")) }
            }
        }
    } finally { ancestors.remove(identity) }
}

main(args: Array<String>): Int64 {
    let arguments = extractLocaleOption(args) ?? return 1
    try {
        let action = parseArguments(arguments)
        if (action.help) { println(tr(usage, usageZh)); return 0 }
        if (action.version) { println("cjfmt Version: 1.3.0-alpha.08"); return 0 }
        let options = readOptions(action.config)
        if (action.directory) {
            validatePath(action.input, "*|;&$><`?!\n")
            action.first = 0; action.last = Int64.Max
            let target = if (action.output.isEmpty()) { action.input } else { action.output }
            if (!exists(target)) { Directory.create(target, recursive: true) }
            let sourceRoot = canonicalize(action.input)
            let destination = canonicalize(target)
            let outputRoot: Option<Path> = if (destination == sourceRoot) { None } else { Some(destination) }
            formatDirectory(sourceRoot, destination, options, action, HashSet<String>(), outputRoot)
        } else {
            if (!action.input.endsWith(".cj") || action.input.size < 4) {
                throw Exception(tr("CangjieFormat only support Cangjie source code file!",
                    "cjfmt 仅支持仓颉源码文件！"))
            }
            var target = action.output
            if (target.isEmpty()) { target = action.input }
            else if (!target.contains(".cj") || target.size < 4) { target += ".cj" }
            formatFile(action.input, target, options, action)
        }
        println(tr("Formatting complete.", "格式化完成。"))
        return 0
    } catch (e: Exception) { eprintln(e.message); return 1 }
}

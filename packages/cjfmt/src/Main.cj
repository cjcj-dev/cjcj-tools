package cjfmt

import std.fs.*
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
        if (formatted == text) { return bytes }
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
        let original = readToEnd(file)
        let bytes = formatBytes(input, original, options, args)
        if (inPlace && bytes != original) {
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
            formatDirectory(action, options)
        } else {
            if (!action.input.endsWith(".cj") || action.input.size < 4) {
                throw Exception(tr("CangjieFormat only support Cangjie source code file!",
                    "cjfmt 仅支持仓颉源码文件！"))
            }
            var target = action.output
            if (target.isEmpty()) { target = action.input }
            else {
                let parent = Path(target).parent
                if (!parent.isEmpty() && (!exists(parent) || !FileInfo(canonicalize(parent)).isDirectory())) {
                    throw FSException(tr("Cannot resolve output directory: ${parent}", "无法解析输出目录：${parent}"))
                }
                if (!target.endsWith(".cj") || target.size < 4) {
                    target += ".cj"
                    if (exists(target) && sameFile(action.input, target)) {
                        throw FSException(tr("Adding .cj may overwrite the source file.", "添加 .cj 后缀可能覆盖源文件。"))
                    }
                }
            }
            formatFile(action.input, target, options, action)
        }
        println(tr("Formatting complete.", "格式化完成。"))
        return 0
    } catch (e: Exception) { eprintln(e.message); return 1 }
}

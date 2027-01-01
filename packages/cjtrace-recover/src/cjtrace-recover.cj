// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjtrace_recover

import std.argopt.*
import std.collection.*
import std.env.getVariable
import std.fs.*
import std.regex.*
import cjcj::mangle.Demangle

var symbolMap = HashMap<String, (String, String)>()

// Self-contained on purpose: this tool must build against any SDK or frontend revision.
// The locale contract is shared with cjc and cjpm: keep the precedence and normalization in step.
enum Locale {
	| EN
	| ZH
}

private var activeLocale: ?Locale = None

private func parseLocaleSpec(raw: String): ?Locale {
	let value = raw.trimAscii().toAsciiLower().replace("-", "_").replace(".", "_")
	if (value == "zh" || value.startsWith("zh_") || value == "chinese") {
		return Some(ZH)
	}
	if (value.isEmpty() || value == "en" || value.startsWith("en_") || value == "c" || value.startsWith("c_") ||
		value == "posix") {
		return Some(EN)
	}
	return None
}

private func detectLocaleFromEnv(): Locale {
	for (name in ["CJCJ_LANG", "LC_ALL", "LC_MESSAGES", "LANG"]) {
		let value = getVariable(name) ?? ""
		if (!value.trimAscii().isEmpty()) {
			return parseLocaleSpec(value) ?? EN
		}
	}
	return EN
}

func tr(en: String, zh: String): String {
	let locale = activeLocale ?? detectLocaleFromEnv()
	activeLocale = locale
	return match (locale) {
		case ZH => zh
		case EN => en
	}
}

private func applyLocaleOption(raw: String): Bool {
	if (raw.trimAscii().toAsciiLower() == "auto") {
		activeLocale = detectLocaleFromEnv()
		return true
	}
	let locale = parseLocaleSpec(raw) ?? return false
	activeLocale = locale
	return true
}

/**
 * Consume every '--lang' before the command line is interpreted. Arguments after '--' are left alone.
 * Returns None after reporting an invalid or missing value.
 */
func extractLocaleOption(args: Array<String>): ?Array<String> {
	let rest = ArrayList<String>()
	var index: Int64 = 0
	while (index < args.size) {
		let arg = args[index]
		index++
		if (arg == "--") {
			rest.add(all: args[index - 1..])
			break
		}
		if (arg != "--lang" && !arg.startsWith("--lang=")) {
			rest.add(arg)
			continue
		}
		var value = arg.removePrefix("--lang").removePrefix("=")
		if (arg == "--lang") {
			if (index >= args.size) {
				eprintln(tr("Error: the '--lang' option needs a value, expected auto, zh or en",
					"错误：选项 '--lang' 需要一个值，可选值为 auto、zh 或 en"))
				return None
			}
			value = args[index]
			index++
		}
		if (!applyLocaleOption(value)) {
			eprintln(tr("Error: invalid value '${value}' for option '--lang', expected auto, zh or en",
				"错误：选项 '--lang' 的值 '${value}' 无效，可选值为 auto、zh 或 en"))
			return None
		}
	}
	return Some(rest.toArray())
}

func usage() {
	let usage = """
Usage: cjtrace-recover OPTION

Use symbol mapping files to recover obfuscated exception stacktrace. The supported options are:
\t-f <file>\tpath to the obfuscated exception stacktrace file
\t-m <file,...>\tpath to the symbol mapping files
\t-h\t\tdisplay this help and exit
\t-v\t\tprint version of cjtrace-recover
\t--lang <auto|zh|en>\tlanguage of messages (default: auto)
"""
	let usageZh = """
用法：cjtrace-recover 选项

使用符号映射文件还原混淆后的异常栈。支持以下选项：
\t-f <file>\t混淆后的异常栈文件路径
\t-m <file,...>\t符号映射文件路径
\t-h\t\t显示此帮助信息并退出
\t-v\t\t打印 cjtrace-recover 的版本
\t--lang <auto|zh|en>\t消息的语言（默认：auto）
"""
	println(tr(usage, usageZh))
}

func printVersion() {
	println("Cangjie Trace Recover: 1.3.0-alpha.08")
}

func needMoreInformation() {
	eprintln(tr("Try: 'cjtrace-recover -h' for more information.", "使用 'cjtrace-recover -h' 查看详细信息。"))
}

func getDemangle(name: String) {
	try {
		let demangle = Demangle(name)
		let pkg = demangle.GetPkgName()
		return pkg + (if (pkg.isEmpty()) { "" } else { "." }) + demangle.GetFullName()
	} catch (e: Exception) {
		// The original native API returned the input when parsing failed.
		return name
	}
}

func getFileContent(fileName: String): (Array<Byte>, Bool) {
	try {
		let bytes = File.readFrom(fileName)
		if (bytes.isEmpty()) {
			throw IllegalArgumentException("The file is empty.")
		}
		return (bytes, true)
	}  catch (e: Exception) {
		eprintln(e.message)
		eprintln(tr("Error: failed to read file '${fileName}'", "错误：读取文件 '${fileName}' 失败"))
		return ([], false)
	}
}

func splitByChar(bytesBuf: ArrayList<Byte>, separator: Byte, deleteEmpty!: Bool = true) {
	var res = ArrayList<ArrayList<Byte>>()
	var pos = 0
	var curr = ArrayList<Byte>()
	while (pos < bytesBuf.size) {
		let isCR = separator == b'\n' && bytesBuf[pos] == b'\r'
		if (bytesBuf[pos] == separator || isCR) {
			if (isCR && pos + 1 < bytesBuf.size && bytesBuf[pos + 1] == b'\n') { pos++ }
			if (curr.size != 0 || !deleteEmpty) {
				res.add(curr)
				curr = ArrayList<Byte>()
			}
		} else {
			curr.add(bytesBuf[pos])
		}
		pos++
	}
	if (curr.size != 0 || !deleteEmpty) {
		res.add(curr)
	}

	return res
}

func byteArrayListToString(arrList: ArrayList<Byte>) {
	let bytes = arrList.toArray()
	try {
		return String.fromUtf8(bytes)
	} catch (_: Exception) {
		// Read only the invalid bytes as Latin-1 so that the rest of the line stays intact.
		let text = StringBuilder()
		var index = 0
		while (index < bytes.size) {
			try {
				let (char, size) = Rune.fromUtf8(bytes, index)
				text.append(char)
				index += size
			} catch (_: Exception) {
				text.append(Rune(bytes[index]))
				index++
			}
		}
		return text.toString()
	}
}

func getAllMapping(fileNames: String): Bool {
	var names = splitByChar(ArrayList<Byte>(fileNames), UInt8(UInt32(r',')), deleteEmpty: false)
	for (i in 0..names.size) {
		if (!getMapping(byteArrayListToString(names[i]))) {
			return false
		}
	}
	return true
}

func getMapping(fileName: String): Bool {
	var (bytesBuf, succ) = getFileContent(fileName)
	if (!succ) {
		return false
	}

	var lines = splitByChar(ArrayList<Byte>(bytesBuf), UInt8(UInt32(r'\n')))
	for (i in 0..lines.size) {
		let line = lines[i]
		let items = splitByChar(line, UInt8(UInt32(r' ')))
		// A line should contains original name and obfuscated name,
		// or original name, obfuscated name and path.
		// So there should be 2 or 3 item in a line.
		if (items.size < 2 || items.size > 3) {
			eprintln(tr("Error: Invalid mapping file '${fileName}'", "错误：无效的映射文件 '${fileName}'"))
			return false
		}

		var oriName = byteArrayListToString(items[0])
		var obfName = byteArrayListToString(items[1])
		var path = ""
		if (items.size == 3) {
			path = byteArrayListToString(items[2])
		}
		if (symbolMap.contains(obfName)) {
			let (existName, existPath) = symbolMap[obfName]
			if (existName != oriName || (existPath != path && existPath.size != 0 && path.size != 0)) {
				eprintln(tr("Error: Duplicate symbol '${obfName}'", "错误：符号 '${obfName}' 重复"))
				return false
			} else if (path.size == 0) {
				continue
			}
		}
		symbolMap.add(obfName, (oriName, path))
	}

	return true
}

func needFilt(name: String): Bool {
	let nameList = [
		"user.main",
        "cj_entry$",
        "_CN8std$core",
        "rt$"
	]
	for (i in 0..nameList.size) {
		if (name == nameList[i]) {
			return true
		}
	}
	return false
}

func recoverTrace(fileName: String): (String, Bool) {
	var (bytesBuf, succ) = getFileContent(fileName)
	let findPatten = Regex(#"^\s*at [^\s(]+\(.*:\S*\)$"#)
	let replaceNamePatten = Regex(#"at [^\s(]*\("#)
	let replacePathPatten = Regex(#"\(SOURCE:"#)
	let replaceNumberPatten = Regex(#":0\)"#)
	var res = ""
	if (!succ) {
		return ("", false)
	}

	var lines = if (bytesBuf.isEmpty()) {
		ArrayList<ArrayList<Byte>>()
	} else {
		let splitLines = splitByChar(ArrayList<Byte>(bytesBuf), UInt8(UInt32(r'\n')), deleteEmpty: false)
		let last = bytesBuf[bytesBuf.size - 1]
		if (last == b'\n' || last == b'\r') {
			splitLines.remove(at: splitLines.size - 1)
		}
		splitLines
	}
	for (i in 0..lines.size) {
		var strLine = byteArrayListToString(lines[i])
		if (findPatten.find(strLine)?.matchString() != Some(strLine)) {
			res = res + strLine + "\n"
			continue
		}
		var name = ""
		match (replaceNamePatten.find(strLine)) {
			case Some(md) =>
				var matchString = md.matchString()
				name = matchString[3..(matchString.size - 1)]
			case None =>
				res = res + strLine + "\n"
				continue
		}

		if (!symbolMap.contains(name) && name.startsWith("_")) {
			name = name[1..name.size]
		}

		if (!symbolMap.contains(name)) {
			res = res + strLine + "\n"
			continue
		}

		let (oriName, path) = symbolMap[name]
		if (needFilt(oriName)) {
			continue
		}

		let dem = getDemangle(oriName)
		if (dem.size == 0) {
			eprintln(tr("Error: Failed to demangle symbol '${oriName}'", "错误：符号 '${oriName}' 反修饰失败"))
			return ("", false)
		}
		strLine = replaceNamePatten.replace(strLine, "at " + dem + "(")
		strLine = replacePathPatten.replace(strLine, "(" + path + ":")
		strLine = replaceNumberPatten.replace(strLine, ")")

		res = res + strLine + "\n"
	}

	return (res, true)
}

main(arguments: Array<String>): Int64 {
	let args = extractLocaleOption(arguments) ?? return 1
	let str: String = "m:f:hv"
	let ao = ArgOpt(args, str, [])
	let map: HashMap<String, String> = ao.getArgumentsMap()
	let unparsedArgs = ao.getUnparseArgs()
	var mapFileNames: String
	var inputFileName: String

	for (arg in unparsedArgs) {
		if (arg == "-m" || arg == "-f") {
			continue
		}
		eprintln(tr("Error: invalid option '${unparsedArgs[0]}'", "错误：无效的选项 '${unparsedArgs[0]}'"))
		needMoreInformation()
		return 1
	}

	if (map.size == 0) {
		needMoreInformation()
		return 1
	}

	let helpOpt: Option<String> = map.get("-h")
    match (helpOpt) {
        case Some(v) =>
			usage();
			return 0;
        case _ => ();
    }

	let versionOpt: Option<String> = map.get("-v")
    match (versionOpt) {
        case Some(v) =>
			printVersion();
			return 0;
        case _ => ();
    }

	let mapOpt: Option<String> = map.get("-m")
	match (mapOpt) {
		case Some(v) => mapFileNames = v;
		case _ =>
			eprintln(tr("Error: Please specific mapping file with option '-m'", "错误：请使用选项 '-m' 指定映射文件"));
			return 1;
	}

	let inputOpt: Option<String> = map.get("-f")
	match (inputOpt) {
		case Some(v) => inputFileName = v;
		case _ =>
			eprintln(tr("Error: Please specific input file with option '-f'", "错误：请使用选项 '-f' 指定输入文件"));
			return 1;
	}

	if (!getAllMapping(mapFileNames)) {
		return 1;
	}

	let (res, succ) = recoverTrace(inputFileName);
	if (!succ) {
		return 1;
	}
	print(res);

	return 0
}

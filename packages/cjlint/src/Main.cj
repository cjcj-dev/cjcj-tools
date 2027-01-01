package cjlint

import cjcj::basic.Position
import cjcj::basic.{applyLocaleOption, resetLocaleFromEnv, tr}
import cjcj::utils.FileUtil
import std.fs.File as SourceFile
import std.fs.{Directory, FileInfo, canonicalize, exists}
import std.env.{getStdErr, getCommand}
import std.collection.*
import std.sort.*

func fail(message: String): Nothing { throw Exception(message) }
func errorln(message: String): Unit { getStdErr().write((message + "\n").toArray()) }

func helpText(): String {
    return tr(#"
Usage: cjlint [options]
   -h                    Show usage
   -v                    Show version
   -f <path>             Source directory or .cj file (repeatable)
   -e <patterns>         Exclude paths relative to source directory
   -o <path>             Report file or directory (default name cjReport)
   -r <json|csv>         Report format (default json)
   -c <directory>        Directory containing config/
   -m <directory>        Analysis SDK root containing modules/
   --import-path <path>  Import search path (repeatable)
   --target <triple>     Frontend target triple
   --cfg <name[=value]>  Conditional-compilation setting (repeatable)
   --target-features <f> Target feature list (repeatable)
   --freestanding        Analyze without the implicit runtime/prelude
   --compile-option <o>  Pass an additional compiler option through
   --ratchet-diff <base> Fail on findings on lines changed since a Git ref or compare a JSON report
   --baseline <file>     Compare findings against baseline JSON
   --lang <auto|zh|en>   Select diagnostic language
"#, #"
用法：cjlint [选项]
   -h                    显示用法
   -v                    显示版本
   -f <路径>             源码目录或 .cj 文件（可重复）
   -e <模式>             排除相对于源码目录的路径
   -o <路径>             报告文件或目录（默认名称 cjReport）
   -r <json|csv>         报告格式（默认 json）
   -c <目录>             包含 config/ 的目录
   -m <目录>             包含 modules/ 的分析 SDK 根目录
   --import-path <路径>  导入搜索路径（可重复）
   --target <三元组>     前端目标三元组
   --cfg <名称[=值]>     条件编译设置（可重复）
   --target-features <f> 目标特性列表（可重复）
   --freestanding        在没有隐式运行时和前导库的情况下分析
   --compile-option <o>  额外传递给编译器的选项
   --ratchet-diff <基线> 仅检查相对 Git 引用更改的行，或与基线 JSON 报告对比
   --baseline <文件>     与基线 JSON 报告对比
   --lang <auto|zh|en>   选择诊断语言
"#)
}

func configureLocale(args: Array<String>): Unit {
    resetLocaleFromEnv()
    let options = args.iterator()
    while (let Some(arg) <- options.next()) {
        if (arg == "--") { break }
        let value = if (arg == "--lang") {
            match (options.next()) {
                case Some(v) where !v.startsWith("-") => v
                case _ => fail(tr("Option requires an argument: --lang", "选项 --lang 需要参数。"))
            }
        } else if (arg.startsWith("--lang=")) { arg[7..] } else { continue }
        if (!applyLocaleOption(value)) {
            fail(tr("Invalid --lang value: " + value, "--lang 值无效：" + value))
        }
    }
}

class Options {
    prop source: String { get() { sources[0] } }
    let sources = ArrayList<String>()
    let inputs = ArrayList<String>()
    var output = ""
    var format = "json"
    var config = ""
    var modules = ""
    let importPaths = ArrayList<String>()
    var exclusions = ""
    var ratchetBaseline = ""
    var useGitDiff = false
    let frontendOptions = ArrayList<String>()
    var freestanding = false
    var executable = ""
    var applicationRoot = ""
    var showHelp = false
    var showVersion = false
    private func setRatchet(name: String, value: String): Unit {
        if (value.isEmpty()) { fail(tr("Option requires an argument: " + name, "选项需要参数：" + name)) }
        ratchetBaseline = value
        // Preserve the legacy JSON-file form. A directory can share a branch name.
        useGitDiff = name == "--ratchet-diff" && !(exists(value) && FileInfo(value).isRegular())
    }

    func parse(args: Array<String>): Unit {
        let options = args.iterator()
        while (let Some(name) <- options.next()) {
            if (name == "--lang") { options.next(); continue }
            if (name.startsWith("--lang=")) { continue }
            if (name == "-h" || name == "--help") { showHelp = true; return }
            if (name == "-v") { showVersion = true; return }
            if (name == "--freestanding") {
                freestanding = true
                frontendOptions.add(name)
                continue
            }
            if ((name.startsWith("--ratchet-diff=") || name.startsWith("--baseline=")) &&
                (let Some(split) <- name.indexOf("="))) {
                setRatchet(name[..split], name[split + 1..])
                continue
            }
            let valueOptions = ["-f", "-o", "-r", "-c", "-m", "-e", "--import-path",
                "--target", "--cfg", "--target-features", "--compile-option",
                "--ratchet-diff", "--baseline"]
            if (!valueOptions.contains(name)) { fail(tr("Illegal option: " + name, "非法选项：" + name)) }
            let value = match (options.next()) {
                case Some(v) where !valueOptions.contains(v) => v
                case _ => fail(tr("Option requires an argument: " + name, "选项需要参数：" + name))
            }
            match (name) {
                case "-f" => inputs.add(value)
                case "-o" => output = value
                case "-r" => format = value
                case "-c" => config = value
                case "-m" => modules = value
                case "-e" => exclusions = value
                case "--import-path" => importPaths.add(value)
                case "--ratchet-diff" | "--baseline" => setRatchet(name, value)
                case "--target" | "--cfg" | "--target-features" =>
                    frontendOptions.add(name); frontendOptions.add(value)
                case "--compile-option" => frontendOptions.add(value)
                case _ => fail(tr("Illegal option: " + name, "非法选项：" + name))
            }
        }
        if (format != "json" && format != "csv") {
            fail(tr("Unsupported report format: " + format, "不支持的报告格式：" + format))
        }
        let requested = inputs.toArray()
        inputs.clear()
        for (input in requested) {
            if (exists(input)) {
                addSource(input)
                continue
            }
            // Older invocations put several directories in one -f value.
            let dirs = input.split(" ", removeEmpty: true)
            if (dirs.size < 2 || !dirs.iterator().all { dir => exists(dir) && FileInfo(dir).isDirectory() }) {
                fail(tr("Source path does not exist: " + input, "源码路径不存在：" + input))
            }
            for (dir in dirs) { addSource(dir) }
        }
        if (sources.isEmpty()) { fail(tr("Source directory is required: -f <directory>", "必须指定源码目录：-f <目录>")) }
    }

    private func addSource(input: String): Unit {
        let absolute = FileUtil.GetAbsPath(input) ?? input
        let info = FileInfo(absolute)
        let root = if (info.isDirectory()) { absolute }
            else if (info.isRegular() && absolute.endsWith(".cj")) { FileUtil.GetDirPath(absolute) }
            else { fail(tr("Expected a directory or .cj file: " + input, "需要目录或 .cj 文件：" + input)) }
        if (!sources.contains(root)) { sources.add(root) }
        if (!inputs.contains(absolute)) { inputs.add(absolute) }
    }
}

func readJson(path: String): JsonValue {
    try { return JsonReader(String.fromUtf8(SourceFile.readFrom(path))).parse() }
    catch (e: Exception) { fail(tr("Cannot read configuration ${path}: ${e.message}", "无法读取配置 ${path}：${e.message}")) }
}

func loadRules(config: String): HashSet<String> {
    let root = readJson(FileUtil.JoinPath(config, "config/cjlint_rule_list.json"))
    if (root.kind != "object") { fail(tr("Rule configuration must be a JSON object", "规则配置必须是 JSON 对象")) }
    let list = root.field("RuleList")
    if (list.kind != "array") { fail(tr("RuleList must be a JSON array", "RuleList 必须是 JSON 数组")) }
    let selected = HashSet<String>()
    for (item in list.items) {
        let id = match (item.text().toAsciiUpper()) {
            case "ASSERTLESSTEST" => "G.TST.01"
            case "SLEEPINTEST" => "G.TST.02"
            case other => other
        }
        if (!allRuleIds.contains(id)) { fail(tr("Unknown rule: " + id, "未知规则：" + id)) }
        selected.add(id)
    }
    let missing = ArrayList<String>()
    for (id in allRuleIds) {
        if (selected.contains(id) && !portedRuleIds.contains(id) && !resolvedTypeRuleIds.contains(id) && !dataflowRuleIds.contains(id)) { missing.add(id) }
    }
    if (!missing.isEmpty()) {
        fail(tr("Selected rules still require implementation/frontend integration: " + String.join(missing.toArray(), delimiter: ", "),
            "选定的规则仍需要实现或前端集成：" + String.join(missing.toArray(), delimiter: "、")))
    }
    return selected
}

// Glob matching is only for file-selection controls; it never analyzes source.
func globMatch(pattern: Array<UInt8>, text: Array<UInt8>, p: Int64, t: Int64): Bool {
    if (p == pattern.size) { return t == text.size }
    if (pattern[p] == b'*') {
        var next = p + 1
        let recursive = next < pattern.size && pattern[next] == b'*'
        if (recursive) { next++ }
        if (recursive && next < pattern.size && pattern[next] == b'/' && globMatch(pattern, text, next + 1, t)) {
            return true
        }
        var end = t
        while (true) {
            if (globMatch(pattern, text, next, end)) { return true }
            if (end == text.size || (!recursive && text[end] == b'/')) { return false }
            end++
        }
    }
    if (t == text.size) { return false }
    if (pattern[p] == b'?') {
        return text[t] != b'/' && globMatch(pattern, text, p + 1, t + 1)
    }
    return pattern[p] == text[t] && globMatch(pattern, text, p + 1, t + 1)
}

func collectSources(directory: String, files: ArrayList<String>): Unit {
    // Errors propagate. An unreadable directory must never turn into a clean report.
    for (entry in Directory.readFrom(directory)) {
        if (entry.isSymbolicLink()) { continue }
        let path = FileUtil.JoinPath(directory, entry.name)
        if (entry.isDirectory()) { collectSources(path, files) }
        else if (entry.isRegular() && entry.name.endsWith(".cj")) { files.add(path) }
    }
}

func run(options: Options): Int64 {
    let selected = loadRules(options.config)
    let selection = SourceSelection(options)
    let controls = DiagnosticControls(options.config)
    let files = ArrayList<String>()
    for (input in options.inputs) {
        if (FileInfo(input).isDirectory()) { collectSources(input, files) } else { files.add(input) }
    }
    if (files.isEmpty()) { fail(tr("No Cangjie source files found in " + options.source, "在 " + options.source + " 中未找到仓颉源码文件")) }
    let sorted = files.toArray()
    sort(sorted)
    let findings = ArrayList<Finding>()
    let visited = HashSet<String>()
    let inputs = ArrayList<String>()
    var invalidEncoding = false
    for (path in sorted) {
        if (visited.contains(path)) { continue }
        visited.add(path)
        if (!selection.selected(path)) { continue }
        let bytes = SourceFile.readFrom(path)
        if (!validSourceUtf8(bytes)) {
            if (!selected.contains("G.FMT.01")) {
                fail(tr("Source is not valid UTF-8: " + path, "源码不是有效的 UTF-8：" + path))
            }
            let point = Position(0, 1, 1)
            findings.add(Finding(path, point, point, "G_FMT_01_encoding_UTF_8_information", [""]))
            errorln(tr("cjlint: Source is not valid UTF-8: " + path, "cjlint：源码不是有效的 UTF-8：" + path))
            invalidEncoding = true
            continue
        }
        inputs.add(path)
    }
    var frontendSucceeded = true
    if (!inputs.isEmpty()) { frontendSucceeded = analyzeWithFrontend(options, selected, inputs, findings, controls) }
    var outputFindings = normalizeFindings(findings, fromEmissionOrder: true)
    var ratchetFailed = false
    if (options.useGitDiff) {
        let current = outputFindings.size
        outputFindings = findingsOnChangedLines(options.ratchetBaseline, outputFindings, options.sources)
        ratchetFailed = !outputFindings.isEmpty()
        errorln(tr("cjlint ratchet-diff: current=${current}, changed=${outputFindings.size}",
            "cjlint ratchet-diff：当前=${current}，更改行=${outputFindings.size}"))
    } else if (!options.ratchetBaseline.isEmpty()) {
        let ratchet = computeRatchetDiff(options.ratchetBaseline, outputFindings, options.sources)
        outputFindings = ratchet.newFindings
        ratchetFailed = !ratchet.newFindings.isEmpty()
        errorln(tr("cjlint ratchet-diff: baseline=${ratchet.baselineTotal}, current=${ratchet.currentTotal}, new=${ratchet.newFindings.size}, resolved=${ratchet.resolvedCount}",
            "cjlint ratchet-diff：基线=${ratchet.baselineTotal}，当前=${ratchet.currentTotal}，新增=${ratchet.newFindings.size}，已消除=${ratchet.resolvedCount}"))
    }
    // Do not append to a previous JSON array: a second invocation replaces it.
    if (!options.output.isEmpty()) {
        var output = options.output
        if (output.endsWith("/") || (exists(output) && FileInfo(output).isDirectory())) {
            output = FileUtil.JoinPath(output, "cjReport")
        }
        if (!output.endsWith("." + options.format)) { output += "." + options.format }
        SourceFile.writeTo(output, renderReport(outputFindings, options.format).toArray())
    } else {
        for (finding in outputFindings) {
            println(finding.console())
        }
    }
    return if (invalidEncoding || !frontendSucceeded || ratchetFailed) { 1 } else { 0 }
}

main(args: Array<String>): Int64 {
    try {
        configureLocale(args)
        if (args.isEmpty()) { println(helpText()); return 0 }
        let options = Options()
        options.parse(args)
        if (options.showHelp) { println(helpText()); return 0 }
        if (options.showVersion) { println("cjlint 1.3.0-alpha.08 (Cangjie)"); return 0 }
        // The OS supplies the actual image of this process, including its drive
        // and .exe suffix on Windows. Its private modules live beside that image.
        options.executable = canonicalize(getCommand()).toString()
        options.applicationRoot = FileUtil.GetDirPath(FileUtil.GetDirPath(options.executable))
        if (options.config.isEmpty()) { options.config = options.applicationRoot }
        return run(options)
    } catch (e: Exception) {
        errorln(tr("cjlint: " + e.message, "cjlint：" + e.message))
        return 1
    }
}

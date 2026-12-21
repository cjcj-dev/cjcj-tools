package cjfmt

import std.fs.*
import std.collection.*
import std.io.{readToEnd, SeekPosition}

let usage = "Usage:\ncjfmt -f fileName [-o fileName] [-l start:end] [-c config]\ncjfmt -d fileDir [-o fileDir] [-c config]\n-h Show usage\n-v Show version"

func parseFormattingSource(input: String, value: String, stage: String): Syntax {
    try { return Syntax(input, value) }
    catch (e: Exception) { throw Exception("${stage}: ${input}: ${e}") }
}

func formatBytes(input: String, bytes: Array<UInt8>, options: Options, args: Arguments): Array<UInt8> {
    var raw = ""
    try { raw = String.fromUtf8(bytes) }
    catch (e: Exception) {
        println("Warning: invalid UTF-8; original source retained: ${input}")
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
            println("Warning: formatting changed syntax (${syntax.difference}); original source retained: ${input}")
            formatted = text
        }
    } else { println("Warning: cannot parse; original source retained: ${input}") }
    return (bom + formatted).toArray()
}

func formatFile(input: String, output: String, options: Options, args: Arguments): Unit {
    let source = canonicalize(input)
    if (!FileInfo(source).isRegular()) { throw FSException("Source is not a regular file: '${input}'") }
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
    if (file.length < 0) { throw FSException("Source is not a regular file: '${input}'") }
}

@When[os != "Windows"]
func verifyFormatSource(file: File, input: String): Unit {
    // Reject non-seekable handles before reading, including when an entry was
    // changed between the directory scan and the open.
    if (file.length < 0) { throw FSException("Source is not a regular file: '${input}'") }
    file.seek(SeekPosition.Begin(0))
}

func formatDirectory(input: Path, output: Path, options: Options, args: Arguments,
    ancestors: HashSet<String>, outputRoot: Option<Path>): Unit {
    let identity = canonicalize(input).toString()
    if (!ancestors.add(identity)) {
        eprintln("Warning: skipping directory link cycle at '${input}'")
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
                    eprintln("Warning: skipping directory link cycle at '${source}'")
                    continue
                }
                if (!exists(target)) { Directory.create(target, recursive: true) }
                formatDirectory(source, target, options, args, ancestors, outputRoot)
            } else if (source.toString().endsWith(".cj")) {
                if (resolved.isRegular()) { formatFile(source.toString(), target.toString(), options, args) }
                else { eprintln("Warning: skipping non-regular source '${source}'") }
            }
        }
    } finally { ancestors.remove(identity) }
}

main(args: Array<String>): Int64 {
    try {
        let action = parseArguments(args)
        if (action.help) { println(usage); return 0 }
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
                throw Exception("CangjieFormat only support Cangjie source code file!")
            }
            var target = action.output
            if (target.isEmpty()) { target = action.input }
            else if (!target.contains(".cj") || target.size < 4) { target += ".cj" }
            formatFile(action.input, target, options, action)
        }
        println("Formatting complete.")
        return 0
    } catch (e: Exception) { eprintln(e.message); return 1 }
}

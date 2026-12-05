package cangjie_lsp

import std.collection.*
import std.fs.*
import stdx.encoding.json.*
import cjcj::option.{CreateOptionTable, ArgList, ArgInstanceType, Group, ID, Kind}

// A standard arguments-based compilation database is the selected project.
// No workspace scan, build history, or package-name heuristic participates.
class ProjectCommand {
    let directory: String
    let arguments: Array<String>
    let moduleName: String
    let files = HashSet<String>()
    var hasSubpackages = false
    init(directory: String, arguments: Array<String>) {
        this.directory = directory; this.arguments = arguments
        this.moduleName = readModuleName(arguments)
    }
    func absolute(value: String): String {
        return if (Path(value).isAbsolute()) { value } else { Path(directory).join(value).toString() }
    }
    private static func readModuleName(arguments: Array<String>): String {
        let parsed = ArgList()
        if (!CreateOptionTable().ParseArgs(arguments, parsed)) {
            throw IllegalArgumentException("Invalid project module arguments")
        }
        for (option in parsed.optionArgs where option.info.GetID() == ID.MODULE_NAME) {
            return option.value
        }
        return ""
    }
    func semanticArguments(): Array<String> {
        let result = ArrayList<String>([arguments[0]])
        var i: Int64 = 1
        while (i < arguments.size) {
            let arg = arguments[i]
            if (arg == "--no-sub-pkg") { i++; continue }
            // Expand the exact selected source list, including in-memory overlays.
            if (arg == "-p") { i += 2; continue }
            if (arg.startsWith("--package=")) { i++; continue }
            if (arg.startsWith("@")) { throw IllegalArgumentException("Project response-file arguments are not supported") }
            if (arg == "--import-path" || arg == "--output-dir" || arg == "-o" || arg == "-L" || arg == "--sysroot") {
                if (i + 1 >= arguments.size) { throw IllegalArgumentException("Missing project path argument") }
                result.add(arg); result.add(absolute(arguments[i + 1])); i += 2; continue
            }
            var handled = false
            for (prefix in ["--import-path=", "--output-dir=", "--sysroot="]) {
                if (arg.startsWith(prefix)) { result.add(prefix + absolute(arg[prefix.size..])); handled = true; break }
            }
            if (!handled) {
                if (!arg.startsWith("-") && arg.endsWith(".cj")) { i++; continue }
                if (!arg.startsWith("-") && (arg.endsWith(".a") || arg.endsWith(".o"))) { result.add(absolute(arg)) }
                else { result.add(arg) }
            }
            i++
        }
        // A missing file accepted by the graph has an open editor snapshot.
        if (!hasSubpackages) { result.add("--no-sub-pkg") }
        for (file in files where exists(file)) { result.add(file) }
        // The database is a driver command. Use its real option metadata for
        // the same DRIVER/GLOBAL split as GenerateFrontendOptions; do not send
        // library/linker options to frontend-only CompilerInvocation.ParseArgs.
        let parsed = ArgList()
        if (!CreateOptionTable().ParseArgs(result.toArray(), parsed)) {
            throw IllegalArgumentException("Invalid project driver arguments")
        }
        let frontend = ArrayList<String>([result[0]])
        for (entry in parsed.entries) {
            if (entry.argInstanceType == ArgInstanceType.Input) {
                let value = parsed.inputArgs[entry.index].value
                if (!value.endsWith(".a") && !value.endsWith(".o")) { frontend.add(value) }
            } else {
                let option = parsed.optionArgs[entry.index]
                if (option.info.GetID() == ID.OUTPUT_FILE || option.info.BelongsGroup(Group.DRIVER)) { continue }
                frontend.add(option.name)
                if (option.info.GetKind() == Kind.SEPARATED) { frontend.add(option.value) }
            }
        }
        return frontend.toArray()
    }
}

class ProjectGraph {
    let commands = HashMap<String, ProjectCommand>()
    let files = HashMap<String, ProjectCommand>()
    init(database: String, contents: String, overlays: HashSet<String>, removed: HashSet<String>) {
        if (!Path(database).isAbsolute()) { throw IllegalArgumentException("compilationDatabase must be an absolute path") }
        let rows = JsonValue.fromStr(contents).asArray().getItems()
        if (rows.isEmpty()) { throw IllegalArgumentException("Empty compilation database") }
        for (row in rows) {
            let directory = documentPath(string(row, "directory"))
            let arguments = field(row, "arguments").asArray().getItems().map { value => value.asString().getValue() }
            if (arguments.isEmpty()) { throw IllegalArgumentException("Empty compiler arguments") }
            let rawFile = string(row, "file")
            let raw = if (Path(rawFile).isAbsolute()) { rawFile } else { Path(directory).join(rawFile).toString() }
            let file = documentPath(raw)
            if (!exists(file) && !overlays.contains(file)) {
                if (removed.contains(file)) { continue }
                throw IllegalArgumentException("Missing compilation database source: " + file)
            }
            let key = directory + "\u{0}" + field(row, "arguments").toString()
            if (!commands.contains(key)) { commands[key] = ProjectCommand(directory, arguments.toArray()) }
            let command = commands[key]
            if (files.contains(file)) { throw IllegalArgumentException("Ambiguous compilation database entry: " + file) }
            command.files.add(file); files[file] = command
        }
        // The selected source rows, including editor-only rows, determine which
        // packages still have immediate source subpackages after a file event.
        let parents = HashSet<String>()
        for (file in files.keys()) { parents.add(parent(parent(file))) }
        for ((file, command) in files where parents.contains(parent(file))) { command.hasSubpackages = true }
        // Validate all argument paths before publishing any semantic index.
        for (command in commands.values()) { let _ = command.semanticArguments() }
    }
}

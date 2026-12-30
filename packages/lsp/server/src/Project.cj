package cangjie_lsp

import std.collection.*
import std.fs.*
import std.sort.*
import stdx.encoding.json.*
import cjcj::option.{CreateOptionTable, ArgList, ArgInstanceType, Group, ID, Kind}

private func retainedSemanticOption(id: ID): Bool {
    return id == ID.TARGET || id == ID.TARGET_CPU || id == ID.TARGET_FEATURES ||
        id == ID.SYSROOT || id == ID.COMPILE_TARGET ||
        id == ID.FREESTANDING || id == ID.RUNTIME_ABI || id == ID.WASM_ASYNC ||
        id == ID.WASM_JSPI || id == ID.WASM_STACK_SWITCHING ||
        id == ID.WASM_WIDE_ARITHMETIC || id == ID.WASM_FP16 ||
        id == ID.WASM_WIT || id == ID.WASM_WORLD || id == ID.WASM_ADAPTER ||
        id == ID.CONDITIONAL_COMPILATION_CONFIG || id == ID.PLUGIN_PATH || id == ID.PLUGIN_OPTION
}

private func removeLangOptions(args: Array<String>): (Array<String>, Array<String>) {
    let parsed = ArrayList<String>(); let retained = ArrayList<String>()
    var i: Int64 = 0
    while (i < args.size) {
        let arg = args[i]
        if (arg == "--") {
            while (i < args.size) { parsed.add(args[i]); i++ }
            break
        }
        if (arg == "--lang") {
            retained.add(arg)
            if (i + 1 >= args.size) { throw IllegalArgumentException("Missing --lang value") }
            retained.add(args[i + 1]); i += 2; continue
        }
        if (arg.startsWith("--lang=")) { retained.add(arg); i++; continue }
        parsed.add(arg); i++
    }
    return (parsed.toArray(), retained.toArray())
}

// A standard arguments-based compilation database is the selected project.
// No workspace scan, build history, or package-name heuristic participates.
class ProjectCommand {
    let directory: String
    let arguments: Array<String>
    let moduleName: String
    let target: String
    let isMacro: Bool
    let files = HashSet<String>()
    var hasSubpackages = false
    private var validated: Option<Array<String>> = None
    init(directory: String, arguments: Array<String>) {
        this.directory = directory; this.arguments = arguments
        let (mod, tgt, mac) = readCommandMetadata(arguments)
        this.moduleName = mod
        this.target = tgt
        this.isMacro = mac
    }
    func absolute(value: String): String {
        return if (Path(value).isAbsolute()) { value } else { Path(directory).join(value).toString() }
    }
    private static func readCommandMetadata(arguments: Array<String>): (String, String, Bool) {
        let parsed = ArgList()
        var mod = ""
        var tgt = ""
        var mac = false
        if (!CreateOptionTable().ParseArgs(removeLangOptions(arguments)[0], parsed)) {
            for (i in 0..arguments.size) {
                if (arguments[i] == "--") { break }
                if (arguments[i] == "--module-name" && i + 1 < arguments.size) { mod = arguments[i + 1] }
                else if (arguments[i].startsWith("--module-name=")) { mod = arguments[i][14..] }
                else if (arguments[i] == "--target" && i + 1 < arguments.size) { tgt = arguments[i + 1] }
                else if (arguments[i].startsWith("--target=")) { tgt = arguments[i][9..] }
                else if (arguments[i] == "--compile-macro") { mac = true }
            }
            if (!mod.isEmpty() || !tgt.isEmpty() || mac) { return (mod, tgt, mac) }
            throw IllegalArgumentException("Invalid project module arguments")
        }
        for (option in parsed.optionArgs) {
            if (option.info.GetID() == ID.MODULE_NAME) { mod = option.value }
            else if (option.info.GetID() == ID.TARGET) { tgt = option.value }
            else if (option.info.GetID() == ID.COMPILE_MACRO) { mac = true }
        }
        return (mod, tgt, mac)
    }
    func semanticArguments(): Array<String> {
        // ProjectGraph validates once after finalizing files and subpackages.
        // Completion and rename share that exact command for this refresh.
        if (let Some(args) <- validated) { return args }
        let result = ArrayList<String>([arguments[0]])
        var i: Int64 = 1
        while (i < arguments.size) {
            let arg = arguments[i]
            if (arg == "--no-sub-pkg") { i++; continue }
            // Expand the exact selected source list, including in-memory overlays.
            if (arg == "-p") { i += 2; continue }
            if (arg.startsWith("--package=")) { i++; continue }
            if (arg.startsWith("@")) { throw IllegalArgumentException("Project response-file arguments are not supported") }
            // Consume opaque option values before classifying positional inputs
            // (a plugin value can itself end in .cj, .o or .a).
            if (arg == "--plugin-option" || arg == "--plugin-arg") {
                if (i + 1 >= arguments.size) { throw IllegalArgumentException("Missing plugin option") }
                result.add(arg); result.add(arguments[i + 1]); i += 2; continue
            }
            if (arg == "--import-path" || arg == "--output-dir" || arg == "-o" || arg == "-L" ||
                arg == "--sysroot" || arg == "--plugin") {
                if (i + 1 >= arguments.size) { throw IllegalArgumentException("Missing project path argument") }
                result.add(arg); result.add(absolute(arguments[i + 1])); i += 2; continue
            }
            var handled = false
            for (prefix in ["--import-path=", "--output-dir=", "--sysroot=", "--plugin="]) {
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
        let ordered = files.toArray()
        sort(ordered)
        for (file in ordered where exists(file)) { result.add(file) }
        // The database is a driver command. Use its real option metadata for
        // the same DRIVER/GLOBAL split as GenerateFrontendOptions, retaining
        // driver-owned semantic options for frontend-only CompilerInvocation.
        let (parseable, retained) = removeLangOptions(result.toArray())
        let parsed = ArgList()
        if (!CreateOptionTable().ParseArgs(parseable, parsed)) {
            throw IllegalArgumentException("Invalid project driver arguments")
        }
        let frontend = ArrayList<String>([result[0]])
        for (entry in parsed.entries) {
            if (entry.argInstanceType == ArgInstanceType.Input) {
                let value = parsed.inputArgs[entry.index].value
                if (!value.endsWith(".a") && !value.endsWith(".o")) { frontend.add(value) }
            } else {
                let option = parsed.optionArgs[entry.index]
                if (option.info.GetID() == ID.OUTPUT_FILE ||
                    (option.info.BelongsGroup(Group.DRIVER) && !retainedSemanticOption(option.info.GetID()))) { continue }
                frontend.add(option.name)
                if (option.info.GetKind() == Kind.SEPARATED) { frontend.add(option.value) }
            }
        }
        for (arg in retained) { frontend.add(arg) }
        let args = frontend.toArray()
        validated = Some(args)
        return args
    }
}

class ProjectGraph {
    let commands = HashMap<String, ProjectCommand>()
    let files = HashMap<String, ProjectCommand>()
    // Reuse parsed rows and validated driver options only for a complete
    // on-disk graph. Overlay-only or skipped rows need fresh selection.
    private let resolved = HashMap<String, String>()
    private var complete = true

    func pathsCurrent(): Bool {
        complete && resolved.all { raw, path => exists(raw) && documentPath(raw) == path }
    }

    init(database: String, contents: String, overlays: HashSet<String>, removed: HashSet<String>) {
        if (!Path(database).isAbsolute()) { throw IllegalArgumentException("compilationDatabase must be an absolute path") }
        let rows = JsonValue.fromStr(contents).asArray().getItems()
        if (rows.isEmpty()) { throw IllegalArgumentException("Empty compilation database") }
        let allCommands = HashMap<String, ProjectCommand>()
        let fileCandidates = HashMap<String, HashMap<String, (String, ProjectCommand)>>()
        for (row in rows) {
            let rawDirectory = string(row, "directory")
            let directory = documentPath(rawDirectory)
            resolved[rawDirectory] = directory
            let arguments = field(row, "arguments").asArray().getItems().map { value => value.asString().getValue() }
            if (arguments.isEmpty()) { throw IllegalArgumentException("Empty compiler arguments") }
            let rawFile = string(row, "file")
            let raw = if (Path(rawFile).isAbsolute()) { rawFile } else { Path(directory).join(rawFile).toString() }
            let file = documentPath(raw)
            resolved[raw] = file
            let present = exists(file)
            if (!present) { complete = false }
            if (!present && !overlays.contains(file)) {
                if (removed.contains(file)) { continue }
                throw IllegalArgumentException("Missing compilation database source: " + file)
            }
            let key = directory + "\u{0}" + field(row, "arguments").toString()
            if (!allCommands.contains(key)) { allCommands[key] = ProjectCommand(directory, arguments.toArray()) }
            let command = allCommands[key]
            if (!fileCandidates.contains(file)) { fileCandidates[file] = HashMap<String, (String, ProjectCommand)>() }
            let byTarget = fileCandidates[file]
            if (byTarget.contains(command.target)) {
                throw IllegalArgumentException("Ambiguous compilation database entry: " + file)
            }
            byTarget[command.target] = (key, command)
        }
        // Mixed-target workspaces (e.g. native app + Wasm plugin or cross-target + host macro)
        // emit distinct rows per target for shared dependencies. Select a consistent target per file.
        let targetCounts = HashMap<String, Int64>()
        for ((_, byTarget) in fileCandidates where byTarget.size == 1) {
            for ((target, (_, command)) in byTarget where !command.isMacro) {
                targetCounts[target] = (targetCounts.get(target) ?? 0) + 1
            }
        }
        var primaryTarget = ""
        var bestCount: Int64 = -1
        let countedTargets = targetCounts.keys().toArray()
        sort(countedTargets)
        for (target in countedTargets) {
            let count = targetCounts[target]
            if (count > bestCount || (count == bestCount && target.isEmpty())) {
                bestCount = count
                primaryTarget = target
            }
        }
        for ((file, byTarget) in fileCandidates) {
            let chosen = if (byTarget.size == 1) {
                byTarget.values().iterator().next().getOrThrow()
            } else if (let Some(entry) <- byTarget.get(primaryTarget)) {
                entry
            } else if (let Some(entry) <- byTarget.get("")) {
                entry
            } else {
                let targets = byTarget.keys().toArray()
                sort(targets)
                byTarget[targets[0]]
            }
            let (key, command) = chosen
            if (!commands.contains(key)) { commands[key] = command }
            command.files.add(file)
            files[file] = command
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

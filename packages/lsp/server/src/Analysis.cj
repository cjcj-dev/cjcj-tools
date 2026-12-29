package cangjie_lsp

import std.collection.*
import std.fs.*
import std.sort.*
import cangjie_lsp_core.*
import cangjie_lsp_protocol.*
import cjcj::basic.isZh
import cjcj::macro_pkg.{GetOpenedLibHandles, CloseSymbolTable}

// Cache only the current analysis and its most recent successful predecessor.
// Versions belong to the editor views, not the compiler input.
class PackageAnalysis {
    let sources: Array<DocumentSnapshot>
    let context: String
    let hashes: Array<Int64>
    let document: SemanticDocument
    init(sources: Array<DocumentSnapshot>, context: String, hashes: Array<Int64>, document: SemanticDocument) {
        this.sources = sources
        this.context = context
        this.hashes = hashes
        this.document = document
    }

    func matches(next: Array<DocumentSnapshot>, fingerprint: String, digests: Array<Int64>): Bool {
        if (context != fingerprint || sources.size != next.size) { return false }
        for (i in 0..sources.size) {
            if (hashes[i] != digests[i] || sources[i].uri != next[i].uri || sources[i].text != next[i].text) {
                return false
            }
        }
        true
    }

    func release(): Unit {
        document.compiler.DestroyASTResources()
        document.compiler.JoinDestroyASTResources()
    }
}

// The analysis worker is the sole user of the frontend and its library handles.
class AnalysisLibraries {
    private let macros = HashMap<String, String>()

    func refreshMacro(path: String, fingerprint: String): Unit {
        if (let Some(old) <- macros.get(path) && old != fingerprint) {
            // OpenMacroLibrary otherwise returns the previous implementation by path.
            for (handle in GetOpenedLibHandles() where handle.path == path && handle.opened) {
                if (CloseSymbolTable(handle) != 0 || handle.opened) {
                    throw IllegalStateException("Cannot reload macro library " + path)
                }
            }
        }
        macros[path] = fingerprint
    }
}

// Search the same flat and module-qualified layouts as the macro resolver.
// Memoize shared import directories for this refresh only.
class AnalysisInputs {
    private let directories = HashMap<String, String>()
    private let stamps = HashMap<String, String>()
    private let libraries: AnalysisLibraries
    private let database: String
    init(path: String, contents: String, libraries: AnalysisLibraries) {
        this.libraries = libraries
        database = path + "\u{0}" + contents.hashCode().toString()
    }

    private func stamp(path: String): String {
        if (let Some(saved) <- stamps.get(path)) { return saved }
        if (!exists(path)) { return path + ":missing" }
        // An equal-size rebuild can preserve even the exact timestamp. Share
        // the digest across packages only for this analysis refresh.
        var hasher = DefaultHasher()
        try (file = File(canonicalize(Path(path)), OpenMode.Read)) {
            let buffer = Array<Byte>(65536, repeat: 0)
            while (true) {
                let count = file.read(buffer)
                if (count == 0) { break }
                for (byte in buffer[..count]) { hasher.write(byte) }
            }
        }
        let result = path + ":" + hasher.finish().toString()
        stamps[path] = result
        result
    }

    private func artifacts(directory: String, nested: Bool): String {
        let key = directory + "\u{0}" + nested.toString()
        if (let Some(saved) <- directories.get(key)) { return saved }
        let inputs = ArrayList<String>()
        if (exists(directory) && FileInfo(directory).isDirectory()) {
            for (entry in Directory.readFrom(directory)) {
                let path = Path(directory).join(entry.name).toString()
                if (entry.isRegular() && (entry.name.endsWith(".cjo") || entry.name.startsWith("lib-macro_"))) {
                    let fingerprint = stamp(path)
                    inputs.add(fingerprint)
                    if (entry.name.startsWith("lib-macro_")) {
                        libraries.refreshMacro(path, fingerprint)
                    }
                } else if (nested && entry.isDirectory()) {
                    inputs.add(artifacts(path, false))
                }
            }
        }
        let sorted = inputs.toArray()
        sort(sorted)
        let result = String.join(sorted, delimiter: "\u{0}")
        directories[key] = result
        result
    }

    func context(sources: Array<DocumentSnapshot>, arguments: Array<String>, leaf: Bool): String {
        let parts = ArrayList<String>([database, leaf.toString(), isZh().toString()])
        for (source in sources) { parts.add(source.uri) }
        parts.add(all: arguments)
        for (i in 0..arguments.size) {
            let arg = arguments[i]
            if (arg == "--import-path" && i + 1 < arguments.size) { parts.add(artifacts(arguments[i + 1], true)) }
            if (arg.startsWith("--import-path=")) { parts.add(artifacts(arg[14..], true)) }
            if (arg == "--plugin" && i + 1 < arguments.size) { parts.add(stamp(arguments[i + 1])) }
            if (arg.startsWith("--plugin=")) { parts.add(stamp(arg[9..])) }
        }
        if (arguments.isEmpty()) { parts.add(artifacts(parent(sources[0].uri), false)) }
        return String.join(parts.toArray(), delimiter: "\u{0}")
    }
}

package cangjie_lsp

import std.collection.*
import std.fs.*
import std.sort.*
import cangjie_lsp_core.*
import cangjie_lsp_protocol.*
import cjcj::basic.{isZh, tr}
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

func canonicalArtifactPath(raw: String): String {
    try { documentPath(raw) } catch (_: Exception) { Path(raw).normalize().toString() }
}

func retainedReloadWarning(path: String): String {
    tr("Macro library " + path + " is retained in an isolated runtime namespace; restart the language server to reload it",
        "宏库 " + path + " 保留在隔离的运行时命名空间中；请重启语言服务器以重新加载")
}

// The analysis worker is the sole user of the frontend and its library handles.
class AnalysisLibraries {
    private let macros = HashMap<String, String>()
    private let logicalMacros = HashMap<String, (String, String)>()
    private let retainedLoaded = HashMap<String, String>()
    private let retainedLogical = HashMap<String, (String, String)>()

    func refreshMacro(path: String, fingerprint: String): Option<String> {
        let logical = Path(path).normalize().toString()
        let canonical = canonicalArtifactPath(path)
        let display = if (logical != canonical) { logical } else { canonical }
        if (let Some((loadedCanonical, loadedFp)) <- retainedLogical.get(logical)) {
            logicalMacros[logical] = (canonical, fingerprint)
            macros[canonical] = fingerprint
            if (loadedFp == fingerprint && loadedCanonical == canonical) {
                retainedLogical.remove(logical)
                retainedLoaded.remove(loadedCanonical)
                return None
            }
            return Some(retainedReloadWarning(display))
        }
        if (let Some(loaded) <- retainedLoaded.get(canonical)) {
            logicalMacros[logical] = (canonical, fingerprint)
            macros[canonical] = fingerprint
            if (loaded == fingerprint) {
                retainedLoaded.remove(canonical)
                retainedLogical.remove(logical)
                return None
            }
            return Some(retainedReloadWarning(display))
        }
        var warning: Option<String> = None
        var changed = false
        var prevCanonical = canonical
        var prevFingerprint = fingerprint
        if (let Some((oldCanonical, oldFp)) <- logicalMacros.get(logical)) {
            if (oldCanonical != canonical || oldFp != fingerprint) {
                changed = true
                prevCanonical = oldCanonical
                prevFingerprint = oldFp
            }
        } else if (let Some(oldFp) <- macros.get(canonical) && oldFp != fingerprint) {
            changed = true
            prevCanonical = canonical
            prevFingerprint = oldFp
        }
        if (changed) {
            // OpenMacroLibrary otherwise returns the previous implementation by path.
            for (handle in GetOpenedLibHandles() where handle.opened) {
                let handleLogical = Path(handle.path).normalize().toString()
                let handleCanonical = canonicalArtifactPath(handle.path)
                if (handleLogical != logical && handleCanonical != canonical && handleCanonical != prevCanonical) {
                    continue
                }
                if (handle.retain) {
                    // Libraries mapped into an isolated link namespace stay mapped
                    // until process exit. Keep editing alive and warn instead of wedging.
                    retainedLogical[logical] = (prevCanonical, prevFingerprint)
                    retainedLoaded[prevCanonical] = prevFingerprint
                    warning = Some(retainedReloadWarning(display))
                    continue
                }
                if (CloseSymbolTable(handle) != 0 || handle.opened) {
                    throw IllegalStateException("Cannot reload macro library " + display)
                }
            }
        }
        logicalMacros[logical] = (canonical, fingerprint)
        macros[canonical] = fingerprint
        return warning
    }
}

// Search the same flat and module-qualified layouts as the macro resolver.
// Memoize shared import directories for this refresh only.
class AnalysisInputs {
    private let directories = HashMap<String, (String, Array<String>)>()
    private let stamps = HashMap<String, String>()
    private let libraries: AnalysisLibraries
    private let database: String
    init(path: String, contents: String, libraries: AnalysisLibraries) {
        this.libraries = libraries
        database = path + "\u{0}" + contents.hashCode().toString()
    }

    private func stamp(path: String): String {
        let canonical = canonicalArtifactPath(path)
        if (let Some(saved) <- stamps.get(canonical)) { return saved }
        if (!exists(canonical)) { return canonical + ":missing" }
        // An equal-size rebuild can preserve even the exact timestamp. Share
        // the digest across packages only for this analysis refresh.
        var hasher = DefaultHasher()
        try (file = File(canonicalize(Path(canonical)), OpenMode.Read)) {
            let buffer = Array<Byte>(65536, repeat: 0)
            while (true) {
                let count = file.read(buffer)
                if (count == 0) { break }
                for (byte in buffer[..count]) { hasher.write(byte) }
            }
        }
        let result = canonical + ":" + hasher.finish().toString()
        stamps[canonical] = result
        result
    }

    private func artifacts(directory: String, nested: Bool): (String, Array<String>) {
        let logicalDir = Path(directory).normalize().toString()
        let canonicalDir = canonicalArtifactPath(directory)
        let key = logicalDir + "\u{0}" + canonicalDir + "\u{0}" + nested.toString()
        if (let Some(saved) <- directories.get(key)) { return saved }
        let inputs = ArrayList<String>()
        let warnings = ArrayList<String>()
        let seenWarnings = HashSet<String>()
        if (exists(canonicalDir) && FileInfo(canonicalDir).isDirectory()) {
            for (entry in Directory.readFrom(canonicalDir)) {
                let entryPath = Path(logicalDir).join(entry.name).toString()
                if (!exists(entryPath)) { continue }
                let path = canonicalArtifactPath(entryPath)
                let info = if (entry.isSymbolicLink()) { FileInfo(path) } else { entry }
                if (info.isRegular() && (entry.name.endsWith(".cjo") || entry.name.startsWith("lib-macro_"))) {
                    let fingerprint = stamp(path)
                    inputs.add(entry.name + "\u{0}" + fingerprint)
                    if (entry.name.startsWith("lib-macro_")) {
                        if (let Some(warning) <- libraries.refreshMacro(entryPath, fingerprint)) {
                            if (seenWarnings.add(warning)) { warnings.add(warning) }
                        }
                    }
                } else if (nested && info.isDirectory()) {
                    let (nestedInput, nestedWarnings) = artifacts(entryPath, false)
                    inputs.add(entry.name + "/\u{0}" + nestedInput)
                    for (warning in nestedWarnings where seenWarnings.add(warning)) { warnings.add(warning) }
                }
            }
        }
        let sorted = inputs.toArray()
        sort(sorted)
        let sortedWarnings = warnings.toArray()
        sort(sortedWarnings)
        let result = (String.join(sorted, delimiter: "\u{0}"), sortedWarnings)
        directories[key] = result
        result
    }

    func context(sources: Array<DocumentSnapshot>, arguments: Array<String>, leaf: Bool): (String, Array<String>) {
        let parts = ArrayList<String>([database, leaf.toString(), isZh().toString()])
        let warnings = ArrayList<String>()
        let seenWarnings = HashSet<String>()
        for (source in sources) { parts.add(source.uri) }
        parts.add(all: arguments)
        func addArtifacts(directory: String, nested: Bool): Unit {
            let (input, found) = artifacts(directory, nested)
            parts.add(input)
            for (warning in found where seenWarnings.add(warning)) { warnings.add(warning) }
        }
        for (i in 0..arguments.size) {
            let arg = arguments[i]
            if (arg == "--import-path" && i + 1 < arguments.size) { addArtifacts(arguments[i + 1], true) }
            if (arg.startsWith("--import-path=")) { addArtifacts(arg[14..], true) }
            if (arg == "--plugin" && i + 1 < arguments.size) { parts.add(stamp(arguments[i + 1])) }
            if (arg.startsWith("--plugin=")) { parts.add(stamp(arg[9..])) }
        }
        if (arguments.isEmpty()) { addArtifacts(parent(sources[0].uri), false) }
        return (String.join(parts.toArray(), delimiter: "\u{0}"), warnings.toArray())
    }
}

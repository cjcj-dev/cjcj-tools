package cjpm.watcher

@When[os != "Linux" && os != "macOS" && os != "Windows"]
import std.collection.*
@When[os != "Linux" && os != "macOS" && os != "Windows"]
import std.fs.*

// Existing non-Linux behavior retained pending each platform's native event
// implementation and actual producer validation. Linux results do not qualify it.
@When[os != "Linux" && os != "macOS" && os != "Windows"]
class CjoPublicationEvents {
    private let paths: Array<String>
    init(paths: Array<String>) { this.paths = paths }
    func take(): Array<String> {
        let result = ArrayList<String>()
        for (path in paths) {
            if (!exists(path)) { continue }
            try {
                if (!FileInfo(path).isRegular()) { throw IllegalStateException("Publication flag is not a file: "+path) }
                result.add(path)
            } catch (error: FSException) {
                // CJC can unlink the flag between polls. Compiler completion also wakes the monitor.
                if (exists(path)) { throw error }
            }
        }
        result.toArray()
    }
    func close(): Unit {}
}

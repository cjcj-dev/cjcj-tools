package cjlint

import cjcj::basic.tr
import cjcj::utils.FileUtil
import std.collection.*
import std.convert.*
import std.fs.Path
import std.io.StringReader
import std.process.{launch, ProcessRedirect}

private func gitOutput(directory: String, args: Array<String>): String {
    // Pass argv directly and leave stderr attached for git's diagnostics.
    let child = launch("git", args, workingDirectory: Path(directory), stdOut: ProcessRedirect.Pipe)
    let output = StringReader(child.stdOutPipe).readToEnd()
    if (child.wait() != 0) {
        fail(tr("Cannot compute Git changes in " + directory, "无法在以下目录中计算 Git 更改：" + directory))
    }
    return output
}

private class ChangedLines {
    // Half-open intervals on the new side. Deletion-only hunks have no lines.
    let ranges = HashMap<String, ArrayList<(Int64, Int64)>>()

    func addPatch(directory: String, patch: String): Unit {
        var path = ""
        var inHunk = false
        for (line in patch.split("\n")) {
            if (line.startsWith("diff --git ")) {
                path = ""
                inHunk = false
            } else if (!inHunk && line.startsWith("+++ ")) {
                let header = line[4..].split("\t")[0]
                if (header == "/dev/null") { continue }
                let name = if (header.startsWith("\"")) { JsonReader(header).parse().text() } else { header }
                if (!name.startsWith("b/")) { fail(tr("Invalid Git diff path", "Git 差异路径无效")) }
                path = FileUtil.JoinPath(directory, name[2..])
            } else if (line.startsWith("@@ ")) {
                inHunk = true
                if (path.isEmpty()) { continue }
                let added = line.split(" ")[2][1..].split(",")
                let first = Int64.parse(added[0])
                let count = if (added.size == 1) { 1i64 } else { Int64.parse(added[1]) }
                if (count == 0) { continue }
                if (!ranges.contains(path)) { ranges[path] = ArrayList<(Int64, Int64)>() }
                ranges[path].add((first, first + count))
            }
        }
    }

    func collect(directory: String, base: String): Unit {
        // Resolve exactly one commit before diffing, so an invalid ref or an
        // option-like value cannot silently produce an empty, passing report.
        let commit = gitOutput(directory, ["rev-parse", "--verify", "--end-of-options", base + "^{commit}"]).trimAscii()
        addPatch(directory, gitOutput(directory, ["-c", "core.quotePath=false", "diff", "--relative",
            "--no-ext-diff", "--no-textconv", "--no-color", "--src-prefix=a/", "--dst-prefix=b/",
            "--inter-hunk-context=0", "-U0", commit, "--", "*.cj"]))
        // git diff includes staged and unstaged changes, but omits new files.
        let untracked = gitOutput(directory, ["ls-files", "--others", "--exclude-standard", "-z", "--", "*.cj"])
        for (name in untracked.split("\u{0}")) {
            if (name.isEmpty()) { continue }
            let path = FileUtil.JoinPath(directory, name)
            ranges[path] = ArrayList<(Int64, Int64)>([(1, Int64.Max)])
        }
    }

    func contains(finding: Finding): Bool {
        if (let Some(intervals) <- ranges.get(finding.file)) {
            for ((first, end) in intervals) {
                if (first <= finding.begin.line && finding.begin.line < end) { return true }
            }
        }
        return false
    }
}

func findingsOnChangedLines(base: String, findings: ArrayList<Finding>, sources: ArrayList<String>): ArrayList<Finding> {
    let changed = ChangedLines()
    for (directory in sources) { changed.collect(directory, base) }
    let result = ArrayList<Finding>()
    for (finding in findings) {
        if (changed.contains(finding)) { result.add(finding) }
    }
    return result
}

package cjlint

import cjcj::basic.Position
import std.collection.*
import std.sort.*

class Finding {
    let file: String
    let begin: Position
    let end: Position
    let kind: String
    let description: String
    init(file: String, begin: Position, end: Position, kind: String, arguments: Array<String>) {
        this.file = file; this.begin = begin; this.end = end; this.kind = kind
        // Scan only the original format. Inserted argument text is never
        // searched again, even when it contains a literal %s or %d.
        let format = diagnosticMessage(kind)
        let bytes = format.toArray()
        var message = ""
        var start: Int64 = 0
        var cursor: Int64 = 0
        var argument: Int64 = 0
        while (cursor + 1 < bytes.size && argument < arguments.size) {
            if (bytes[cursor] == 37 && (bytes[cursor + 1] == 115 || bytes[cursor + 1] == 100 ||
                bytes[cursor + 1] == 99 || bytes[cursor + 1] == 112)) {
                message += format[start..cursor] + arguments[argument]
                argument++
                cursor += 2
                start = cursor
            } else { cursor++ }
        }
        description = message + format[start..]
    }
    func console(): String {
        let severity = if (diagnosticLevel(kind) == "MANDATORY") { "error" } else { "warning" }
        return "${file}:${begin.line}:${begin.column}: ${severity}: ${description}"
    }
    func json(): String {
        return "{\"file\":" + jsonQuote(file) + ",\"line\":${begin.line},\"column\":${begin.column}," +
            "\"endLine\":${end.line},\"endColumn\":${end.column},\"analyzerName\":\"cangjieCodeCheck\"," +
            "\"description\":" + jsonQuote(description) + ",\"defectLevel\":" + jsonQuote(diagnosticLevel(kind)) +
            ",\"defectType\":" + jsonQuote(kind) + ",\"language\":\"cangjie\"}"
    }
    func csv(): String {
        return csvQuote(file) + ",${begin.line},${begin.column},${end.line},${end.column}," +
            csvQuote(description) + "," + csvQuote(kind) + "," + diagnosticLevel(kind) + "\n"
    }
}

// Keep the input order for ties, including diagnostics without a source position.
// File paths disambiguate diagnostics without a real frontend file ID.
func normalizeFindings(findings: ArrayList<Finding>, fromEmissionOrder!: Bool = false): ArrayList<Finding> {
    let unique = HashSet<String>()
    let retained = ArrayList<Finding>()
    for (finding in findings) {
        let point = finding.begin
        if (!point.IsZero()) {
            let key = "${point.fileID}/${finding.file.size}:${finding.file}/${point.line}/${point.column}/${finding.description}"
            if (unique.contains(key)) { continue }
            unique.add(key)
        }
        retained.add(finding)
    }
    // The CLI inserts newer diagnostics first at a shared position. Convert raw
    // emissions once, after keeping the first occurrence of each diagnostic.
    if (fromEmissionOrder) { retained.reverse() }
    let ordered = retained.toArray()
    sort(ordered, by: { left: Finding, right: Finding =>
        let a = left.begin
        let b = right.begin
        if (a.IsZero() && b.IsZero()) { return Ordering.EQ }
        if (a.IsZero()) { return Ordering.LT }
        if (b.IsZero()) { return Ordering.GT }
        if (a.fileID != b.fileID) { return a.fileID.compare(b.fileID) }
        if (left.file != right.file) { return left.file.compare(right.file) }
        if (a.line != b.line) { return a.line.compare(b.line) }
        return a.column.compare(b.column)
    }, stable: true)
    return ArrayList<Finding>(ordered)
}

func csvQuote(value: String): String { return "\"" + value.replace("\"", "\"\"") + "\"" }

func renderReport(findings: ArrayList<Finding>, format: String): String {
    if (format == "csv") {
        var out = "SourceFile,Line,Column,EndLine,EndColumn,Description,DefectType,DefectLevel\n"
        for (finding in findings) { out += finding.csv() }
        return out
    }
    var out = "["
    var first = true
    for (finding in findings) {
        if (!first) { out += "," }; first = false
        out += "\n  " + finding.json()
    }
    return out + "\n]\n"
}

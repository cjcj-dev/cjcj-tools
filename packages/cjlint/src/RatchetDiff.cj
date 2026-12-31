package cjlint

import cjcj::basic.tr
import cjcj::utils.FileUtil
import std.collection.*

// Ratchet-diff comparison modeled on Blood's ratchet_diff.blood:
// Compares current findings against a baseline JSON report as multisets keyed by
// (normalized_file, rule_id, normalized_description) so line shifts preserve
// baseline credit, deletions in one location never mask new findings elsewhere,
// and cjlint exits non-zero ONLY when new findings appear.

class RatchetResult {
    let newFindings: ArrayList<Finding>
    let baselineTotal: Int64
    let currentTotal: Int64
    let resolvedCount: Int64
    init(newFindings: ArrayList<Finding>, baselineTotal: Int64, currentTotal: Int64, resolvedCount: Int64) {
        this.newFindings = newFindings
        this.baselineTotal = baselineTotal
        this.currentTotal = currentTotal
        this.resolvedCount = resolvedCount
    }
}

private func normalizeSourcePrefixes(sources: ArrayList<String>): ArrayList<String> {
    let prefixes = ArrayList<String>()
    for (src in sources) {
        var clean = FileUtil.Normalize(src, toUnix: true)
        while (clean.endsWith("/") && clean.size > 1) { clean = clean[..clean.size - 1] }
        if (!clean.isEmpty()) { prefixes.add(clean) }
    }
    return prefixes
}

private func normalizePathForRatchet(rawPath: String, prefixes: ArrayList<String>): String {
    var path = rawPath.replace("\\", "/")
    while (path.startsWith("./")) { path = path[2..] }
    for (prefix in prefixes) {
        let withSlash = if (prefix.endsWith("/")) { prefix } else { prefix + "/" }
        if (path.startsWith(withSlash)) {
            return path[withSlash.size..]
        }
    }
    return path
}

private func matchBaselinePath(rawPath: String, prefixes: ArrayList<String>, currentRelPaths: HashSet<String>): String {
    let direct = normalizePathForRatchet(rawPath, prefixes)
    if (currentRelPaths.contains(direct)) { return direct }
    // Cross-worktree matching: if the baseline captured an absolute path from another
    // checkout root, map it to a unique matching relative path on a directory boundary.
    if (direct.startsWith("/")) {
        var matched = ""
        var count: Int64 = 0
        for (rel in currentRelPaths) {
            if (direct.endsWith("/" + rel)) {
                matched = rel
                count++
                if (count > 1) { break }
            }
        }
        if (count == 1) { return matched }
    }
    return direct
}

private func replaceLineNumbersAfterMarker(text: String, marker: String): String {
    if (!text.contains(marker)) { return text }
    let bytes = text.toArray()
    let mBytes = marker.toArray()
    let mLen = mBytes.size
    let out = ArrayList<UInt8>()
    var i: Int64 = 0
    while (i < bytes.size) {
        var matched = i + mLen <= bytes.size
        if (matched) {
            for (k in 0..mLen) {
                if (bytes[i + k] != mBytes[k]) { matched = false; break }
            }
        }
        if (matched) {
            for (k in 0..mLen) { out.add(mBytes[k]) }
            i += mLen
            var sawDigit = false
            while (i < bytes.size && bytes[i] >= 48 && bytes[i] <= 57) {
                sawDigit = true
                i++
            }
            if (sawDigit) { out.add(35) } // '#'
        } else {
            out.add(bytes[i])
            i++
        }
    }
    return String.fromUtf8(out.toArray())
}

private func normalizeDescriptionForRatchet(raw: String, prefixes: ArrayList<String>): String {
    var desc = raw.replace("\\", "/")
    for (prefix in prefixes) {
        let withSlash = if (prefix.endsWith("/")) { prefix } else { prefix + "/" }
        desc = desc.replace(withSlash, "")
    }
    // Mask embedded line/column numbers so pure line shifts do not create false regressions.
    for (marker in ["on line ", "on the line ", "in line ", "(line ", "Line: ", "Colum: ",
        "Column: ", "第 ", "行：", "列："]) {
        desc = replaceLineNumbersAfterMarker(desc, marker)
    }
    return desc
}

private func ruleKeyFromFields(defectType: String, description: String): String {
    if (!defectType.isEmpty()) { return defectType }
    let normalized = description.replace("：", ":")
    let parts = normalized.split(":")
    return if (parts.size > 0) { parts[0].trimAscii() } else { "" }
}

private func ratchetFingerprint(normFile: String, ruleKey: String, normDesc: String): String {
    return "${normFile.size}:${normFile}|${ruleKey.size}:${ruleKey}|${normDesc}"
}

private func extractBaselineItems(root: JsonValue, baselinePath: String): ArrayList<JsonValue> {
    if (root.kind == "array") { return root.items }
    if (root.kind == "object") {
        if (let Some(arr) <- root.fields.get("findings")) {
            if (arr.kind == "array") { return arr.items }
        }
    }
    fail(tr("Baseline report must be a JSON array: " + baselinePath,
        "基线报告必须是 JSON 数组：" + baselinePath))
}

func computeRatchetDiff(baselinePath: String, currentFindings: ArrayList<Finding>,
    sources: ArrayList<String>): RatchetResult {
    let root = readJson(baselinePath)
    let baselineItems = extractBaselineItems(root, baselinePath)
    let prefixes = normalizeSourcePrefixes(sources)

    let currentRelPaths = HashSet<String>()
    for (finding in currentFindings) {
        currentRelPaths.add(normalizePathForRatchet(finding.file, prefixes))
    }

    let baselineCounts = HashMap<String, Int64>()
    for (item in baselineItems) {
        if (item.kind != "object") {
            fail(tr("Baseline finding entry must be a JSON object: " + baselinePath,
                "基线发现项必须是 JSON 对象：" + baselinePath))
        }
        let rawFile = if (let Some(v) <- item.fields.get("file")) { v.text() } else { "" }
        let defectType = if (let Some(v) <- item.fields.get("defectType")) { v.text() } else { "" }
        let description = if (let Some(v) <- item.fields.get("description")) { v.text() } else { "" }
        if (rawFile.isEmpty() && defectType.isEmpty() && description.isEmpty()) {
            fail(tr("Baseline finding entry is missing required fields: " + baselinePath,
                "基线发现项缺少必需字段：" + baselinePath))
        }
        let normFile = matchBaselinePath(rawFile, prefixes, currentRelPaths)
        let ruleKey = ruleKeyFromFields(defectType, description)
        let normDesc = normalizeDescriptionForRatchet(description, prefixes)
        let fp = ratchetFingerprint(normFile, ruleKey, normDesc)
        baselineCounts[fp] = (baselineCounts.get(fp) ?? 0) + 1
    }

    // Track remaining baseline credits per fingerprint bucket.
    let remaining = HashMap<String, Int64>()
    for ((fp, count) in baselineCounts) { remaining[fp] = count }

    let newFindings = ArrayList<Finding>()
    for (finding in currentFindings) {
        let normFile = normalizePathForRatchet(finding.file, prefixes)
        let ruleKey = ruleKeyFromFields(finding.kind, finding.description)
        let normDesc = normalizeDescriptionForRatchet(finding.description, prefixes)
        let fp = ratchetFingerprint(normFile, ruleKey, normDesc)
        let credit = remaining.get(fp) ?? 0
        if (credit > 0) {
            remaining[fp] = credit - 1
        } else {
            newFindings.add(finding)
        }
    }

    var resolved: Int64 = 0
    for ((_, left) in remaining) { resolved += left }

    return RatchetResult(newFindings, baselineItems.size, currentFindings.size, resolved)
}

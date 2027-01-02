// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjcov.core

import std.fs.*
import std.regex.*
import std.collection.*
import std.sort.sort
import stdx.log.*
import stdx.logger.*
import std.convert.*
import std.math.*
import cjcov.util.*

let CJCOV_GCOV_LOG = getSep() + "cjcov_logs" + getSep() + "gcov_parse.log"
let CJCOV_MAIN_LOG = getSep() + "cjcov_logs" + getSep() + "cjcov.log"

public struct GcovData {
    var noncode = ArrayList<Int64>()
    var uncovered = ArrayList<Int64>()
    var covered = ArrayList<Int64>()
    var branches = HashMap<Int64, HashMap<Int64, Int64>>()
}

public class CoverageData {
    var srcFileName: String
    var uncovered: ArrayList<Int64>
    var covered: ArrayList<Int64>
    var branches: HashMap<Int64, HashMap<Int64, Int64>>
    var noncode: ArrayList<Int64>
    var allLines: ArrayList<Int64>

    public init(
        srcFileName: String,
        gcovData: GcovData
    ) {
        this.srcFileName = srcFileName
        this.uncovered = gcovData.uncovered
        this.covered = gcovData.covered
        this.branches = gcovData.branches
        this.noncode = gcovData.noncode
        this.allLines = uncovered.clone()
        this.allLines.add(all: covered)
    }
    func coverage(showBranch!: Bool = false): (Int64, Int64, Float64) {
        var total = 0
        var cover = 0

        if (!showBranch) {
            total = this.allLines.size
            cover = this.covered.size
            return (total, cover, calculateCoverage(cover, total))
        }

        for (line in this.branches.keys()) {
            for (branch in this.branches[line].keys()) {
                total += 1
                if (this.branches[line][branch] > 0) {
                    cover += 1
                }
            }
        }

        return (total, cover, calculateCoverage(cover, total))
    }

    func getSrcFileName() {
        return this.srcFileName
    }

    func getRelSrcFileName(options: Command): String {
        var RelSrcFileName = ""
        var basePath = options.rootArr[0]

        for (source in options.sourceArr) {
            if (this.srcFileName.startsWith(source)) {
                basePath = source
                break
            }
        }

        for (root in options.rootArr) {
            if (this.srcFileName.startsWith(root)) {
                basePath = root
                break
            }
        }

        try {
            RelSrcFileName = getRelPath(this.srcFileName, basePath)
        } catch (e: Exception) {
            eprintln(tr("get relative path for ${this.srcFileName} failed, base path: ${basePath}.",
                "获取 ${this.srcFileName} 的相对路径失败，基准路径：${basePath}。"))
            return ""
        }
        return RelSrcFileName
    }
}

func calculateCoverage(cover: Int64, total: Int64, defaultValue!: Float64 = 0.0) {
    // The file does not have branches or lines of code are normal
    if (total == 0) {
        return defaultValue
    }

    if (cover == 0) {
        return defaultValue
    }

    return round(Float64(1000) * Float64(cover) / Float64(total)) / Float64(10)
}

public func printCoverageData(options: Command, gcovFile: String, gcovData: GcovData) {
    let fs = File(options.output + CJCOV_GCOV_LOG, OpenMode.Append);
    let logger: SimpleLogger = SimpleLogger(fs)
    logger.level = LogLevel.ALL

    /*
       If get the --verbose option, the report data showed as follows：
       ==================== start: covdata =====================

       noncode line numbers:
       [22, 28, 34]

       uncovered line numbers:
       [2, 3, 4]

       covered data:
       [("5", 1), ("32", 10), ("33", 1)]

       branches data:
       line number:    8  ==>  data: [("0", 10), ("1", 1)]
       line number:   10  ==>  data: [("0", 10), ("1", 1)]

       ===================== end: covdata =======================
     */
    if (options.verbose) {
        logger.log(LogLevel.INFO, "\n==================== start: ${gcovFile} =====================\n")
        logger.log(LogLevel.INFO, "noncode line numbers: \n${gcovData.noncode}\n")
        logger.log(LogLevel.INFO, "uncovered line numbers: \n${gcovData.uncovered}\n")
        logger.log(LogLevel.INFO, "covered  line numbers: \n${gcovData.covered}\n")
        logger.log(LogLevel.INFO, "branches data:")
        for ((line, data) in gcovData.branches) {
            logger.log(LogLevel.INFO, "line number:" + line.format("5") + "  ==>  data: ${data}")
        }

        logger.log(LogLevel.INFO, "\n===================== end: ${gcovFile} =======================\n")
    }

    logger.close()
    fs.close()
    return
}

func saturatingAdd(a: Int64, b: Int64): Int64 {
    if (b > 0 && a > Int64.Max - b) { return Int64.Max }
    if (b < 0 && a < Int64.Min - b) { return Int64.Min }
    return a + b
}

func processGcovBranch(lineno: Int64, line: String, branches: HashMap<Int64, HashMap<Int64, Int64>>): Bool {
    if (lineno <= 0) {
        return false
    }
    let fields = line.trimAscii().split(" ", removeEmpty: true)
    if (fields.size < 4 || fields[0] != "branch") { return false }
    let branchField = Int64.tryParse(fields[1]) ?? return false
    if (branchField < 0) { return false }

    var count: Int64 = 0
    if (fields[2] == "taken") {
        // Validate the entire decimal token, even after the count saturates.
        for (byte in fields[3].toArray()) {
            if (byte < b'0' || byte > b'9') { return false }
            let digit = Int64(byte - b'0')
            count = if (count > (Int64.Max - digit) / 10) { Int64.Max } else { count * 10 + digit }
        }
    } else if (fields[2] != "never" || fields[3] != "executed") {
        return false
    }
    let branchSubMap = branches.get(lineno) ?? HashMap<Int64, Int64>()
    if (let Some(prev) <- branchSubMap.get(branchField)) {
        branchSubMap[branchField] = saturatingAdd(prev, count)
    } else {
        branchSubMap[branchField] = count
    }
    branches[lineno] = branchSubMap
    return true
}

func foundSourceFile(srcFileNameOrigin: String, gcovFile: String, options: Command, logger: SimpleLogger): String {
    // If it is an absolute path, just check if the file exists.
    if (srcFileNameOrigin.isEmpty()) {
        logger.log(LogLevel.WARN, tr("${srcFileNameOrigin} does not exist, it is read from ${gcovFile}",
            "${srcFileNameOrigin} 不存在，该路径读取自 ${gcovFile}"))
        return ""
    }

    if (Path(srcFileNameOrigin).isAbsolute()) {
        if (!exists(srcFileNameOrigin)) {
            logger.log(LogLevel.WARN, tr("${srcFileNameOrigin} does not exist, it is read from ${gcovFile}",
                "${srcFileNameOrigin} 不存在，该路径读取自 ${gcovFile}"))
            return ""
        }

        return toCanonical(srcFileNameOrigin)
    }

    // If it is a relative path, first find the source file through the path of the gcov file,
    // secondly look for it through the --source path passed in by the user,
    // thirdly look for it through the --root path passed in by the user
    var (gcovrDir, _) = segmentFileNameAndPath(gcovFile)
    var srcFileName = gcovrDir + getSep() + srcFileNameOrigin
    if (!exists(srcFileName)) {
        var found_flag = false
        var pathArr: ArrayList<String> = ArrayList<String>()
        pathArr.add(all: options.sourceArr)
        pathArr.add(all: options.rootArr)
        for (path in pathArr) {
            srcFileName = path + getSep() + srcFileNameOrigin
            if (exists(srcFileName)) {
                found_flag = true
                break
            }
        }

        if (!found_flag) {
            logger.log(
                LogLevel.WARN,
                "${srcFileName} does not exist, it is read from ${gcovFile}, relative source: ${srcFileNameOrigin}"
            )
            return ""
        }
    }

    return toCanonical(srcFileName)
}

func supportPathRegex(path: String, srcPath: String): Bool {
    var pattern = path.replace(#"\"#, #"\\"#).replace(".", #"\."#).replace("*", ".*")
    return Regex(pattern).find(srcPath)?.matchString() == Some(srcPath)
}

private func selectedSource(path: String, options: Command): Bool {
    if (path.isEmpty() || !fileExists(path)) { return false }
    for (pattern in options.excludeArr) {
        if (path.startsWith(pattern) || supportPathRegex(pattern, path)) { return false }
    }
    for (pattern in options.includeArr) {
        if (path.startsWith(pattern) || supportPathRegex(pattern, path)) { return true }
    }
    options.includeArr.isEmpty()
}

// gcov emits source one line at a time, including lines inside block comments
// and multiline literals. Keep their delimiters across source rows.
private class TestAnnotationScanner {
    private var depth = 0
    private var delimiter = ""

    func scan(source: String): Bool {
        var i = 0
        var found = false
        while (i < source.size) {
            let ch = source[i]
            if (!delimiter.isEmpty()) {
                if (ch == b'\\' && !delimiter.endsWith("#")) {
                    i += 2
                    continue
                }
                if (ch == delimiter[0] && source[i..].startsWith(delimiter)) {
                    i += delimiter.size
                    delimiter = ""
                    continue
                }
            } else if (ch == b'/' && source[i..].startsWith("/*")) {
                depth++
                i += 2
                continue
            } else if (depth > 0) {
                if (ch == b'*' && source[i..].startsWith("*/")) {
                    depth--
                    i += 2
                    continue
                }
            } else if (ch == b'/' && source[i..].startsWith("//")) {
                break
            } else if (ch == b'"' || ch == b'\'') {
                let quoteChar = source[i..i + 1]
                var start = i
                while (start > 0 && source[start - 1] == b'#') { start-- }
                if (start < i) {
                    delimiter = quoteChar + source[start..i]
                } else if (source[i..].startsWith(quoteChar + quoteChar + quoteChar)) {
                    delimiter = quoteChar + quoteChar + quoteChar
                    i += 2
                } else {
                    delimiter = quoteChar
                }
            } else if (ch == b'@' && source[i..].startsWith("@Test")) {
                found = true
            }
            i++
        }
        return found
    }
}

func processGcovBody(lines: Array<String>, maxLine!: Int64 = Int64.Max): (Bool, GcovData) {
    let annotations = TestAnnotationScanner()
    var gcovData = GcovData()
    var lineno: Int64 = -1
    for (line in lines[1..]) {
        var newLine = line.trimAscii()
        if (newLine.size == 0) {
            continue
        }

        var segments = newLine.split(":", 3)
        var first = segments[0].trimAscii()
        if (first.startsWith("call") || first.startsWith("function") || (first[0] == UInt8(UInt32(r'=')))) {
            continue
        }

        if (segments.size > 1) {
            lineno = Int64.tryParse(segments[1].trimAscii()) ?? -1
            if (lineno < 0) {
                eprintln(tr("can not get line number, line: ${line}}", "无法获取行号，行内容：${line}}"))
                return (false, gcovData)
            }
            if (lineno == 0) {
                if (first[0] == UInt8(UInt32(r'-'))) {
                    continue
                }
                eprintln(tr("can not get line number, line: ${line}}", "无法获取行号，行内容：${line}}"))
                return (false, gcovData)
            }
            if (lineno > maxLine) {
                lineno = -1
                continue
            }
        }

        let isTest = segments.size == 3 && annotations.scan(segments[2])
        if (first[0] == UInt8(UInt32(r'-')) || isTest) {
            if (lineno > 0) {
                gcovData.noncode.add(lineno)
            }
        } else if (first[0] == UInt8(UInt32(r'#'))) {
            if (lineno <= 0) {
                eprintln(tr("can not get line number, line: ${line}}", "无法获取行号，行内容：${line}}"))
                return (false, gcovData)
            }
            gcovData.uncovered.add(lineno)
        } else if (first[0] >= UInt8(UInt32(r'0')) && first[0] <= UInt8(UInt32(r'9'))) {
            if (lineno <= 0) {
                eprintln(tr("can not get line number, line: ${line}}", "无法获取行号，行内容：${line}}"))
                return (false, gcovData)
            }
            var num = Int64.tryParse(first) ?? -1
            if (num < 0) {
                eprintln("cat not get hit times, line: ${line}, first segment: ${first}")
                return (false, gcovData)
            }
            if (num > 0) {
                gcovData.covered.add(lineno)
            } else {
                gcovData.uncovered.add(lineno)
            }
        } else if (first.startsWith("branch")) {
            if (lineno <= 0) {
                continue
            }
            var ret = processGcovBranch(lineno, line, gcovData.branches)
            if (!ret) {
                eprintln(tr("process branches info failed.", "处理分支信息失败。"))
                return (false, gcovData)
            }
        } else {
            eprintln(tr("unrecognized gcov output, linestr: ${line}", "无法识别的 gcov 输出，行内容：${line}"))
            return (false, gcovData)
        }
    }

    return (true, gcovData)
}

func mergeAllGcovData(allGcovData: HashMap<String, ArrayList<GcovData>>): HashMap<String, GcovData> {
    var allMergeDatas: HashMap<String, GcovData> = HashMap<String, GcovData>()
    for ((srcFilePath, gcovDatas) in allGcovData) {
        allMergeDatas[srcFilePath] = mergeGcovData(gcovDatas)
    }
    return allMergeDatas
}

public func writeReadMeNoValidSrc(fpath: String) {
    let str = ###"If no valid source files are found, the possible reasons are as follows:
1. The source file does not exist.
2. The gcno file and the gcda file need to be placed in the same path and do not change the path of the gcno and gcda files after the compilation is completed.
3. There is a special case: all Cangjie files only define global variables. If a source file has only global variables, the file will not be counted in the coverage data.
"###
    File.writeTo(fpath, unsafe { str.rawData() })

    return
}

public func readCoverage(options: Command): ?HashMap<String, GcovData> {
    let notes = HashSet<String>()
    for (path in options.rootArr) {
        notes.add(all: getAllFilesWithSuffix(path, ".gcno", true))
    }
    if (notes.isEmpty()) {
        println(tr("There are no *.gcno files, coverage reports will not be generated.",
            "没有 *.gcno 文件，不会生成覆盖率报告。"))
        return None
    }
    let allGcovData = HashMap<String, ArrayList<GcovData>>()
    let fs = File(options.output + CJCOV_MAIN_LOG, OpenMode.Append)
    let logger: SimpleLogger = SimpleLogger(fs)
    logger.level = LogLevel.ALL
    var index = 0
    try {
        let logDir = Path(options.output).join("cjcov_logs")
        let kept = if (options.keep) { Directory.createTemp(logDir) } else { logDir }
        for (path in notes) {
            let sources = try {
                decodeCoverage(path)
            } catch (e: Exception) {
                let data = path.removeSuffix(".gcno") + ".gcda"
                eprintln(tr("Cannot read coverage pair ${path}, ${data}: ${e.message}",
                    "无法读取覆盖率文件 ${path}、${data}：${e.message}"))
                return None
            }
            for ((name, counts) in sources) {
                let src = foundSourceFile(name, path, options, logger)
                if (!selectedSource(src, options)) { continue }
                let lines = counts.rows(src, getFileLines(src), options.branches)
                if (options.keep) {
                    let dest = kept.join("${index}.gcov")
                    File.writeTo(dest, (String.join(lines, delimiter: "\n") + "\n").toArray())
                    index++
                }
                let (ok, data) = processGcovBody(lines)
                if (!ok) { return None }
                if (!allGcovData.contains(src)) { allGcovData[src] = ArrayList<GcovData>() }
                allGcovData[src].add(data)
            }
        }
    } catch (e: FSException) {
        eprintln(tr("Cannot process coverage: ${e.message}", "无法处理覆盖率数据：${e.message}"))
        return None
    } finally {
        logger.close()
        fs.close()
    }

    if (allGcovData.isEmpty()) {
        let logPath = options.output + getSep() + "cjcov_logs" + getSep() + "cjcov.log"
        let readMeFile = options.output + getSep() + "cjcov_logs" + getSep() + "reason_for_no_valid_source"
        writeReadMeNoValidSrc(readMeFile)
        println(
            "Warning: no valid source files were found, please refer to the follow files:\n1. ${logPath}\n2. ${readMeFile}")
    }

    return mergeAllGcovData(allGcovData)
}

public func mergeBranchData(data1: HashMap<Int64, Int64>, data2: HashMap<Int64, Int64>): HashMap<Int64, Int64> {
    var newData: HashMap<Int64, Int64> = data1.clone()
    for ((key, value) in data2) {
        if (!newData.contains(key)) {
            newData[key] = value
        } else {
            newData[key] = saturatingAdd(newData[key], value)
        }
    }
    return newData
}

func mergeGcovData(datas: ArrayList<GcovData>): GcovData {
    var allNonCode: HashSet<Int64> = HashSet<Int64>()
    var allUncovered: HashSet<Int64> = HashSet<Int64>()
    var allCovered: HashSet<Int64> = HashSet<Int64>()
    var allBranches: HashMap<Int64, HashMap<Int64, Int64>> = HashMap<Int64, HashMap<Int64, Int64>>()
    for (data in datas) {
        allNonCode.add(all: data.noncode)
        allUncovered.add(all: data.uncovered)
        allCovered.add(all: data.covered)
        for ((lineno, branchesMap) in data.branches) {
            if (!allBranches.contains(lineno)) {
                allBranches[lineno] = branchesMap
            } else {
                allBranches[lineno] = mergeBranchData(allBranches[lineno], branchesMap)
            }
        }
    }

    var newUncovered = allUncovered.clone()
    var newNonCode = allNonCode.clone()

    // If it is the same line number, the priority is covered, noncoverd, noncode.
    for (noncode in allNonCode) {
        if (allCovered.contains(noncode) || allUncovered.contains(noncode)) {
            newNonCode.remove(noncode)
        }
    }

    for (uncovered in allUncovered) {
        if (allCovered.contains(uncovered)) {
            newUncovered.remove(uncovered)
        }
    }

    var mergeData: GcovData = GcovData()
    mergeData.covered = ArrayList<Int64>(allCovered)
    mergeData.uncovered = ArrayList<Int64>(newUncovered)
    mergeData.noncode = ArrayList<Int64>(newNonCode)

    sort(mergeData.covered, by: cmpInt64, stable: true)
    sort(mergeData.uncovered, by: cmpInt64, stable: true)
    sort(mergeData.noncode, by: cmpInt64, stable: true)
    mergeData.branches = allBranches
    return mergeData
}

func fileExists(path: String): Bool {
    if (!exists(path)) {
        return false
    } else if (FileInfo(path).isRegular()) {
        return true
    } else if (FileInfo(path).isSymbolicLink()) {
        return FileInfo(canonicalize(path)).isRegular()
    }
    return false
}

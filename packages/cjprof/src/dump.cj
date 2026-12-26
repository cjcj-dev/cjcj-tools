// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// Licensed under Apache-2.0 with Runtime Library Exception.
package cjprof
import std.fs.*
foreign func kill(pid: Int32, signal: Int32): Int32
foreign func access(path: CString, mode: Int32): Int32

private const ENOENT: Int32 = 2
private const ESRCH: Int32 = 3

// Stage the copy beside the destination. A short input or failed publication
// must leave the source available and the previous destination untouched.
func publishDumpCopy(data: String, output: String): Unit {
    let parent = Path(output).parent
    let temp = File.createTemp(if (parent.isEmpty()) { Path(".") } else { parent })
    let staged = temp.info.path
    try {
        try (source = File(data, OpenMode.Read)) {
            let expected = source.length
            let buffer = Array<UInt8>(65536, repeat: 0)
            var copied: Int64 = 0
            while (copied < expected) {
                let n = source.read(buffer)
                if (n == 0) { throw IllegalArgumentException(tr("short heap dump copy",
                    "堆转储复制不完整")) }
                temp.write(buffer[..n]); copied += n
            }
            if (copied != expected || source.length != expected || temp.length != expected) {
                throw IllegalArgumentException(tr("heap dump changed during copy", "堆转储在复制期间发生了变化"))
            }
        } finally { temp.close() }
        let err = replaceFile(staged.toString(), output)
        if (err != 0) { throw FSException(tr("cannot publish heap dump: errno=${err}",
            "无法写入堆转储：errno=${err}")) }
    } catch (e: Exception) { removeIfExists(staged); throw e }
}

func dumpHeap(pid: Int32, output: String): Int64 {
    if (pid <= 0) { throw IllegalArgumentException(tr("Invalid pid", "无效的 pid")) }
    let cwd = canonicalize("/proc/${pid}/cwd").toString()
    let data = cwd+"/item_data.dat"
    removeIfExists(data)
    if (unsafe { kill(pid,10) } != 0) { throw IllegalArgumentException(tr("Invalid pid",
        "无效的 pid")) }
    println(tr("Dumping heap ...", "正在转储堆……"))
    try (filename = unsafe { LibC.mallocCString(data).asResource() }) {
        while (unsafe { access(filename.value, 0) } != 0) {
            let error = systemError()
            if (error != ENOENT) {
                throw FSException(tr("cannot inspect heap dump file '${data}': errno=${error}",
                    "无法检查堆转储文件 '${data}'：errno=${error}"))
            }
            if (unsafe { kill(pid, 0) } != 0 && systemError() == ESRCH) {
                throw IllegalArgumentException(tr("process exited before heap dump was produced",
                    "进程在生成堆转储之前已退出"))
            }
            sleep(100 * Duration.millisecond)
        }
    }
    let err = replaceFile(data, output)
    if (err == 18) { // EXDEV on Linux
        try { publishDumpCopy(data, output) }
        catch (e: Exception) { throw FSException(tr("heap dump not published to '${output}': ${e.message}",
            "堆转储未能写入 '${output}'：${e.message}")) }
        // The destination is committed. A cleanup failure must not invite republishing it.
        try { remove(data) }
        catch (e: Exception) {
            eprintln(tr("Heap dump published to '${output}'; source not removed: '${data}': ${e.message}",
                "堆转储已写入 '${output}'，但源文件未删除：'${data}'：${e.message}"))
            return 2
        }
    } else if (err != 0) { throw FSException(tr("cannot publish heap dump: errno=${err}",
        "无法写入堆转储：errno=${err}")) }
    println(tr("Heap data is successfully dump to file '${output}'.", "堆数据已成功转储到文件 '${output}'。"))
    return 0
}

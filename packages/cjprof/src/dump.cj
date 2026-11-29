// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// Licensed under Apache-2.0 with Runtime Library Exception.
package cjprof
import std.fs.*
foreign func kill(pid: Int32, signal: Int32): Int32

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
                if (n == 0) { throw IllegalArgumentException("short heap dump copy") }
                temp.write(buffer[..n]); copied += n
            }
            if (copied != expected || source.length != expected || temp.length != expected) {
                throw IllegalArgumentException("heap dump changed during copy")
            }
        } finally { temp.close() }
        let err = replaceFile(staged.toString(), output)
        if (err != 0) { throw FSException("cannot publish heap dump: errno=${err}") }
    } catch (e: Exception) { removeIfExists(staged); throw e }
}

func dumpHeap(pid: Int32, output: String): Int64 {
    if (pid <= 0) { throw IllegalArgumentException("Invalid pid") }
    let cwd = canonicalize("/proc/${pid}/cwd").toString()
    let data = cwd+"/item_data.dat"
    removeIfExists(data)
    if (unsafe { kill(pid,10) } != 0) { throw IllegalArgumentException("Invalid pid") }
    println("Dumping heap ...")
    while (!exists(data)) {
        if (unsafe { kill(pid,0) } != 0) { throw IllegalArgumentException("process exited before heap dump was produced") }
        sleep(100*Duration.millisecond)
    }
    let err = replaceFile(data, output)
    if (err == 18) { // EXDEV on Linux
        try { publishDumpCopy(data, output) }
        catch (e: Exception) { throw FSException("heap dump not published to '${output}': ${e.message}") }
        // The destination is committed. A cleanup failure must not invite republishing it.
        try { remove(data) }
        catch (e: Exception) {
            eprintln("Heap dump published to '${output}'; source not removed: '${data}': ${e.message}")
            return 2
        }
    } else if (err != 0) { throw FSException("cannot publish heap dump: errno=${err}") }
    println("Heap data is successfully dump to file '${output}'.")
    return 0
}

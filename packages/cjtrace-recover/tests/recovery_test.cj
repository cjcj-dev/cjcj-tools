package cjtrace_recover

import std.collection.*
import std.env.getTempDirectory
import std.fs.*
import std.unittest.*
import std.unittest.testmacro.*

@Test
func carriageReturnsSeparateRecords(): Unit {
    let bytes = ArrayList<Byte>("first\rsecond\r\nthird\n")
    let lines = splitByChar(bytes, b'\n', deleteEmpty: false)
    @Assert(lines.size, 4)
    @Expect(byteArrayListToString(lines[0]), "first")
    @Expect(byteArrayListToString(lines[1]), "second")
    @Expect(byteArrayListToString(lines[2]), "third")
    @Expect(lines[3].isEmpty())
}

@Test
func exactSymbolWinsBeforeUnderscoreFallback(): Unit {
    let saved = symbolMap
    let dir = Directory.createTemp(getTempDirectory())
    try {
        symbolMap = HashMap<String, (String, String)>()
        symbolMap["control"] = ("other", "other.cj")
        symbolMap["_control"] = ("_CN7default15ordinaryControlHv", "file.cj")
        let trace = dir.join("trace")
        File.writeTo(trace, "at _control(SOURCE:17)\nat __control(SOURCE:17)\n".toArray())
        let (output, success) = recoverTrace(trace.toString())
        @Assert(success)
        let frame = "at default.ordinaryControl()(file.cj:17)\n"
        @Expect(output, frame + frame)
    } finally {
        symbolMap = saved
        remove(dir, recursive: true)
    }
}

@Test
func emptyFileIsReportedAsUnreadable(): Unit {
    let dir = Directory.createTemp(getTempDirectory())
    try {
        let path = dir.join("empty").toString()
        File.writeTo(path, Array<Byte>())
        let (bytes, success) = getFileContent(path)
        @Expect(success, false)
        @Expect(bytes.size, 0)
    } finally {
        remove(dir, recursive: true)
    }
}

// sysfs reports a page-sized file but returns only the short attribute value.
@When[os == "Linux"]
@Test
func shortReadHasNoZeroTail(): Unit {
    let (bytes, success) = getFileContent("/sys/class/net/lo/mtu")
    @Expect(success, true)
    @Expect(bytes.size > 0, true)
    @Expect(bytes.contains(0), false)
}

@Test
func invalidByteKeepsValidTextOnTheSameLine(): Unit {
    let line = ArrayList<Byte>("中 ".toArray())
    line.add(0xFF)
    line.add(all: " 文".toArray())
    @Expect(byteArrayListToString(line), "中 \u{FF} 文")
    @Expect(byteArrayListToString(ArrayList<Byte>([0x63, 0x61, 0x66, 0xE9])), "caf\u{E9}")
}

package cjprof
@When[os == "Windows"]
import std.collection.ArrayList

// Return the native error without modifying the destination on failure.
@When[os != "Windows"]
foreign func rename(source: CString, destination: CString): Int32

@When[os != "Windows"]
func replaceFile(from: String, to: String): Int32 {
    try (src = unsafe { LibC.mallocCString(from).asResource() },
        dst = unsafe { LibC.mallocCString(to).asResource() }) {
        if (unsafe { rename(src.value, dst.value) } < 0) { return systemError() }
    }
    return 0
}

@When[os == "Windows"]
foreign func MoveFileExW(source: CPointer<UInt16>, destination: CPointer<UInt16>, flags: UInt32): Int32
@When[os == "Windows"]
foreign func GetLastError(): UInt32

@When[os == "Windows"]
func widePath(s: String): Array<UInt16> {
    let units = ArrayList<UInt16>()
    for (r in s.toRuneArray()) {
        let cp = UInt32(r)
        if (cp < 0x10000) { units.add(UInt16(cp)) } else {
            let rest = cp - 0x10000
            units.add(UInt16(0xd800 + (rest >> 10))); units.add(UInt16(0xdc00 + (rest & 1023)))
        }
    }
    units.add(0)
    return units.toArray()
}

@When[os == "Windows"]
func replaceFile(from: String, to: String): Int32 {
    let src = unsafe { acquireArrayRawData(widePath(from)) }
    let dst = unsafe { acquireArrayRawData(widePath(to)) }
    try {
        if (unsafe { MoveFileExW(src.pointer, dst.pointer, 1) } == 0) { return Int32(unsafe { GetLastError() }) }
    } finally { unsafe { releaseArrayRawData(dst); releaseArrayRawData(src) } }
    return 0
}

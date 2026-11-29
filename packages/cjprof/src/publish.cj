package cjprof
import std.collection.*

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

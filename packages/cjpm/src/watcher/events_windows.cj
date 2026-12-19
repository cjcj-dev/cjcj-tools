package cjpm.watcher

@When[os == "Windows"]
import std.collection.*
@When[os == "Windows"]
import std.fs.*

@When[os == "Windows"]
foreign {
    func CreateFileA(path: CString, access: UInt32, share: UInt32, security: CPointer<Unit>,
        disposition: UInt32, flags: UInt32, template: CPointer<Unit>): CPointer<Unit>
    func ReadDirectoryChangesW(handle: CPointer<Unit>, buffer: CPointer<Unit>, length: UInt32,
        watchTree: Bool, filter: UInt32, returned: CPointer<UInt32>, overlapped: CPointer<WinOverlapped>,
        completion: CPointer<Unit>): Bool
    func HasOverlappedIoCompleted(overlapped: CPointer<WinOverlapped>): Bool
    func GetOverlappedResult(handle: CPointer<Unit>, overlapped: CPointer<WinOverlapped>, returned: CPointer<UInt32>, wait: Bool): Bool
    func CancelIoEx(handle: CPointer<Unit>, overlapped: CPointer<WinOverlapped>): Bool
    func CloseHandle(handle: CPointer<Unit>): Bool
}

@When[os == "Windows"] @C
struct WinOverlapped {
    var internalValue: UIntNative = 0
    var internalHigh: UIntNative = 0
    var offset: UInt32 = 0
    var offsetHigh: UInt32 = 0
    var event: CPointer<Unit> = CPointer<Unit>()
}

@When[os == "Windows"]
class CjoPublicationEvents {
    private let paths: Array<String>
    private let handles = ArrayList<CPointer<Unit>>()
    private let buffers = ArrayList<CPointer<UInt8>>()
    private let overlaps = ArrayList<WinOverlapped>()
    private var initialCheckDone = false
    private let published = HashSet<String>()

    init(paths: Array<String>) {
        this.paths = paths
        try {
            let seen = HashSet<String>()
            for (path in paths) {
                let directory = Path(path).parent.toString()
                if (!seen.add(directory)) { continue }
                let handle = openDirectory(directory)
                handles.add(handle)
                let buffer = unsafe { LibC.malloc<UInt8>(count: 16384) }
                if (buffer.isNull()) { throw Exception("Cannot allocate Windows CJO event buffer") }
                buffers.add(buffer)
                var overlap = WinOverlapped()
                overlaps.add(overlap)
                arm(handles.size - 1)
            }
        } catch (error: Exception) { close(); throw error }
    }

    private func openDirectory(path: String): CPointer<Unit> {
        try (name = unsafe { LibC.mallocCString(path) }.asResource()) {
            let handle = unsafe { CreateFileA(name.value, 0x0001u32,
                0x00000007u32, CPointer<Unit>(), 3, 0x40000000u32 | 0x02000000u32, CPointer<Unit>()) }
            if (handle.isNull()) { throw Exception("Cannot watch CJO directory: ${path}") }
            return handle
        }
    }

    private func arm(index: Int64): Unit {
        let returned = UInt32(0)
        unsafe { ReadDirectoryChangesW(handles[index], CPointer<Unit>(buffers[index]), 16384, false,
            0x00000001u32 | 0x00000002u32 | 0x00000004u32, returned, inout overlaps[index], CPointer<Unit>()) }
    }

    func take(): Array<String> {
        let result = ArrayList<String>()
        if (!initialCheckDone) {
            initialCheckDone = true
            for (path in paths) { if (!exists(path)) { publish(path, result) } }
        }
        for (path in paths) {
            if (!published.contains(path) && !exists(path)) { publish(path, result) }
        }
        for (i in 0..handles.size) {
            if (unsafe { HasOverlappedIoCompleted(inout overlaps[i]) }) {
                var returned = UInt32(0)
                unsafe { GetOverlappedResult(handles[i], inout overlaps[i], inout returned, false) }
                arm(i)
            }
        }
        return result.toArray()
    }

    private func publish(path: String, result: ArrayList<String>): Unit {
        if (published.add(path)) { result.add(path) }
    }

    func close(): Unit {
        for (i in 0..handles.size) {
            unsafe { CancelIoEx(handles[i], inout overlaps[i]); CloseHandle(handles[i]); LibC.free(buffers[i]) }
        }
        handles.clear(); buffers.clear(); overlaps.clear()
    }
}

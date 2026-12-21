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
    func GetOverlappedResult(handle: CPointer<Unit>, overlapped: CPointer<WinOverlapped>, returned: CPointer<UInt32>, wait: Bool): Bool
    func CancelIoEx(handle: CPointer<Unit>, overlapped: CPointer<WinOverlapped>): Bool
    func CloseHandle(handle: CPointer<Unit>): Bool
}

@When[os == "Windows"]
const WIN_STATUS_PENDING: UInt32 = 0x00000103u32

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
    private let overlaps = ArrayList<CPointer<WinOverlapped>>()
    private var initialCheckDone = false
    private let published = HashSet<String>()

    init(paths: Array<String>) {
        this.paths = paths
        try {
            let seen = HashSet<String>()
            for (path in paths) {
                // Pre-create the `.cjo.flag` sentinel (matching events_darwin.cj) before
                // arming directory watches. CJC only removes and recreates/removes the
                // sentinel AFTER finishing `.cjo` serialization, and we keep no open handle
                // on the sentinel file itself so Windows unlink never hits a sharing error.
                if (!exists(path)) { File.writeTo(path, Array<UInt8>()) }
                let directory = Path(path).parent.toString()
                if (!seen.add(directory)) { continue }
                let handle = openDirectory(directory)
                handles.add(handle)
                let buffer = unsafe { LibC.malloc<UInt8>(count: 16384) }
                if (buffer.isNull()) { throw Exception("Cannot allocate Windows CJO event buffer") }
                buffers.add(buffer)
                let overlap = unsafe { LibC.malloc<WinOverlapped>(count: 1) }
                if (overlap.isNull()) { throw Exception("Cannot allocate Windows CJO overlapped struct") }
                unsafe { overlap.write(WinOverlapped()) }
                overlaps.add(overlap)
                arm(handles.size - 1)
            }
        } catch (error: Exception) { close(); throw error }
    }

    private func openDirectory(path: String): CPointer<Unit> {
        var handle = CPointer<Unit>()
        try (name = unsafe { LibC.mallocCString(path) }.asResource()) {
            handle = unsafe { CreateFileA(name.value, 0x0001u32,
                0x00000007u32, CPointer<Unit>(), 3, 0x40000000u32 | 0x02000000u32, CPointer<Unit>()) }
            if (handle.isNull() || handle.toUIntNative() == UIntNative.Max) {
                throw Exception("Cannot watch CJO directory: ${path}")
            }
        }
        return handle
    }

    private func arm(index: Int64): Unit {
        unsafe {
            overlaps[index].write(WinOverlapped())
            ReadDirectoryChangesW(handles[index], CPointer<Unit>(buffers[index]), 16384, false,
                0x00000001u32 | 0x00000002u32 | 0x00000004u32, CPointer<UInt32>(), overlaps[index], CPointer<Unit>())
        }
    }

    private func isPublished(path: String): Bool {
        if (exists(path)) { return false }
        if (path.endsWith(".flag")) {
            let cjoPath = path[0..path.size - 5]
            return exists(cjoPath)
        }
        return true
    }

    func take(): Array<String> {
        let result = ArrayList<String>()
        if (!initialCheckDone) {
            initialCheckDone = true
            for (path in paths) { if (isPublished(path)) { publish(path, result) } }
        }
        for (path in paths) {
            if (!published.contains(path) && isPublished(path)) { publish(path, result) }
        }
        for (i in 0..handles.size) {
            let completed = unsafe { UInt32(overlaps[i].read().internalValue & UIntNative(0xFFFFFFFFu32)) != WIN_STATUS_PENDING }
            if (completed) {
                var returned = UInt32(0)
                unsafe { GetOverlappedResult(handles[i], overlaps[i], inout returned, false) }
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
            if (i < overlaps.size) {
                unsafe { CancelIoEx(handles[i], overlaps[i]) }
            }
            unsafe { CloseHandle(handles[i]) }
        }
        for (overlap in overlaps) { unsafe { LibC.free(overlap) } }
        for (buffer in buffers) { unsafe { LibC.free(buffer) } }
        handles.clear(); buffers.clear(); overlaps.clear()
    }
}

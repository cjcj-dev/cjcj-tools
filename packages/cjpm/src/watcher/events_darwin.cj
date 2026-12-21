package cjpm.watcher

@When[os == "macOS"]
import std.collection.*
@When[os == "macOS"]
import std.fs.*

@When[os == "macOS"]
foreign {
    func kqueue(): Int32
    func kevent(kq: Int32, changes: CPointer<DarwinKEvent>, changeCount: Int32, events: CPointer<DarwinKEvent>,
        eventCount: Int32, timeout: CPointer<DarwinTimespec>): Int32
    // open(2) is variadic; the mode argument is never passed (no O_CREAT), so the
    // fixed-argument prefix has the same register assignment on x86_64 and arm64.
    func open(path: CString, flags: Int32): Int32
    func close(fd: Int32): Int32
    func __error(): CPointer<Int32>
}

// <sys/event.h> struct kevent for LP64 Darwin: 32 bytes.
@When[os == "macOS"]
@C
struct DarwinKEvent {
    var ident: UIntNative
    var filter: Int16
    var flags: UInt16
    var fflags: UInt32
    var data: IntNative
    var udata: CPointer<Unit>

    init(ident: UIntNative, filter: Int16, flags: UInt16, fflags: UInt32) {
        this.ident = ident
        this.filter = filter
        this.flags = flags
        this.fflags = fflags
        this.data = 0
        this.udata = CPointer<Unit>()
    }
}

@When[os == "macOS"]
@C
struct DarwinTimespec {
    var seconds: Int64 = 0
    var nanoseconds: Int64 = 0
}

@When[os == "macOS"]
const EVFILT_VNODE: Int16 = -4
@When[os == "macOS"]
const EV_ADD: UInt16 = 0x0001
@When[os == "macOS"]
const EV_CLEAR: UInt16 = 0x0020
@When[os == "macOS"]
const EV_ERROR: UInt16 = 0x4000
@When[os == "macOS"]
const NOTE_DELETE: UInt32 = 0x01
@When[os == "macOS"]
const NOTE_WRITE: UInt32 = 0x02
@When[os == "macOS"]
const NOTE_EXTEND: UInt32 = 0x04
@When[os == "macOS"]
const NOTE_ATTRIB: UInt32 = 0x08
@When[os == "macOS"]
const NOTE_RENAME: UInt32 = 0x20
@When[os == "macOS"]
const NOTE_REVOKE: UInt32 = 0x40
@When[os == "macOS"]
const O_EVTONLY: Int32 = 0x8000
@When[os == "macOS"]
const O_CLOEXEC: Int32 = 0x01000000
@When[os == "macOS"]
const DARWIN_EINTR: Int32 = 4
@When[os == "macOS"]
const DARWIN_EVENT_BATCH: Int64 = 64

// CJC writes the CJO, removes any existing `.cjo.flag`, creates it and unlinks it
// immediately. kqueue directory events carry no names and an existence check of
// such a transient file would almost always miss it. Each flag is therefore
// pre-created as an empty sentinel and its vnode is watched: CJC's removal of the
// sentinel happens only after the CJO is complete and is attributable to exactly
// one path. Parent directories are watched too (NOTE_WRITE etc.), which triggers
// an existence re-check: a missing sentinel is also a publication. The watcher
// removes stale flags before this class runs and removes sentinels in clean().
@When[os == "macOS"]
class CjoPublicationEvents {
    private var kq: Int32 = -1
    private let directories = HashMap<Int32, String>()
    private let sentinels = HashMap<Int32, String>()
    private let byDirectory = HashMap<String, ArrayList<String>>()
    private let published = HashSet<String>()
    private var initialCheckDone = false

    init(paths: Array<String>) {
        kq = unsafe { kqueue() }
        if (kq < 0) { throw Exception("Cannot create CJO notification queue: ${lastErrno()}") }
        try {
            for (path in paths) {
                let directory = Path(path).parent.toString()
                if (!byDirectory.contains(directory)) {
                    byDirectory.add(directory, ArrayList<String>())
                    let fd = openForEvents(directory)
                    directories.add(fd, directory)
                    register(fd, NOTE_WRITE | NOTE_RENAME | NOTE_EXTEND | NOTE_ATTRIB | NOTE_DELETE | NOTE_REVOKE)
                }
                (byDirectory.get(directory) ?? throw Exception("Unknown CJO directory")).add(path)
                if (!exists(path)) { File.writeTo(path, Array<UInt8>()) }
                let fd = openForEvents(path)
                sentinels.add(fd, path)
                register(fd, NOTE_DELETE | NOTE_RENAME | NOTE_REVOKE | NOTE_WRITE | NOTE_EXTEND | NOTE_ATTRIB)
            }
        } catch (error: Exception) { close(); throw error }
    }

    private func openForEvents(path: String): Int32 {
        var fd: Int32 = -1
        try (name = unsafe { LibC.mallocCString(path) }.asResource()) {
            if (name.value.isNull()) { throw Exception("Cannot allocate CJO watch path") }
            fd = unsafe { open(name.value, O_EVTONLY | O_CLOEXEC) }
            if (fd < 0) { throw Exception("Cannot watch CJO path: ${path}: ${lastErrno()}") }
        }
        return fd
    }

    private func register(fd: Int32, notes: UInt32): Unit {
        var change = DarwinKEvent(UIntNative(fd), EVFILT_VNODE, EV_ADD | EV_CLEAR, notes)
        var timeout = DarwinTimespec()
        while (true) {
            let result = unsafe { kevent(kq, inout change, 1, CPointer<DarwinKEvent>(), 0, inout timeout) }
            if (result >= 0) { return }
            let error = lastErrno()
            if (error != DARWIN_EINTR) { throw Exception("Cannot register CJO watch: ${error}") }
        }
    }

    private func lastErrno(): Int32 { unsafe { __error().read() } }

    private func publish(path: String, result: ArrayList<String>): Unit {
        if (published.add(path)) { result.add(path) }
    }

    // The sentinel only disappears when CJC removes it in its publication step.
    private func checkDirectory(directory: String, result: ArrayList<String>): Unit {
        for (path in byDirectory.get(directory) ?? ArrayList<String>()) {
            if (!published.contains(path) && !exists(path)) { publish(path, result) }
        }
    }

    func take(): Array<String> {
        let result = ArrayList<String>()
        if (!initialCheckDone) {
            initialCheckDone = true
            for (directory in byDirectory.keys()) { checkDirectory(directory, result) }
        }
        try (buffer = LibC.malloc<DarwinKEvent>(count: DARWIN_EVENT_BATCH).asResource()) {
            if (buffer.value.isNull()) { throw Exception("Cannot allocate CJO event buffer") }
            var timeout = DarwinTimespec() // zero: poll without blocking
            while (true) {
                let count = Int64(unsafe {
                    kevent(kq, CPointer<DarwinKEvent>(), 0, buffer.value, Int32(DARWIN_EVENT_BATCH), inout timeout)
                })
                if (count < 0) {
                    let error = lastErrno()
                    if (error == DARWIN_EINTR) { continue }
                    throw Exception("Cannot read CJO notification queue: ${error}")
                }
                for (i in 0..count) {
                    let event = unsafe { buffer.value.read(i) }
                    if ((event.flags & EV_ERROR) != 0) {
                        throw Exception("CJO notification queue error: ${event.data}")
                    }
                    let fd = Int32(event.ident)
                    if (let Some(path) <- sentinels.get(fd)) {
                        publish(path, result)
                    } else if (let Some(directory) <- directories.get(fd)) {
                        if ((event.fflags & (NOTE_DELETE | NOTE_RENAME | NOTE_REVOKE)) != 0) {
                            throw Exception("CJO notification queue lost its watched directory: " + directory)
                        }
                        checkDirectory(directory, result)
                    }
                }
                if (count < DARWIN_EVENT_BATCH) { break }
            }
        }
        return result.toArray()
    }

    func close(): Unit {
        // Closing a vnode fd removes its knotes; close the queue last.
        for (fd in sentinels.keys().toArray()) { let _ = unsafe { close(fd) } }
        sentinels.clear()
        for (fd in directories.keys().toArray()) { let _ = unsafe { close(fd) } }
        directories.clear()
        if (kq >= 0) {
            let descriptor = kq
            kq = -1
            let _ = unsafe { close(descriptor) }
        }
    }
}

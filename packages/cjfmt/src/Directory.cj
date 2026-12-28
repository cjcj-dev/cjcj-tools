package cjfmt

import std.collection.*
import std.fs.*
@When[os != "Linux"]
import std.io.{readToEnd, SeekPosition}

func unsafePath(path: String): FSException {
    FSException(tr("Cannot safely open '${path}'", "无法安全打开 '${path}'"))
}

// Complete the bounded scan before creating output or modifying any source.
// Keep the input root open across the scan and all subsequent relative opens.
func formatDirectory(args: Arguments, options: Options): Unit {
    let files = ArrayList<String>()
    var count: Int64 = 0
    let visited = HashSet<String>()
    let inPlace = args.output.isEmpty() || args.input == args.output
    let skip = if (!inPlace && exists(args.output)) { canonicalize(args.output).toString() } else { "" }
    try (root = FormatDirectory(args.input, false)) {
        func scan(dir: FormatDirectory, prefix: String, depth: Int64): Unit {
            if (depth > 128 || !visited.add(dir.identity())) { throw unsafePath(prefix) }
            for (entry in Directory.readFrom(dir.path)) {
                count++
                if (count > 1000000) { throw unsafePath(args.input) }
                let relative = prefix + entry.name
                if (entry.isSymbolicLink() || (!entry.isRegular() && !entry.isDirectory())) {
                    eprintln(tr("Warning: skipping link or special file '${relative}'",
                        "警告：跳过链接或特殊文件 '${relative}'"))
                } else if (entry.isDirectory()) {
                    try (child = dir.child(entry.name, false)) {
                        if (skip.isEmpty() || canonicalize(child.path).toString() != skip) {
                            scan(child, relative + "/", depth + 1)
                        }
                    }
                } else if (entry.name.endsWith(".cj")) { files.add(relative) }
            }
        }
        scan(root, "", 0)
        if (files.isEmpty()) { return }
        try (dest = if (inPlace) { root.child(".", false) } else { FormatDirectory(args.output, true) }) {
            for (relative in files) {
                let source = Path(args.input).join(relative).toString()
                try (input = root.openFile(relative, false, inPlace)) {
                    let bytes = formatBytes(source, input.readBytes(), options, args)
                    if (inPlace) { input.replace(bytes) }
                    else {
                        try (output = dest.openFile(relative, true, true)) { output.replace(bytes) }
                    }
                }
            }
        }
    }
}

@When[os == "Linux"]
foreign {
    func openat(parent: Int32, name: CString, flags: Int32, mode: UInt32): Int32
    func mkdirat(parent: Int32, name: CString, mode: UInt32): Int32
    func close(fd: Int32): Int32
    func statx(fd: Int32, path: CString, flags: Int32, mask: UInt32, data: CPointer<UInt8>): Int32
    func pread(fd: Int32, buf: CPointer<UInt8>, size: UIntNative, offset: Int64): IntNative
    func pwrite(fd: Int32, buf: CPointer<UInt8>, size: UIntNative, offset: Int64): IntNative
    func ftruncate(fd: Int32, size: Int64): Int32
}

@When[os == "Linux" && arch == "aarch64"]
const NOFOLLOW: Int32 = 0x8000
@When[os == "Linux" && arch != "aarch64"]
const NOFOLLOW: Int32 = 0x20000
@When[os == "Linux"]
const O_CLOEXEC: Int32 = 0x80000
@When[os == "Linux"]
const O_NONBLOCK: Int32 = 0x800
@When[os == "Linux" && arch == "aarch64"]
const O_DIRECTORY: Int32 = 0x4000
@When[os == "Linux" && arch != "aarch64"]
const O_DIRECTORY: Int32 = 0x10000

@When[os == "Linux"]
func closeFormatFd(fd: Int32): Unit { let _ = unsafe { close(fd) } }

@When[os == "Linux"]
func openFormatPath(parent: Int32, relative: String, directory: Bool, create: Bool, writable: Bool): Int32 {
    var current = parent
    let parts = relative.split("/", removeEmpty: true)
    try {
        for (i in 0..parts.size) {
            let folder = directory || i + 1 < parts.size
            // O_CLOEXEC, O_NONBLOCK (a FIFO may have replaced a file), O_NOFOLLOW.
            let flags: Int32 = O_CLOEXEC | O_NONBLOCK | if (folder) { O_DIRECTORY | NOFOLLOW }
                else { NOFOLLOW |
                    (if (create) { 0x41 } else if (writable) { 2 } else { 0 }) }
            try (name = unsafe { LibC.mallocCString(parts[i]) }.asResource()) {
                if (name.value.isNull()) { throw unsafePath(relative) }
                var next = unsafe { openat(current, name.value, flags, 0o666) }
                if (next < 0 && folder && create) {
                    let _ = unsafe { mkdirat(current, name.value, 0o777) }
                    next = unsafe { openat(current, name.value, flags, 0) }
                }
                if (next < 0) { throw unsafePath(relative) }
                if (current != parent) { closeFormatFd(current) }
                current = next
            }
        }
        return current
    } catch (e: Exception) {
        if (current != parent) { closeFormatFd(current) }
        throw e
    }
}

// Linux statx has a fixed ABI across host architectures. Inspect the held
// descriptor (AT_EMPTY_PATH) before reading or truncating, including outputs.
@When[os == "Linux"]
func formatMetadata(fd: Int32, path: String, regular: Bool): (String, Int64) {
    let result: (String, Int64)
    let label = if (path.isEmpty()) { "fd ${fd}" } else { path }
    try (buf = LibC.malloc<UInt8>(count: 256).asResource(), name = unsafe { LibC.mallocCString(path) }.asResource()) {
        let p = buf.value
        unsafe {
            if (p.isNull() || name.value.isNull() || statx(fd, name.value, 0x1000, 0x305, p) != 0 ||
                (CPointer<UInt32>(p).read() & 0x305) != 0x305) { throw unsafePath(label) }
            let mode = CPointer<UInt16>(p + 28).read()
            let links = CPointer<UInt32>(p + 16).read()
            if (regular && ((mode & 0xf000) != 0x8000 || links != 1)) { throw unsafePath(label) }
            let dev = CPointer<UInt64>(p + 136).read()
            let ino = CPointer<UInt64>(p + 32).read()
            result = ("${dev}:${ino}", CPointer<Int64>(p + 40).read())
        }
    }
    result
}

@When[os == "Linux"]
func sameFile(source: String, target: String): Bool {
    formatMetadata(-100, source, false)[0] == formatMetadata(-100, target, false)[0]
}

@When[os == "Linux"]
class FormatDirectory <: Resource {
    private var fd: Int32 = -1
    init(path: String, create: Bool) {
        let base = if (path.startsWith("/")) { "/" } else { "." }
        try (name = unsafe { LibC.mallocCString(base) }.asResource()) {
            if (name.value.isNull()) { throw unsafePath(path) }
            let root = unsafe { openat(-100, name.value, O_DIRECTORY | NOFOLLOW | O_CLOEXEC, 0) }
            if (root < 0) { throw unsafePath(path) }
            try { fd = openFormatPath(root, path, true, create, false) }
            finally { if (fd != root) { closeFormatFd(root) } }
        }
    }
    init(descriptor: Int32) { fd = descriptor }
    prop path: String { get() { "/proc/self/fd/${fd}/." } }
    func identity(): String { formatMetadata(fd, "", false)[0] }
    func child(name: String, create: Bool): FormatDirectory {
        FormatDirectory(openFormatPath(fd, name, true, create, false))
    }
    func openFile(name: String, create: Bool, writable: Bool): FormatFile {
        FormatFile(openFormatPath(fd, name, false, create, writable))
    }
    public func isClosed(): Bool { fd < 0 }
    public func close(): Unit { if (fd >= 0) { closeFormatFd(fd); fd = -1 } }
}

@When[os == "Linux"]
class FormatFile <: Resource {
    private var fd: Int32 = -1
    init(descriptor: Int32) { fd = descriptor }
    public func isClosed(): Bool { fd < 0 }
    public func close(): Unit { if (fd >= 0) { closeFormatFd(fd); fd = -1 } }
    func readBytes(): Array<UInt8> {
        let data = Array<UInt8>(formatMetadata(fd, "", true)[1], repeat: 0)
        transfer(data, false)
        data
    }
    func replace(data: Array<UInt8>): Unit {
        formatMetadata(fd, "", true)
        transfer(data, true)
        if (unsafe { ftruncate(fd, data.size) } != 0) { throw unsafePath("fd ${fd}") }
    }
    private func transfer(data: Array<UInt8>, writing: Bool): Unit {
        var at: Int64 = 0
        while (at < data.size) {
            let count = UIntNative(min(data.size - at, 65536))
            let n = unsafe {
                let handle = acquireArrayRawData(data)
                let result = if (writing) { pwrite(fd, handle.pointer + at, count, at) }
                    else { pread(fd, handle.pointer + at, count, at) }
                releaseArrayRawData(handle)
                Int64(result)
            }
            if (n <= 0) { throw unsafePath("fd ${fd}") }
            at += n
        }
    }
}

@When[os == "Windows"]
foreign {
    func GetFileInformationByHandle(handle: IntNative, info: CPointer<UInt32>): Int32
}

@When[os == "Windows"]
func singleLink(file: File): Bool {
    var valid = false
    try (info = LibC.malloc<UInt32>(count: 13).asResource()) {
        unsafe {
            // BY_HANDLE_FILE_INFORMATION.dwFileAttributes and nNumberOfLinks.
            valid = !info.value.isNull() && GetFileInformationByHandle(file.fileDescriptor.fileHandle, info.value) != 0 &&
                (info.value.read() & 0x410) == 0 && info.value.read(10) == 1
        }
    }
    valid
}

@When[os == "macOS"]
foreign {
    func fstat(fd: Int32, info: CPointer<UInt16>): Int32
}

@When[os == "macOS"]
func singleLink(file: File): Bool {
    var valid = false
    try (info = LibC.malloc<UInt16>(count: 128).asResource()) {
        unsafe {
            valid = !info.value.isNull() && fstat(Int32(file.fileDescriptor.fileHandle), info.value) == 0 &&
                (info.value.read(2) & 0xf000) == 0x8000 && info.value.read(3) == 1
        }
    }
    valid
}

@When[os != "Linux" && os != "Windows" && os != "macOS"]
func singleLink(file: File): Bool { false }

@When[os != "Linux"]
func sameFile(source: String, target: String): Bool {
    if (canonicalize(source) == canonicalize(target)) { return true }
    try (file = File(target, OpenMode.Read)) { return !singleLink(file) }
    return true
}

@When[os != "Linux"]
func checkedDirectory(path: Path, create: Bool): Unit {
    if (path.isEmpty()) { return }
    if (path.parent != path) { checkedDirectory(path.parent, create) }
    if (!exists(path) && create) { Directory.create(path) }
    let info = FileInfo(path)
    if (info.isSymbolicLink() || !info.isDirectory()) { throw unsafePath(path.toString()) }
}

@When[os != "Linux"]
class FormatDirectory <: Resource {
    let path: String
    init(path: String, create: Bool) {
        checkedDirectory(Path(path), create)
        this.path = path
    }
    func identity(): String { canonicalize(path).toString() }
    func child(name: String, create: Bool): FormatDirectory {
        FormatDirectory(Path(path).join(name).toString(), create)
    }
    func openFile(name: String, create: Bool, writable: Bool): FormatFile {
        let target = Path(path).join(name)
        checkedDirectory(target.parent, create)
        if (!exists(target) && create) {
            try (newFile = File.create(target)) {}
        }
        let info = FileInfo(target)
        if (info.isSymbolicLink() || !info.isRegular()) { throw unsafePath(name) }
        return FormatFile(File(target, if (writable) { OpenMode.ReadWrite } else { OpenMode.Read }))
    }
    public func isClosed(): Bool { false }
    public func close(): Unit {}
}

@When[os != "Linux"]
class FormatFile <: Resource {
    let file: File
    init(file: File) { this.file = file }
    public func isClosed(): Bool { file.isClosed() }
    public func close(): Unit { file.close() }
    func readBytes(): Array<UInt8> {
        if (!singleLink(file)) { throw unsafePath(file.info.path.toString()) }
        readToEnd(file)
    }
    func replace(data: Array<UInt8>): Unit {
        if (!singleLink(file)) { throw unsafePath(file.info.path.toString()) }
        file.seek(SeekPosition.Begin(0))
        file.write(data)
        file.setLength(data.size)
    }
}

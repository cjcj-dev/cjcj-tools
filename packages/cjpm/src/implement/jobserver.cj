// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.convert.*
import std.env.getVariable
@When[os != "Windows"]
import std.env.getTempDirectory
@When[os != "Windows"]
import std.fs.*
import std.sync.*

import cjpm.util.tr
import cjpm.config.EnvironmentBuilder

@When[os == "Windows"]
let jobserverSequence = AtomicInt64(0)
@When[os == "Windows"]
private let ERROR_ALREADY_EXISTS: UInt32 = 183u32
@When[os == "Windows"]
private let WAIT_OBJECT_0: UInt32 = 0u32

@When[os == "Windows"]
foreign {
    // A normal runtime transition can overwrite the thread's last error between
    // CreateSemaphoreA and GetLastError, hiding ERROR_ALREADY_EXISTS.
    @FastNative
    func CreateSemaphoreA(attributes: CPointer<Unit>, initial: Int32, maximum: Int32, name: CString): CPointer<Unit>
    func GetCurrentProcessId(): UInt32
    @FastNative
    func GetLastError(): UInt32
    func WaitForSingleObject(handle: CPointer<Unit>, milliseconds: UInt32): UInt32
    func ReleaseSemaphore(handle: CPointer<Unit>, count: Int32, previousCount: CPointer<Int32>): Int32
    func CloseHandle(handle: CPointer<Unit>): Int32
}

@When[os != "Windows"]
private let JOBSERVER_OPEN_READ_WRITE: Int32 = 2
@When[os == "Linux"]
private let JOBSERVER_OPEN_NONBLOCK: Int32 = 0x800
@When[os == "Linux"]
private let JOBSERVER_OPEN_CLOEXEC: Int32 = 0x80000
@When[os == "Linux"]
private let JOBSERVER_EAGAIN: Int32 = 11
@When[os == "macOS" || os == "iOS"]
private let JOBSERVER_OPEN_NONBLOCK: Int32 = 0x4
@When[os == "macOS" || os == "iOS"]
private let JOBSERVER_OPEN_CLOEXEC: Int32 = 0x1000000
@When[os == "macOS" || os == "iOS"]
private let JOBSERVER_EAGAIN: Int32 = 35
@When[os != "Windows"]
private let JOBSERVER_FIFO_MODE: UInt32 = 0x180u32
private let JOBSERVER_TOKEN: UInt8 = b'+'

@When[os != "Windows"]
foreign {
    func mkfifo(path: CString, mode: UInt32): Int32
    func open(path: CString, flags: Int32, ...): Int32
    func read(fd: Int32, buffer: CPointer<Unit>, count: UIntNative): IntNative
    func write(fd: Int32, buffer: CPointer<Unit>, count: UIntNative): IntNative
    func close(fd: Int32): Int32
}

@When[os == "Linux" && env == "android"]
foreign func __errno(): CPointer<Int32>

@When[os == "Linux" && env != "android"]
foreign func __errno_location(): CPointer<Int32>

@When[os == "macOS" || os == "iOS"]
foreign func __error(): CPointer<Int32>

@When[os == "Linux" && env == "android"]
private func jobserverErrno(): Int32 { unsafe { __errno().read() } }

@When[os == "Linux" && env != "android"]
private func jobserverErrno(): Int32 { unsafe { __errno_location().read() } }

@When[os == "macOS" || os == "iOS"]
private func jobserverErrno(): Int32 { unsafe { __error().read() } }

@When[os != "Windows"]
private func retryJobserverIO(error: Int32): Bool {
    if (error == JOBSERVER_EAGAIN) {
        sleep(200 * Duration.microsecond)
        return true
    }
    return error == 4 // EINTR
}

@When[os != "Windows"]
private func openJobserverFifo(path: CString): Int32 {
    let flags = JOBSERVER_OPEN_READ_WRITE | JOBSERVER_OPEN_NONBLOCK | JOBSERVER_OPEN_CLOEXEC
    for (_ in 0..32) {
        let fd = unsafe { open(path, flags) }
        if (fd >= 0 || !retryJobserverIO(jobserverErrno())) {
            return fd
        }
    }
    return -1
}

func findJobserverAuth(flags: String): ?String {
    let authPrefix = "--jobserver-auth="
    let fdsPrefix = "--jobserver-fds="
    var auth: ?String = None
    for (field in flags.replace("\t", " ").split(" ", removeEmpty: true)) {
        if (field.startsWith(authPrefix)) {
            auth = Some(field[authPrefix.size..])
        } else if (field.startsWith(fdsPrefix)) {
            auth = Some(field[fdsPrefix.size..])
        }
    }
    return auth
}

@When[os == "Windows" || test]
func isWindowsSemaphoreAuth(auth: String): Bool {
    if (auth.isEmpty() || auth.startsWith("-") || auth.contains(",-") || auth.startsWith("fifo:") ||
        auth.contains("\0") || auth.contains(" ") || auth.contains("\t")) {
        return false
    }
    if (let Some(comma) <- auth.indexOf(",")) {
        return Int32.tryParse(auth[..comma], radix: 10).isNone() ||
            Int32.tryParse(auth[comma + 1..], radix: 10).isNone()
    }
    return true
}

@When[os != "Windows"]
private func isPosixJobserverAuth(auth: String): Bool {
    if (auth.startsWith("fifo:")) {
        return auth.size > 5
    }
    if (let Some(comma) <- auth.indexOf(",")) {
        let reader = Int32.tryParse(auth[..comma], radix: 10) ?? -1
        let writer = Int32.tryParse(auth[comma + 1..], radix: 10) ?? -1
        return reader >= 0 && writer >= 0
    }
    return false
}

// Use the last auth in the first variable that specifies one, even if disabled.
private func hasOuterJobserver(): Bool {
    for (name in ["CARGO_MAKEFLAGS", "MAKEFLAGS", "MFLAGS"]) {
        if (let Some(auth) <- findJobserverAuth(getVariable(name) ?? "")) {
            @When[os == "Windows"]
            let valid = isWindowsSemaphoreAuth(auth)
            @When[os != "Windows"]
            let valid = isPosixJobserverAuth(auth)
            return valid
        }
    }
    return false
}

private var activeJobserver: ?Jobserver = None
private let activeJobserverMutex = Mutex()

class JobserverPermit {
    private let owner: Jobserver
    private let implicit: Bool
    private let token: UInt8
    private var released: Bool = false

    JobserverPermit(owner: Jobserver, implicit: Bool, token!: UInt8 = JOBSERVER_TOKEN) {
        this.owner = owner
        this.implicit = implicit
        this.token = token
    }

    func release(): Unit {
        if (released) {
            return
        }
        released = true
        owner.release(implicit, token)
    }
}

class Jobserver {
    private let mutex = Mutex()
    private let authValue: String
    @When[os != "Windows"]
    private let fifoDirectory: Path
    @When[os != "Windows"]
    private let fd: Int32
    @When[os == "Windows"]
    private let semaphore: CPointer<Unit>
    private let initialTokenCount: Int64
    private var implicitHeld: Bool = false
    private var activeCount: Int64 = 0
    private var peakActiveCount: Int64 = 0
    private var closed: Bool = false

    @When[os == "Windows"]
    init(name: String, semaphore: CPointer<Unit>, initialTokenCount: Int64) {
        this.authValue = name
        this.semaphore = semaphore
        this.initialTokenCount = initialTokenCount
    }

    @When[os != "Windows"]
    init(fifoDirectory: Path, fifoPath: Path, fd: Int32, initialTokenCount: Int64) {
        this.fifoDirectory = fifoDirectory
        this.authValue = "fifo:${fifoPath.toString()}"
        this.fd = fd
        this.initialTokenCount = initialTokenCount
    }

    func authFlags(): String {
        return "--jobserver-auth=${authValue} -j${initialTokenCount + 1}"
    }

    func tryAcquire(): ?JobserverPermit {
        synchronized(mutex) {
            if (!implicitHeld) {
                implicitHeld = true
                recordAcquire()
                return Some(JobserverPermit(this, true))
            }
            if (let Some(token) <- tryReadToken()) {
                recordAcquire()
                return Some(JobserverPermit(this, false, token: token))
            }
            return None
        }
    }

    func acquire(): JobserverPermit {
        while (true) {
            if (let Some(permit) <- tryAcquire()) {
                return permit
            }
            sleep(200 * Duration.microsecond)
        }
        throw Exception("unreachable jobserver acquire")
    }

    private func recordAcquire(): Unit {
        activeCount++
        if (activeCount > peakActiveCount) {
            peakActiveCount = activeCount
        }
    }

    func release(implicit: Bool, token: UInt8): Unit {
        synchronized(mutex) {
            if (implicit) {
                implicitHeld = false
            } else if (!writeToken(token)) {
                eprintln(tr("warning: failed to return GNU jobserver token", "警告：归还 GNU jobserver 令牌失败"))
            }
            if (activeCount > 0) {
                activeCount--
            }
        }
    }

    func finishBuild(): Unit {
        var returnedTokens: Int64 = 0
        var restoredTokens: Int64 = 0
        synchronized(mutex) {
            while (let Some(_) <- tryReadToken()) {
                returnedTokens++
            }
            restoredTokens = if (returnedTokens < initialTokenCount) {
                initialTokenCount - returnedTokens
            } else {
                0
            }
            if (!seedTokens()) {
                eprintln(tr("warning: failed to restore GNU jobserver tokens", "警告：恢复 GNU jobserver 令牌失败"))
            }
            if ((getVariable("CJPM_JOBSERVER_TRACE") ?? "") == "1") {
                println("CJPM_JOBSERVER tokens initial=${initialTokenCount} returned=${returnedTokens} " +
                    "restored=${restoredTokens} active=${activeCount} peak=${peakActiveCount}")
            }
        }
    }

    func closeServer(): Unit {
        synchronized(mutex) {
            if (closed) {
                return
            }
            closed = true
            closeDescriptor()
        }
    }

    @When[os != "Windows"]
    private func tryReadToken(): ?UInt8 {
        try (token = LibC.malloc<UInt8>().asResource()) {
            if (token.value.isNull()) {
                return None
            }
            if (unsafe { read(fd, CPointer<Unit>(token.value), UIntNative(1)) } == 1) {
                return Some(unsafe { token.value.read() })
            }
        }
        return None
    }

    @When[os == "Windows"]
    private func tryReadToken(): ?UInt8 {
        if (unsafe { WaitForSingleObject(semaphore, 0u32) } == WAIT_OBJECT_0) {
            return Some(JOBSERVER_TOKEN)
        }
        return None
    }

    func seedTokens(): Bool {
        for (_ in 0..initialTokenCount) {
            if (!writeToken(JOBSERVER_TOKEN)) {
                return false
            }
        }
        return true
    }

    @When[os != "Windows"]
    private func writeToken(tokenValue: UInt8): Bool {
        try (token = LibC.malloc<UInt8>().asResource()) {
            if (token.value.isNull()) {
                return false
            }
            unsafe { token.value.write(tokenValue) }
            for (_ in 0..32) {
                let count = unsafe { write(fd, CPointer<Unit>(token.value), UIntNative(1)) }
                if (count == 1) {
                    return true
                }
                if (count == 0 || !retryJobserverIO(jobserverErrno())) {
                    break
                }
            }
        }
        return false
    }

    @When[os == "Windows"]
    private func writeToken(_: UInt8): Bool {
        return unsafe { ReleaseSemaphore(semaphore, 1, CPointer<Int32>()) } != 0
    }

    @When[os != "Windows"]
    private func closeDescriptor(): Unit {
        let _ = unsafe { close(fd) }
        if (exists(fifoDirectory)) {
            remove(fifoDirectory, recursive: true)
        }
    }

    @When[os == "Windows"]
    private func closeDescriptor(): Unit {
        let _ = unsafe { CloseHandle(semaphore) }
    }
}

func createJobserver(maxJobs: Int64): ?Jobserver {
    if ((getVariable("CJPM_JOBSERVER") ?? "") == "0" || hasOuterJobserver()) {
        return None
    }
    let tokenCount = if (maxJobs > 1) { maxJobs - 1 } else { 0 }
    let server = createNativeJobserver(tokenCount)
    if (server.isSome()) {
        synchronized(activeJobserverMutex) {
            activeJobserver = server
        }
    }
    return server
}

@When[os != "Windows"]
private func createNativeJobserver(tokenCount: Int64): ?Jobserver {
    let directory = Directory.createTemp(getTempDirectory())
    let path = directory.join("jobserver.fifo")
    var descriptor: Int32 = -1
    try (nativePath = unsafe { LibC.mallocCString(path.toString()) }.asResource()) {
        if (nativePath.value.isNull() || unsafe { mkfifo(nativePath.value, JOBSERVER_FIFO_MODE) } != 0) {
            remove(directory, recursive: true)
            eprintln(tr("warning: failed to create GNU jobserver FIFO; using legacy cjpm concurrency",
                "警告：创建 GNU jobserver FIFO 失败，改用 cjpm 原有的并发方式"))
            return None
        }
        descriptor = openJobserverFifo(nativePath.value)
    }
    if (descriptor < 0) {
        remove(directory, recursive: true)
        eprintln(tr("warning: failed to open GNU jobserver FIFO; using legacy cjpm concurrency",
            "警告：打开 GNU jobserver FIFO 失败，改用 cjpm 原有的并发方式"))
        return None
    }
    let server = Jobserver(directory, path, descriptor, tokenCount)
    if (!server.seedTokens()) {
        server.closeServer()
        eprintln(tr("warning: failed to seed GNU jobserver FIFO; using legacy cjpm concurrency",
            "警告：初始化 GNU jobserver FIFO 失败，改用 cjpm 原有的并发方式"))
        return None
    }
    return Some(server)
}

@When[os == "Windows"]
private func createNativeJobserver(tokenCount: Int64): ?Jobserver {
    if (tokenCount > Int64(Int32.Max)) {
        eprintln(tr("warning: GNU jobserver token count exceeds the Windows semaphore limit",
            "警告：GNU jobserver 令牌数超出 Windows 信号量上限"))
        return None
    }
    let initial = Int32(tokenCount)
    // Windows requires a positive maximum even for an implicit-only -j1 build.
    let maximum: Int32 = if (initial > 0) { initial } else { 1 }
    let pid = unsafe { GetCurrentProcessId() }
    for (_ in 0..32) {
        let sequence = jobserverSequence.fetchAdd(1)
        let name = "cjpm_jobserver_${pid}_${sequence}"
        try (cName = unsafe { LibC.mallocCString(name) }.asResource()) {
            if (cName.value.isNull()) { break }
            let handle = unsafe { CreateSemaphoreA(CPointer<Unit>(), initial, maximum, cName.value) }
            let error = unsafe { GetLastError() }
            if (handle.isNull()) { break }
            if (error != ERROR_ALREADY_EXISTS) {
                return Some(Jobserver(name, handle, tokenCount))
            }
            let _ = unsafe { CloseHandle(handle) }
        }
    }
    eprintln(tr("warning: failed to create GNU jobserver semaphore; using legacy cjpm concurrency",
        "警告：创建 GNU jobserver 信号量失败，改用 cjpm 原有的并发方式"))
    return None
}

func configureJobserverEnvironment(envBuilder: EnvironmentBuilder): Unit {
    synchronized(activeJobserverMutex) {
        if (let Some(server) <- activeJobserver) {
            let flags = server.authFlags()
            envBuilder.replace("CJPM_JOBSERVER", "1")
            envBuilder.replace("CARGO_MAKEFLAGS", flags)
            envBuilder.replace("MAKEFLAGS", flags)
            envBuilder.replace("MFLAGS", flags)
        }
    }
}

func finishJobserver(server: Jobserver): Unit {
    server.finishBuild()
    synchronized(activeJobserverMutex) {
        activeJobserver = None
    }
    server.closeServer()
}

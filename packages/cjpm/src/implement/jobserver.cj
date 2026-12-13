// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

@When[(os == "Linux" || os == "macOS" || os == "iOS") && env != "ohos" && env != "android"]
import std.convert.*
import std.env.{getTempDirectory, getVariable}
import std.fs.*
import std.sync.*

import cjpm.config.EnvironmentBuilder

private let JOBSERVER_OPEN_READ_WRITE: Int32 = 2
@When[os == "Linux" && env != "ohos" && env != "android"]
private let JOBSERVER_OPEN_NONBLOCK: Int32 = 0x800
@When[os == "Linux" && env != "ohos" && env != "android"]
private let JOBSERVER_OPEN_CLOEXEC: Int32 = 0x80000
@When[os == "Linux" && env != "ohos" && env != "android"]
private let JOBSERVER_EAGAIN: Int32 = 11
@When[(os == "macOS" || os == "iOS") && env != "ohos" && env != "android"]
private let JOBSERVER_OPEN_NONBLOCK: Int32 = 0x4
@When[(os == "macOS" || os == "iOS") && env != "ohos" && env != "android"]
private let JOBSERVER_OPEN_CLOEXEC: Int32 = 0x1000000
@When[(os == "macOS" || os == "iOS") && env != "ohos" && env != "android"]
private let JOBSERVER_EAGAIN: Int32 = 35
private let JOBSERVER_FIFO_MODE: UInt32 = 0x180u32
private let JOBSERVER_TOKEN: UInt8 = b'+'

@When[(os == "Linux" || os == "macOS" || os == "iOS") && env != "ohos" && env != "android"]
foreign {
    func mkfifo(path: CString, mode: UInt32): Int32
    func open(path: CString, flags: Int32, ...): Int32
    func read(fd: Int32, buffer: CPointer<Unit>, count: UIntNative): IntNative
    func write(fd: Int32, buffer: CPointer<Unit>, count: UIntNative): IntNative
    func close(fd: Int32): Int32
}

@When[os == "Linux" && env != "ohos" && env != "android"]
foreign func __errno_location(): CPointer<Int32>

@When[(os == "macOS" || os == "iOS") && env != "ohos" && env != "android"]
foreign func __error(): CPointer<Int32>

@When[os == "Linux" && env != "ohos" && env != "android"]
private func jobserverErrno(): Int32 { unsafe { __errno_location().read() } }

@When[(os == "macOS" || os == "iOS") && env != "ohos" && env != "android"]
private func jobserverErrno(): Int32 { unsafe { __error().read() } }

@When[(os == "Linux" || os == "macOS" || os == "iOS") && env != "ohos" && env != "android"]
private func retryJobserverIO(error: Int32): Bool {
    if (error == JOBSERVER_EAGAIN) {
        sleep(200 * Duration.microsecond)
        return true
    }
    return error == 4 // EINTR
}

@When[(os == "Linux" || os == "macOS" || os == "iOS") && env != "ohos" && env != "android"]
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

// Match cjc's environment precedence and make's last-auth rule. Pass outer
// credentials through verbatim; the compiler validates the actual descriptors.
@When[(os == "Linux" || os == "macOS" || os == "iOS") && env != "ohos" && env != "android"]
private func hasOuterJobserver(): Bool {
    let authPrefix = "--jobserver-auth="
    let fdsPrefix = "--jobserver-fds="
    for (name in ["CARGO_MAKEFLAGS", "MAKEFLAGS", "MFLAGS"]) {
        let flags = getVariable(name) ?? ""
        var auth: ?String = None
        for (field in flags.replace("\t", " ").split(" ", removeEmpty: true)) {
            if (field.startsWith(authPrefix)) {
                auth = Some(field[authPrefix.size..])
            } else if (field.startsWith(fdsPrefix)) {
                auth = Some(field[fdsPrefix.size..])
            }
        }
        if (let Some(value) <- auth) {
            if (value.startsWith("fifo:")) {
                return value.size > 5
            }
            if (let Some(comma) <- value.indexOf(",")) {
                let reader = Int32.tryParse(value[..comma], radix: 10) ?? -1
                let writer = Int32.tryParse(value[comma + 1..], radix: 10) ?? -1
                return reader >= 0 && writer >= 0
            }
            return false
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
    private let fifoDirectory: Path
    private let fifoPath: Path
    private let fd: Int32
    private let initialTokenCount: Int64
    private var implicitHeld: Bool = false
    private var activeCount: Int64 = 0
    private var peakActiveCount: Int64 = 0
    private var closed: Bool = false

    Jobserver(fifoDirectory: Path, fifoPath: Path, fd: Int32, initialTokenCount: Int64) {
        this.fifoDirectory = fifoDirectory
        this.fifoPath = fifoPath
        this.fd = fd
        this.initialTokenCount = initialTokenCount
    }

    func authFlags(): String {
        return "--jobserver-auth=fifo:${fifoPath.toString()} -j${initialTokenCount + 1}"
    }

    func acquire(): JobserverPermit {
        while (true) {
            synchronized(mutex) {
                if (!implicitHeld) {
                    implicitHeld = true
                    recordAcquire()
                    return JobserverPermit(this, true)
                }
                if (let Some(token) <- tryReadToken()) {
                    recordAcquire()
                    return JobserverPermit(this, false, token: token)
                }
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
                eprintln("warning: failed to return GNU jobserver token")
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
                eprintln("warning: failed to restore GNU jobserver tokens")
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
        if (exists(fifoDirectory)) {
            remove(fifoDirectory, recursive: true)
        }
    }

    @When[(os == "Linux" || os == "macOS" || os == "iOS") && env != "ohos" && env != "android"]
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

    @When[os == "Windows" || env == "ohos" || env == "android"]
    private func tryReadToken(): ?UInt8 { None }

    func seedTokens(): Bool {
        for (_ in 0..initialTokenCount) {
            if (!writeToken(JOBSERVER_TOKEN)) {
                return false
            }
        }
        return true
    }

    @When[(os == "Linux" || os == "macOS" || os == "iOS") && env != "ohos" && env != "android"]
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

    @When[os == "Windows" || env == "ohos" || env == "android"]
    private func writeToken(_: UInt8): Bool { false }

    @When[(os == "Linux" || os == "macOS" || os == "iOS") && env != "ohos" && env != "android"]
    private func closeDescriptor(): Unit {
        let _ = unsafe { close(fd) }
    }

    @When[os == "Windows" || env == "ohos" || env == "android"]
    private func closeDescriptor(): Unit {}
}

@When[(os == "Linux" || os == "macOS" || os == "iOS") && env != "ohos" && env != "android"]
func createJobserver(maxJobs: Int64): ?Jobserver {
    if ((getVariable("CJPM_JOBSERVER") ?? "") == "0" || hasOuterJobserver()) {
        return None
    }
    let tokenCount = if (maxJobs > 1) { maxJobs - 1 } else { 0 }
    let directory = Directory.createTemp(getTempDirectory())
    let path = directory.join("jobserver.fifo")
    var descriptor: Int32 = -1
    try (nativePath = unsafe { LibC.mallocCString(path.toString()) }.asResource()) {
        if (nativePath.value.isNull() || unsafe { mkfifo(nativePath.value, JOBSERVER_FIFO_MODE) } != 0) {
            remove(directory, recursive: true)
            eprintln("warning: failed to create GNU jobserver FIFO; using legacy cjpm concurrency")
            return None
        }
        descriptor = openJobserverFifo(nativePath.value)
    }
    if (descriptor < 0) {
        remove(directory, recursive: true)
        eprintln("warning: failed to open GNU jobserver FIFO; using legacy cjpm concurrency")
        return None
    }
    let server = Jobserver(directory, path, descriptor, tokenCount)
    if (!server.seedTokens()) {
        server.closeServer()
        eprintln("warning: failed to seed GNU jobserver FIFO; using legacy cjpm concurrency")
        return None
    }
    synchronized(activeJobserverMutex) {
        activeJobserver = Some(server)
    }
    return Some(server)
}

@When[os == "Windows" || env == "ohos" || env == "android"]
func createJobserver(_: Int64): ?Jobserver {
    if ((getVariable("CJPM_JOBSERVER") ?? "") == "1") {
        eprintln("warning: GNU FIFO jobserver is unavailable on this platform; using legacy cjpm concurrency")
    }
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

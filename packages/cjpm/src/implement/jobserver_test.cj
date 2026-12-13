// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.HashMap
import std.env.{getVariables, removeVariable, setVariable}
import std.unittest.*
import std.unittest.testmacro.*
import cjpm.config.EnvironmentBuilder

@When[os == "Windows"]
private let jobserverAuthPrefix = "cjpm_jobserver_"
@When[os != "Windows"]
private let jobserverAuthPrefix = "fifo:"

private func withJobserverEnvironment(run: () -> Unit): Unit {
    let names = ["CJPM_JOBSERVER", "CARGO_MAKEFLAGS", "MAKEFLAGS", "MFLAGS"]
    let previous = HashMap<String, String>(getVariables())
    try {
        for (name in names) { removeVariable(name) }
        run()
    } finally {
        for (name in names) {
            if (let Some(value) <- previous.get(name)) {
                setVariable(name, value)
            } else {
                removeVariable(name)
            }
        }
    }
}

@Test
func jobserverDefaultsOnUnlessDisabled(): Unit {
    withJobserverEnvironment { =>
        for (jobs in [1, 2]) {
            let server = createJobserver(jobs).getOrThrow()
            try {
                let permit = server.acquire()
                let extra = server.tryAcquire()
                @Expect(extra.isSome(), jobs == 2)
                @Expect(server.tryAcquire().isNone())
                extra?.release()
                extra?.release()
                let again = server.tryAcquire()
                @Expect(again.isSome(), jobs == 2)
                @Expect(server.tryAcquire().isNone())
                again?.release()
                permit.release()
                let builder = EnvironmentBuilder()
                configureJobserverEnvironment(builder)
                let env = builder.finish(getVariables())
                let flags = server.authFlags()
                @Expect(flags.startsWith("--jobserver-auth=" + jobserverAuthPrefix))
                @Expect(flags.endsWith(" -j${jobs}"))
                @Expect(env["CJPM_JOBSERVER"], "1")
                for (name in ["CARGO_MAKEFLAGS", "MAKEFLAGS", "MFLAGS"]) {
                    @Expect(env[name], flags)
                }
            } finally {
                finishJobserver(server)
            }
        }
        setVariable("CJPM_JOBSERVER", "0")
        let disabled = createJobserver(2)
        @Expect(disabled.isNone())
        if (let Some(server) <- disabled) { finishJobserver(server) }
    }
}

@Test
func windowsJobserverAuth(): Unit {
    for (name in ["gmake_semaphore_123", "Local\\cargo-42", "Global\\make,worker", "123"]) {
        @Expect(isWindowsSemaphoreAuth(name))
    }
    for (auth in ["", "-2,-2", "-name", "3,-1", "3,4", "0,0", "fifo:", "fifo:/tmp/jobs", "a b", "a\0b"]) {
        @Expect(!isWindowsSemaphoreAuth(auth))
    }
    @Expect(findJobserverAuth("-j8").isNone())
    @Expect(findJobserverAuth("--jobserver-auth=make --jobserver-fds=-2,-2").getOrThrow(), "-2,-2")
    @Expect(findJobserverAuth("--jobserver-fds=3,4\t--jobserver-auth=make").getOrThrow(), "make")
    @Expect(findJobserverAuth("--jobserver-auth=make --jobserver-auth=").getOrThrow(), "")
}

@Test
func jobserverPreservesOuterFlags(): Unit {
    withJobserverEnvironment { =>
        let auth = jobserverAuthPrefix + "outer"
        let flags = "s -j --jobserver-fds=-2,-2\t--jobserver-auth=${auth}"
        for (name in ["CARGO_MAKEFLAGS", "MAKEFLAGS", "MFLAGS"]) {
            setVariable(name, flags)
            let nested = createJobserver(2)
            if (let Some(server) <- nested) { finishJobserver(server) }
            @Assert(nested.isNone())
            let builder = EnvironmentBuilder()
            configureJobserverEnvironment(builder)
            let env = builder.finish(getVariables())
            @Expect(env[name], flags)
            @Expect(!env.contains("CJPM_JOBSERVER"))
            removeVariable(name)
        }
        setVariable("MAKEFLAGS", flags)
        setVariable("CARGO_MAKEFLAGS", "-j8")
        @Expect(createJobserver(2).isNone())
        for (overrideFlag in ["--jobserver-auth=-2,-2", "--jobserver-fds=-2,-2", "--jobserver-auth="]) {
            setVariable("CARGO_MAKEFLAGS", flags + " " + overrideFlag)
            let local = createJobserver(2).getOrThrow()
            finishJobserver(local)
        }
    }
}

@Test
func outerDescriptorPairIsPosixOnly(): Unit {
    withJobserverEnvironment { =>
        setVariable("MAKEFLAGS", "--jobserver-fds=3,4")
        let local = createJobserver(2)
        if (let Some(server) <- local) { finishJobserver(server) }
        @Expect(local.isNone(), jobserverAuthPrefix == "fifo:")
    }
}

@When[os == "Windows"]
@Test
func jobserverRetriesSemaphoreCollision(): Unit {
    withJobserverEnvironment { =>
        let pid = unsafe { GetCurrentProcessId() }
        let name = "cjpm_jobserver_${pid}_${jobserverSequence.load()}"
        try (cName = unsafe { LibC.mallocCString(name) }.asResource()) {
            let existing = unsafe { CreateSemaphoreA(CPointer<Unit>(), 0, 1, cName.value) }
            @Assert(!existing.isNull())
            try {
                let server = createJobserver(2).getOrThrow()
                try {
                    @Expect(findJobserverAuth(server.authFlags()).getOrThrow() != name)
                    let first = server.acquire()
                    let extra = server.tryAcquire()
                    @Expect(extra.isSome())
                    extra?.release()
                    first.release()
                } finally {
                    finishJobserver(server)
                }
            } finally {
                let _ = unsafe { CloseHandle(existing) }
            }
        }
    }
}

// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.HashMap
import std.env.{getTempDirectory, getVariables, removeVariable, setVariable}
import std.fs.{Directory, remove}
import std.unittest.*
import std.unittest.testmacro.*
import cjpm.config.EnvironmentBuilder

@When[(os == "Linux" || os == "macOS" || os == "iOS") && env != "ohos" && env != "android"]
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

@When[(os == "Linux" || os == "macOS" || os == "iOS") && env != "ohos" && env != "android"]
@Test
func jobserverDefaultsOnUnlessDisabled(): Unit {
    withJobserverEnvironment { =>
        for (jobs in [1, 2]) {
            let server = createJobserver(jobs).getOrThrow()
            try {
                let permit = server.acquire()
                if (jobs == 2) {
                    // Keep the implicit slot held while borrowing and returning the FIFO byte.
                    server.acquire().release()
                    server.acquire().release()
                }
                permit.release()
                let builder = EnvironmentBuilder()
                configureJobserverEnvironment(builder)
                let env = builder.finish(getVariables())
                let flags = server.authFlags()
                @Expect(flags.startsWith("--jobserver-auth=fifo:"))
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

@When[(os == "Linux" || os == "macOS" || os == "iOS") && env != "ohos" && env != "android"]
@Test
func jobserverPreservesOuterFlags(): Unit {
    withJobserverEnvironment { =>
        let dir = Directory.createTemp(getTempDirectory())
        try {
            let fifo = dir.join("outer.fifo").toString()
            try (path = unsafe { LibC.mallocCString(fifo) }.asResource()) {
                let status = unsafe { mkfifo(path.value, 0x180u32) }
                @Assert(status, 0)
            }
            let flags = "s -j --jobserver-fds=-2,-2\t--jobserver-auth=fifo:${fifo}"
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
            setVariable("MAKEFLAGS", flags + " --jobserver-auth=-2,-2")
            let local = createJobserver(2).getOrThrow()
            finishJobserver(local)
        } finally {
            remove(dir, recursive: true)
        }
    }
}

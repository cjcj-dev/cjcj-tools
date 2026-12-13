// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.env.{getVariable, getVariables, removeVariable, setVariable}
import std.unittest.*
import std.unittest.testmacro.*
import cjpm.config.EnvironmentBuilder

@When[os == "Linux" || os == "macOS" || os == "iOS"]
@Test
func jobserverDefaultsOnUnlessDisabled(): Unit {
    let previous = getVariable("CJPM_JOBSERVER")
    try {
        removeVariable("CJPM_JOBSERVER")
        for (jobs in [1, 2]) {
            let server = createJobserver(jobs).getOrThrow()
            try {
                let permit = server.acquire()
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
    } finally {
        if (let Some(value) <- previous) {
            setVariable("CJPM_JOBSERVER", value)
        } else {
            removeVariable("CJPM_JOBSERVER")
        }
    }
}

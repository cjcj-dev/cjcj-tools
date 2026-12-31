// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.fs.*
import std.env.getTempDirectory
import std.unittest.*
import std.unittest.testmacro.*
import cjpm.config.*

@Test
func unindexableModuleNamesReportFailure(): Unit {
    let depot = Depot()
    depot.localRepo = getTempDirectory().toString()
    for (name in ["", "a", "ab", "aé", "abé"]) {
        @Expect(depot.getIndex(name, ""), "")
        let (success, message) = depot.updateIndexWithOutput(name, "")
        @Expect(success, false)
        @Expect(message.contains("'${name}'"), true)
    }
}

@When[os == "Linux"]
func openFullDevices(): Int64 {
    var count = 0
    for (fd in 0..1024) {
        try {
            if (SymbolicLink.readFrom(Path("/proc/self/fd/${fd}")).toString() == "/dev/full") { count++ }
        } catch (_: Exception) {}
    }
    count
}

@When[os == "Linux"]
@Test
func failedTomlWritesCloseTheirFiles(): Unit {
    let dir = Directory.createTemp(getTempDirectory())
    try {
        SymbolicLink.create(dir.join(INSTALL_LIST), to: Path("/dev/full"))
        let before = openFullDevices()
        @Expect(saveInstallList(dir.toString()), false)
        @Expect(openFullDevices(), before)
        @Expect(createTomlFile("/dev/full", TomlInfo()), false)
        @Expect(openFullDevices(), before)
    } finally {
        remove(dir, recursive: true)
    }
}

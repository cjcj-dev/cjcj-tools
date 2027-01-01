// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjcov.util

import std.collection.*
import std.sync.*
import std.unittest.*
import std.unittest.testmacro.*

@Test
func pathOptionsKeepArgumentBoundariesAndOrder(): Unit {
    let options = Command(["-r", "first root", "--root=second root", "-rthird root", "--source", "src dir",
        "-s", "more sources", "--exclude", "test data/*", "-i", "one file.cj", "-o", "output dir"])
    @Expect(options.rootArr.toArray(), ["first root", "second root", "third root"])
    @Expect(options.sourceArr.toArray(), ["src dir", "more sources"])
    @Expect(options.excludeArr.toArray(), ["test data/*"])
    @Expect(options.includeArr.toArray(), ["one file.cj"])
    @Expect(options.output, "output dir")
}

@When[os != "Windows"]
@Test
func largeStderrDoesNotBlockTheChild(): Unit {
    let script = "head -c 200000 /dev/zero | tr '\\0' x >&2; echo done"
    let call = spawn { => subprocessCallWithOutput("sh", ArrayList<String>(["-c", script])) }
    let (success, output, error) = call.get(Duration.second * 10)
    @Expect(success, true)
    @Expect(output, "done\n")
    @Expect(error.size, 200000)
}

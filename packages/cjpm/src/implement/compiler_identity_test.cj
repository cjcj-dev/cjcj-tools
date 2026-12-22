// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.env.getTempDirectory
import std.fs.*
import std.unittest.*
import std.unittest.testmacro.*
import cjpm.config.*

@Test
func compilerIdentityTracksTheWholeToolchain(): Unit {
    let sdk = Directory.createTemp(getTempDirectory())
    try {
        func write(name: String, content: String): Path {
            let path = sdk.join(name)
            if (!exists(path.parent)) {
                Directory.create(path.parent, recursive: true)
            }
            File.writeTo(path, content.toArray())
            path
        }
        let compiler = write("bin/cjc", "one")
        let other = write("other/cjc", "one")
        write("third_party/llvm/lib/libLLVMCore.a", "archive")
        let first = compilerIdentity(compiler, sdk, "0.0.3")
        @Expect(compilerIdentity(compiler, sdk, "0.0.3"), first)
        @Expect(compilerIdentity(compiler, sdk, "0.0.4") != first)
        @Expect(compilerIdentity(other, sdk, "0.0.3") != first)

        var previous = first
        for (name in ["bin/cjc", "third_party/llvm/bin/opt", "third_party/llvm/bin/llc",
            "third_party/llvm/lib/libLLVM.so.23.1", "third_party/llvm/lib/libLLVM.dylib",
            "third_party/llvm/bin/LLVM-23.1.dll", "third_party/llvm/bin/libLLVM-Foundation-23.1.dll"]) {
            // makeExeName only changes opt and llc on Windows hosts.
            write(if (name.endsWith("opt") || name.endsWith("llc")) { makeExeName(name) } else { name }, "replaced")
            let current = compilerIdentity(compiler, sdk, "0.0.3")
            @Expect(current != previous, true)
            @Expect(compilerIdentity(compiler, sdk, "0.0.3"), current)
            previous = current
        }
        write("third_party/llvm/lib/libLLVMCore.a", "unrelated archive")
        @Expect(compilerIdentity(compiler, sdk, "0.0.3"), previous)
        // An unreadable compiler must not break the build.
        @Expect(compilerIdentity(sdk.join("missing"), None, "0.0.3").size, 2)
    } finally {
        remove(sdk, recursive: true)
    }
}

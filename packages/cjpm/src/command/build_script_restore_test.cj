// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.command

import std.env.getTempDirectory
import std.fs.*
import std.unittest.*
import std.unittest.testmacro.*
import cjpm.config.RELOCATED_SCRIPT_MAP

@Test
func oneFailedRestoreDoesNotStrandTheOtherScripts(): Unit {
    let root = Directory.createTemp(getTempDirectory())
    try {
        let present = Array<String>(6, {index => root.join("present${index}.cj").toString()})
        for (script in present) {
            File.writeTo("${script}.bak", script.toArray())
        }
        for (index in 0..6) {
            RELOCATED_SCRIPT_MAP.add(root.join("missing${index}.cj").toString())
        }
        RELOCATED_SCRIPT_MAP.add(all: present)
        @Expect(postCommandScript(), false)
        for (script in present) {
            @Expect(exists(script), true)
        }
    } finally {
        RELOCATED_SCRIPT_MAP.clear()
        remove(root, recursive: true)
    }
}

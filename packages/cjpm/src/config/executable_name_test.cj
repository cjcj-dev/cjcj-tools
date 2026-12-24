// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.config

import std.unittest.*
import std.unittest.testmacro.*

@Test
func executableNameAcceptsNamesProducedByCjpm(): Unit {
    for (name in ["main", "main.exe", "my-app_1.0", "pkg.sub", "_app", "__app.sub", "pkg@org", "pkg.sub@org",
        "_pkg@_org", "pkg@org.exe", "pkg@org.wasm", "org::pkg", "org::pkg.sub", "_org::_pkg"]) {
        @Expect("${name}: ${isValidExecutableName(name)}", "${name}: true")
    }
}

@Test
func executableNameRejectsPathsAndInvalidSymbols(): Unit {
    for (name in ["../bin/sh", "/bin/sh", "./main", "a/b", "a\\b", "..\\main", "C:\\main.exe", "C:main", "..", ".",
        "a..b", ".main", "pkg@..", "pkg@org/x", "pkg@../x", "..::pkg", "org::..", "org::../pkg", "org::a/b"]) {
        @Expect("${name}: ${isValidExecutableName(name)}", "${name}: false")
    }
    for (name in ["", "_", "1app", "-app", "@org", "pkg@", "::pkg", "org::", "a@b@c", "a::b::c", "a::b@c", "a:::b",
        "pkg@.exe", "pkg@org.dll", "main\n", "\nmain", "a\nb", "a\rb", "a\tb", "main\u{0}", "a\u{7F}", "a b", "a;b",
        "$(a)", "`a`", "a|b", "a&b", "a*", "\"a\"", "应用"]) {
        @Expect("${name}: ${isValidExecutableName(name)}", "${name}: false")
    }
}

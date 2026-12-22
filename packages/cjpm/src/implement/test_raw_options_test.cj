// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import cjpm.config.*
import cjpm.util.PackageFqName

private func testCompileArgs(package_!: String = "", conditional!: String = "", cli!: String = "",
    profile!: String = ""): Array<String> {
    let item = ResolveItem()
    item.fullName = "demo"
    item.rootPkgName = "demo"
    item.compileOption = package_
    item.customizedOption.add("mode", conditional)
    let config = TestConfig()
    config.customizedOption = HashSet<String>(["mode"])
    config.globalConfig.overrideCompileOption = cli
    let options = JsonObject()
    options.put("compile-option", JsonString(profile))
    config.profile.value.put("build", options)
    let resolved = ModuleResolve(resolves: ArrayList<ResolveItem>([item]))
    getLinkList(resolved, "demo", HashSet<String>(), config).toArray()
}

@Test
func testCompilationResolvesRawLtoLikeBuild(): Unit {
    for ((option, expected) in [
        ("--lto=none", Array<String>()),
        ("--lto none", Array<String>()),
        ("--lto=full --lto=none", Array<String>()),
        ("--lto 'full'", ["--lto", "full"]),
        ("--lto=\"thin\" -g", ["-g", "--lto", "thin"]),
        ("--lto=none --lto full", ["--lto", "full"]),
        ("-O2 --cfg \"a=b\"", ["-O2", "--cfg", "a=b"])
    ]) {
        let (build, _) = resolveRawCompileOptions(ArrayList<String>(), option, "")
        @Expect(build.toArray(), expected)
        @Expect(testCompileArgs(package_: option), expected)
        @Expect(testCompileArgs(conditional: option), expected)
        @Expect(testCompileArgs(cli: option), expected)
        @Expect(testCompileArgs(profile: option), expected)
    }
}

@Test
func laterTestOptionSourceReplacesRawLto(): Unit {
    @Expect(testCompileArgs(conditional: "--lto=thin", package_: "--lto=full"), ["--lto", "full"])
    @Expect(testCompileArgs(package_: "--lto=full", cli: "--lto=none"), Array<String>())
    @Expect(testCompileArgs(cli: "--lto=none", profile: "--lto thin"), ["--lto", "thin"])
}

@Test
func testProfileLtoFollowsRawLtoLikeBuild(): Unit {
    let pkgInfo = PkgTestInfo(PackageFqName("demo"), CJMPSource(".", "."),
        linkOptions: testCompileArgs(package_: "--lto=thin"), modulePath: ".")
    let config = TestConfig()
    config.isLto = true
    config.ltoValue = "full"
    let args = ArrayList<String>()
    appendTestLinkOptions(args, pkgInfo, config)
    @Expect(args.toArray(), ["--lto", "thin", "--lto=full"])
}

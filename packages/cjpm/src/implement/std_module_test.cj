// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.env.getTempDirectory
import std.fs.*
import std.unittest.*
import std.unittest.testmacro.*
import cjpm.config.*

// Scan the package `${root}.${name}` of a module without declared dependencies and return its edges.
private func scannedEdges(root: String, name: String, source: String): ArrayList<String> {
    let scratch = canonicalize(Directory.createTemp(getTempDirectory()))
    try {
        let packageDir = scratch.join("src").join(name)
        Directory.create(packageDir, recursive: true)
        File.writeTo(packageDir.join("a.cj"), "package ${root}.${name}\n${source}\n".toArray())

        let item = ResolveItem()
        item.rootPkgName = root
        item.modulePath = scratch.toString()
        item.outputType = Static
        item.packagePath = CJMPSource(scratch.toString(), "src").dirs().iterator().next().getOrThrow()
        let (checked, _) = DepModel(GlobalConfig()).runPackageTask(item, 0, HashSet<String>(), item.compileOption)
        @Assert(checked)
        @Assert(item.fullName, "${root}.${name}")
        let edges = ArrayList<String>()
        for ((edge, _) in item.requireDoublePkgs) { edges.add(edge) }
        return edges
    } finally {
        try { remove(scratch, recursive: true) } catch (_: Exception) {}
    }
}

private func staticTaskOptions(root: String): ArrayList<String> {
    appendCommandOptions(CompileTask(
        id: TaskId.Compile("${root}.fs", targetConfigName, false, false, Static, ""),
        rootPkgName: root,
        fullName: "${root}.fs",
        outputType: Static,
        target: targetConfigName
    ))
}

@Test
func stdModuleKeepsEdgesBetweenItsPackages(): Unit {
    let edges = scannedEdges("std", "fs", "import std.collection.ArrayList")
    @Assert(edges.contains("std.collection"))
    // The prelude edge is implicit: no import names it.
    @Assert(edges.contains("std.core"))

    @Assert(!scannedEdges("std", "core", "public func f(): Int64 { 1 }").contains("std.core"))
}

@Test
func otherModulesDoNotScheduleStdPackages(): Unit {
    @Assert(scannedEdges("app", "fs", "import std.collection.ArrayList").isEmpty())
}

@Test
func onlyStdModuleMayExposeNonPublicDeclarations(): Unit {
    @Assert(!staticTaskOptions("std").contains("--no-sub-pkg"))
    @Assert(staticTaskOptions("app").contains("--no-sub-pkg"))
}

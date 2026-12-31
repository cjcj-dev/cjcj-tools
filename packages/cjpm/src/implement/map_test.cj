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
import stdx.encoding.json.*

@Test
func tarjanDetectsAcyclicCyclesAndSelfLoops(): Unit {
    // Acyclic diamond
    let dagNodes = ["a", "b", "c", "d"]
    let dagAdj = HashMap<String, ArrayList<String>>([
        ("a", ArrayList<String>(["b", "c"])),
        ("b", ArrayList<String>(["d"])),
        ("c", ArrayList<String>(["d"])),
        ("d", ArrayList<String>())
    ])
    let dagCycles = findTarjanCycles(dagNodes, dagAdj)
    @Assert(dagCycles.size, 0)

    // Two disjoint cycles (a <-> b, c -> d -> e -> c) plus a self-loop (f -> f) and leaf g
    let cycNodes = ["g", "f", "e", "d", "c", "b", "a"]
    let cycAdj = HashMap<String, ArrayList<String>>([
        ("a", ArrayList<String>(["b", "g"])),
        ("b", ArrayList<String>(["a"])),
        ("c", ArrayList<String>(["d"])),
        ("d", ArrayList<String>(["e"])),
        ("e", ArrayList<String>(["c"])),
        ("f", ArrayList<String>(["f"])),
        ("g", ArrayList<String>())
    ])
    let cycles = findTarjanCycles(cycNodes, cycAdj)
    @Assert(cycles.size, 3)
    @Assert(String.join(cycles[0].toArray(), delimiter: ","), "a,b")
    @Assert(String.join(cycles[1].toArray(), delimiter: ","), "c,d,e")
    @Assert(String.join(cycles[2].toArray(), delimiter: ","), "f")
}

@Test
func scanCangjieSourceCountsEscapedLineFeedsInQuotedStrings(): Unit {
    for (quoteChar in ["\"", "'"]) {
        let source = quoteChar + "a\\\n" + quoteChar + " func x() {}"
        let scanned = scanCangjieSource("example.cj", "demo", source)
        @Assert(scanned.symbols.size, 1)
        @Expect(scanned.symbols[0].name, "x")
        @Expect(scanned.symbols[0].line, 2)
    }
}

@Test
func scanCangjieSourceExtractsImportsSymbolsVisibilityAndCc(): Unit {
    let source = """
package demo.core

/* nested /* comment with fake func ignored() {} */ end */
import demo.util.*
import demo.io.{Reader, Writer as W}

// line comment: public class NotReal {}
let rawFake = #"public func alsoNotReal() { if (a && b) {} }"#

public class Engine {
    public func run(): Unit {}
}

protected struct Config {
    let x: Int64 = 1
}

private func helper(a: Bool, b: Bool): Int64 {
    if (a && b) {
        for (i in 0..3) {
            match (i) {
                case 0 => return 1
                case _ => ()
            }
        }
    }
    return 0
}

type Alias = Int64
public const MAX_ITEMS: Int64 = 16
"""
    let scanned = scanCangjieSource("src/core/engine.cj", "demo", source)
    @Assert(scanned.pkg, "demo.core")
    @Assert(scanned.imports.size, 3)
    @Assert(scanned.imports[0], "demo.util.*")
    @Assert(scanned.imports[1], "demo.io.Reader")
    @Assert(scanned.imports[2], "demo.io.Writer")

    // Expect: rawFake (let), Engine (class), Config (struct), helper (func), Alias (type), MAX_ITEMS (const)
    @Assert(scanned.symbols.size, 6)
    @Assert(scanned.symbols[0].kind, "let")
    @Assert(scanned.symbols[0].name, "rawFake")
    @Assert(scanned.symbols[0].visibility, "internal")

    @Assert(scanned.symbols[1].kind, "class")
    @Assert(scanned.symbols[1].name, "Engine")
    @Assert(scanned.symbols[1].visibility, "public")
    @Assert(scanned.symbols[1].lines, 3)

    @Assert(scanned.symbols[2].kind, "struct")
    @Assert(scanned.symbols[2].name, "Config")
    @Assert(scanned.symbols[2].visibility, "protected")

    @Assert(scanned.symbols[3].kind, "func")
    @Assert(scanned.symbols[3].name, "helper")
    @Assert(scanned.symbols[3].visibility, "private")
    // 1 base + if + && + for + case + case = 6
    @Assert(scanned.symbols[3].cc, 6)

    @Assert(scanned.symbols[4].kind, "type")
    @Assert(scanned.symbols[4].name, "Alias")
    @Assert(scanned.symbols[5].kind, "const")
    @Assert(scanned.symbols[5].name, "MAX_ITEMS")
    @Assert(scanned.symbols[5].visibility, "public")
}

@Test
func buildMapReportWorkspaceGraphCyclesHotspotsAndJson(): Unit {
    let tempDir = Directory.createTemp(getTempDirectory()).toString()
    try {
        let pkgA = Path(tempDir).join("mod_a")
        let pkgB = Path(tempDir).join("mod_b")
        Directory.create(pkgA.join("src").join("alpha"), recursive: true)
        Directory.create(pkgB.join("src").join("beta"), recursive: true)

        File.writeTo(Path(tempDir).join("cjpm.toml"), """
[workspace]
members = ["mod_a", "mod_b"]
""".toArray())
        File.writeTo(pkgA.join("cjpm.toml"), """
[package]
cjc-version = "1.0.0"
name = "mod_a"
version = "1.0.0"
output-type = "static"
""".toArray())
        File.writeTo(pkgB.join("cjpm.toml"), """
[package]
cjc-version = "1.0.0"
name = "mod_b"
version = "1.0.0"
output-type = "static"
""".toArray())

        File.writeTo(pkgA.join("src").join("alpha").join("a.cj"), """
package mod_a.alpha
import mod_b.beta.fromBeta

public func bigHub(x: Int64): Int64 {
    if (x > 0 && x < 10) {
        for (i in 0..x) {
            if (i == 2 || i == 3) {
                return i
            }
        }
    }
    return fromBeta(x)
}
""".toArray())
        File.writeTo(pkgA.join("src").join("alpha").join("a_test.cj"), """
package mod_a.alpha
@Test
func testAlpha(): Unit {}
""".toArray())
        File.writeTo(pkgB.join("src").join("beta").join("b.cj"), """
package mod_b.beta
import mod_a.alpha.*

public func fromBeta(x: Int64): Int64 {
    return x + 1
}
""".toArray())

        let cfg = MapConfig()
        cfg.rootDir = tempDir
        cfg.isJson = true
        cfg.showCycles = true
        cfg.showHotspots = true
        cfg.noTests = true

        let report = buildMapReport(cfg).getOrThrow()
        @Assert(report.packages.size, 2)
        @Assert(report.totalFiles, 2)
        @Assert(report.files.size, 2)
        @Assert(report.files[0].imports[0], "mod_b.beta.fromBeta")
        @Assert(report.edges.size, 2)
        @Assert(report.cycles.size, 1)
        @Assert(String.join(report.cycles[0].toArray(), delimiter: ","), "mod_a.alpha,mod_b.beta")
        @Assert(report.largestSymbols[0].name, "bigHub")
        @Assert(report.complexSymbols[0].name, "bigHub")

        // Verify JSON is strictly valid and parses cleanly.
        let jsonStr = renderMapJson(report)
        let parsed = JsonValue.fromStr(jsonStr).asObject()
        @Assert(parsed.get("summary").getOrThrow().asObject().get("cycles").getOrThrow().asInt().getValue(), 1)
        @Assert(parsed.get("cycles").getOrThrow().asArray().size(), 1)
        @Assert(parsed.get("symbols").getOrThrow().asArray().size(), 2)

        // Verify compact text output contains cycles & hotspots sections.
        let textStr = renderMapText(report, cfg)
        @Assert(textStr.contains("cycles:"))
        @Assert(textStr.contains("cycle: mod_a.alpha, mod_b.beta"))
        @Assert(textStr.contains("hotspots.largest_symbols:"))
        @Assert(textStr.contains("bigHub"))
    } finally {
        remove(tempDir, recursive: true)
    }
}

@Test
func showFindsMemberOverloadsAndRealCalls(): Unit {
    let query = SymbolQuery("lib.Box.read", true)
    let file = scanFile("src/lib.cj", "lib", """
package lib
public class Box {
    public func read<T>(value: T): T { value }
    public func read(): Int64 { 1 }
    func use(): Int64 {
        // read()
        let text = "read(10)"
        this.read<Int64>(3) + read()
    }
}
func read(): Unit {}
""", query)
    @Assert(file.symbols.size, 2)
    @Assert(query.definitions.size, 2)
    @Assert(query.definitions[0].signature, "public func read<T>(value: T): T")
    @Assert(query.callers.size, 2)
    @Assert(query.callers[0].qualified, "lib.Box.use")
    @Assert(JsonValue.fromStr(query.json()).asObject().get("definitions").getOrThrow().asArray().size(), 2)
}

@Test
func showSignatureStopsBeforeInitializer(): Unit {
    let query = SymbolQuery("value", false)
    scanFile("value.cj", "lib", "public let value: String = \"你好\"\nfunc use() { value() }", query)
    @Assert(query.definitions.size, 1)
    @Assert(query.definitions[0].signature, "public let value: String")
    @Assert(query.callers.isEmpty())
}

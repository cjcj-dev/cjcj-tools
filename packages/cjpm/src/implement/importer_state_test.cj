package cjpm.implement

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*
import cjpm.config.*

@Test
func missingDependencyDiagnosticPreservesImporterOrder(): Unit {
    let model = DepModel(GlobalConfig())
    let importers = ArrayList<String>(["consumer.z", "consumer.a"])
    model.edges["absent.shared"] = importers
    @Expect(!lackPackageCheck(model))
    @Expect(importers.toArray(), ["consumer.z", "consumer.a"])
}

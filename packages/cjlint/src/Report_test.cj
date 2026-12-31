package cjlint

import cjcj::basic.Position
import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*

@Test
func normalizationPreservesTiesAndDeduplicatesOnlyLocatedFindings(): Unit {
    let point = Position(1, 3, 5)
    let kind = "G_VAR_03_global_variable_declaration_information"
    let a = Finding("a.cj", point, point, kind, ["a"])
    let b = Finding("a.cj", point, point, kind, ["b"])
    let duplicate = Finding("a.cj", point, point + 1, kind, ["a"])
    let other = Finding("b.cj", point, point, kind, ["a"])
    let zeroA = Finding("a.cj", Position(), Position(), kind, ["a"])
    let zeroB = Finding("b.cj", Position(), Position(), kind, ["b"])

    let input = ArrayList<Finding>([other, zeroB, b, a, zeroA, duplicate, zeroA])
    let expected = ArrayList<Finding>([zeroB, zeroA, zeroA, b, a, other])
    let once = normalizeFindings(input)
    @Expect(renderReport(once, "json"), renderReport(expected, "json"))
    @Expect(renderReport(normalizeFindings(once), "json"), renderReport(once, "json"))

    let report = normalizeFindings(input, fromEmissionOrder: true)
    let reference = ArrayList<Finding>([zeroA, zeroA, zeroB, a, b, other])
    @Expect(renderReport(report, "json"), renderReport(reference, "json"))
    @Expect(renderReport(normalizeFindings(report), "json"), renderReport(report, "json"))
}

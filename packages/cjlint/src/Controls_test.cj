package cjlint

import std.unittest.*
import std.unittest.testmacro.*

@Test
func ignoreMarkerRequiresBothBoundaries(): Unit {
    let controls = DiagnosticControls(".")
    for (prefix in ["no", "_", "1", "字"]) {
        @Expect(controls.directives("// " + prefix + "cjlint-ignore !G.FUN.02").isEmpty())
    }
    @Expect(controls.directives("// cjlint-ignorefoo !G.FUN.02").isEmpty())
    for (prefix in ["//", "/*", "/**", "// reason: ", "// nocjlint-ignore "]) {
        let found = controls.directives(prefix + "cjlint-ignore !G.FUN.02 */")
        @Assert(found.size, 1)
        @Expect(found[0].rules.contains("G.FUN.02"))
    }
}

@Test
func ignoreMarkersUseTheirPhysicalLinesWithinBlockComments(): Unit {
    let controls = DiagnosticControls(".")
    let markers = controls.directives("\n\n\n/*\r\n * cjlint-ignore !G.FUN.02\r\n * cjlint-ignore !G.DCL.02 */")
    @Expect(markers[0].line, 5)
    @Assert(markers.size, 2)
    @Expect(markers[1].line, 6)
    @Expect(!markers[0].rules.contains("G.DCL.02"))
    let regions = controls.directives("/*\n cjlint-ignore -start !G.FUN.02\n\n cjlint-ignore -end */")
    @Assert(regions.size, 1)
    @Expect(regions[0].line, 2)
    @Expect(regions[0].end, 4)
}

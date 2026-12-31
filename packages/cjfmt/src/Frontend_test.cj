package cjfmt

import std.unittest.*
import std.unittest.testmacro.*

@Test
func wrappedCallKeepsFirstArgumentBesideOpener(): Unit {
    let options = Options()
    options.lineLength = 16
    options.indentWidth = 4
    let input = "main() {\n    f(x, abcdefgh)\n}\n"
    let once = formatBytes("input.cj", input.toArray(), options, Arguments())
    @Expect(String.fromUtf8(once), "main() {\n    f(x,\n        abcdefgh\n    )\n}\n")
    let twice = formatBytes("input.cj", once, options, Arguments())
    @Expect(String.fromUtf8(twice), String.fromUtf8(once))
}

@Test
func commentKindSurvivesWhitespaceNormalization(): Unit {
    @Expect(commentKey("/* *a */") != commentKey("/**a*/"))
    @Expect(commentKey("/** a */"), commentKey("/**a*/"))
    @Expect(commentKey("/* a */"), commentKey("/*a*/"))
}

@Test
func commentsStayBetweenTheSameTokens(): Unit {
    let original = Syntax("input.cj", "/* note */ let x = 1\n")
    let moved = Syntax("input.cj", "let /* note */ x = 1\n")
    @Assert(original.valid && moved.valid)
    @Expect(!original.sameProgram(moved))
    @Expect(original.sameProgram(Syntax("input.cj", "/*note*/\nlet x=1\n")))
}

@Test
func multilineDirectiveKeepsCodeOnItsMarkerLine(): Unit {
    let original = Syntax("input.cj", "/*\n * cjlint-ignore !G.DCL.02 */ let x = 1\n")
    let detached = Syntax("input.cj", "/*\n * cjlint-ignore !G.DCL.02 */\nlet x = 1\n")
    @Assert(original.valid && detached.valid)
    @Expect(!original.sameProgram(detached))
}

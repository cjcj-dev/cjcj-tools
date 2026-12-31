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

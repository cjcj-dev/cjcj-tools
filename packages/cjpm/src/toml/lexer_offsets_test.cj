package cjpm.toml

import std.unittest.*
import std.unittest.testmacro.*

private func compareErrorOffsets(text: String): Unit {
    let plain = Lexer(text.toArray())
    let bom = Lexer(("\u{FEFF}" + text).toArray(), 3)
    while (true) {
        let a = plain.nextItem()
        let b = bom.nextItem()
        @Expect(a.typ == b.typ)
        @Expect(a.pos.line, b.pos.line)
        @Expect(a.pos.start, b.pos.start)
        @Expect(a.pos.len, b.pos.len)
        if (a.typ == ITEMTYPE.ERROR) { return }
        @Assert(a.typ != ITEMTYPE.EOF)
    }
}

@Test
func utf8BomPreservesKeyAndErrorOffsets(): Unit {
    let plain = parse("label = \"é\"\nvalue = 7\n")
    let bom = parse(("\u{FEFF}label = \"é\"\nvalue = 7\n").toArray())
    @Expect(bom.lex.contentOffset, 3)
    @Expect(plain.lex.contentOffset, 0)
    for ((key, info) in plain.keyInfo) {
        let other = bom.keyInfo[key]
        @Expect(info.pos.line, other.pos.line)
        @Expect(info.pos.start, other.pos.start)
        @Expect(info.pos.len, other.pos.len)
    }
    compareErrorOffsets("label = \"é\"\nprobe = @\n")
    compareErrorOffsets("label = { value = 1\n}\n")
    compareErrorOffsets("label = \"bad\n")
}

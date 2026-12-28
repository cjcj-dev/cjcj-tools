macro package asmmacro
import std.ast.*
public macro WithAsm(input: Tokens): Tokens {
    quote(
        globalAsm("cjhead_expanded_marker:", "ret")
        public func generated(text!: String = "a \"quoted\" value"): String { text }
        $input
    )
}

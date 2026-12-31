package cjlint

import std.unittest.*
import std.unittest.testmacro.*

@Test
func taintArgumentOrdinals(): Unit {
    for ((position, expected) in [(1, "1st"), (2, "2nd"), (3, "3rd"), (4, "4th"),
        (11, "11th"), (12, "12th"), (13, "13th"), (21, "21st"), (22, "22nd"), (23, "23rd"),
        (111, "111th"), (112, "112th"), (113, "113th")]) {
        @Assert(argumentOrdinal(position), expected)
    }
}

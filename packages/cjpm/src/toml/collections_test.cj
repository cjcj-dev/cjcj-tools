package cjpm.toml

import std.unittest.*
import std.unittest.testmacro.*

@Test
func orderedViewsSnapshotUpdatedEntries(): Unit {
    let map = LinkedHashMap<String, Int64>()
    @Assert(map.toString(), "[]")
    map["b"] = 1
    map["a"] = 2
    map["b"] = 3
    @Assert(map.toString(), "[(b, 3), (a, 2)]")
    let keys = map.keys()
    let values = map.values()
    map.remove("b")
    @Assert(keys.iterator().next(), Some("b"))
    @Assert(values.iterator().next(), Some(3))
    @Assert(map.toString(), "[(a, 2)]")
}

@Test
func indexedWritesPreserveInsertionOrder(): Unit {
    let map = LinkedHashMap<String, Int64>()
    map["x"] = 7
    @Assert(map.contains("x"))
    @Assert(!map.isEmpty())
    @Assert(map.size, 1)
    map.add("y", 8)
    map["x"] = 9
    @Assert(map.size, 2)
    let iter = map.iterator()
    let (key, value) = iter.next().getOrThrow()
    @Assert(key, "x")
    @Assert(value, 9)
    @Assert(iter.next().getOrThrow()[0], "y")
    @Assert(iter.next().isNone())
    map.remove("x")
    @Assert(map.size, 1)
    @Assert(map.iterator().next().getOrThrow()[0], "y")
}

@Test
func stripLeftRemovesOnlyLeadingMembersOfTheSet(): Unit {
    @Assert(" abc".stripLeft(" "), "abc")
    @Assert(" \t \r中文 a ".stripLeft(" \t\r"), "中文 a ")
    @Assert(" \t  ".stripLeft(" \t"), "")
    @Assert("abc".stripLeft(" "), "abc")
    @Assert(" abc".stripLeft(""), " abc")
    @Assert("".stripLeft(" "), "")
}

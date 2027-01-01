// Build with the cjprof sources except main.cj. Pass an empty work directory.
package cjprof

import std.collection.*
import std.fs.File

func check(ok: Bool, label: String): Unit {
    if (!ok) { throw Exception(label) }
    println("PASS " + label)
}

func writeProfile(path: String, count: Int64, root: UInt64): Unit {
    let out = BinaryWriter()
    out.raw("CANGJIE PROFILE 1.0.2".toArray()); out.big(0, 1); out.big(8, 4); out.big(0, 8)
    let name = "pkg::Owner:Item"
    out.big(1, 1); out.big(UInt64(name.size+4), 4); out.big(1, 4); out.raw(name.toArray())
    out.big(2, 1); out.big(1, 4); out.big(1, 4); out.big(104, 4)
    let heap = BinaryWriter()
    heap.big(1, 1); heap.big(root, 8)
    for (frame in 0..2) {
        heap.big(2, 1); heap.big(3, 8); heap.big(7, 4); heap.big(UInt64(frame), 4)
    }
    for (i in 1..(count+1)) {
        heap.big(if (i == 2) { 37 } else { 33 }, 1)
        heap.big(UInt64(i), 8); heap.big(1, 4); heap.big(0, 4)
    }
    out.big(12, 1); out.big(UInt64(heap.bytes.size), 8); out.raw(heap.bytes.toArray())
    File.writeTo(path, out.bytes.toArray())
}

main(args: Array<String>) {
    let store = SnapshotStore()
    let paths = ArrayList<String>([args[0]+"/more.data", args[0]+"/few.data", args[0]+"/changed.data"])
    writeProfile(paths[0], 4, 1)
    writeProfile(paths[1], 3, 1)
    writeProfile(paths[2], 4, 4)
    check(store.load(paths), "three profiles")
    let more = store.snapshotId(paths[0]); let few = store.snapshotId(paths[1])
    let snapshot = store.snapshots[more]
    let diff = store.compare(more, few)[0]
    check(diff.className == "pkg::Owner::Item", "normalize namespace separators once")
    check(diff.addedCount == 1 && diff.addedSize == 104 && diff.removedCount == 0, "only unmatched instances")
    let first = store.constructorDiff(more, few, diff.id, 0, 1)
    let next = store.constructorDiff(more, few, diff.id, 1, 1)
    check(first.children.size == 1 && first.children[0].id == 4 && first.childAddedStates[0], "first diff page")
    check(next.children.isEmpty() && next.childrenCount == 1 && next.addedSize == 104, "empty diff page retains totals")
    let globals = HashSet<Int64>([1])
    let root = snapshot.roots(globals)[0]
    check(root.childrenCount == 1 && root.shallowSize == 104 && root.retainedSize == 104, "selected roots only")
    check(root.shallowSizePercent == 25.0 && root.totalInstanceCountPercent == 25.0, "root percentages")
    check(store.rootDiff(more, few, globals).isEmpty(), "unchanged roots")
    let moved = store.rootDiff(more, store.snapshotId(paths[2]), globals)[0]
    check(moved.addedCount == 1 && moved.removedCount == 1 && moved.childrenCount == 2, "root-only change")
    check(snapshot.paths(2, 1)[0][0].distance == 1, "pinned root")
    let a = snapshot.analysis
    check(a.profile.locals.size == 2, "multiple local frames")
    let data = File.readFrom(paths[0])
    ProfileCache.save(paths[0], a, UInt64(data.size), ProfileCache.fingerprint(data))
    let restored = ProfileCache.load(paths[0]).profile.locals
    check(restored.size == 2 && restored[0][1][1] == 0 && restored[1][1][1] == 1, "cached local frames")
    // A large visible owner dominates a chain of small hidden objects.
    let p = Profile()
    for (i in 1..53) {
        let obj = HeapObject(UInt64(i))
        obj.name = "N${i}"; obj.shallow = if (i == 1) { 6000000 } else { 100 }
        obj.retained = if (i == 1) { 6005100 } else { UInt64(53-i)*100 }
        p.objects[obj.id] = obj
    }
    let chain = Analysis(p, cached: true)
    chain.idom = Array<Int64>(53, { i => max(0, i-1) })
    let view = HttpView(chain)
    let cut = view.types[1+51]
    check(view.cutoffCount == 51 && cut.depth == 1 && cut.objects.size == 51, "nested cutoff count")
    check(cut.retained == 5100 && cut.shallow == 5100, "cutoff retains descendants once")

    let spanning = Profile()
    let left = HeapObject(1); left.shallow = 60000; left.category = 0
    let right = HeapObject(60001); right.shallow = 71072; right.category = 5
    spanning.objects[left.id] = left; spanning.objects[right.id] = right
    let split = Analysis(spanning, cached: true)
    split.idom = [0, 0, 0]
    let distribution = HttpView(split).distribution()
    check(distribution.contains("\"type\":\"INSTANCE_OBJECT\",\"start_address\":\"0x1\",\"end_address\":\"0x10001\""),
        "first bucket counts only the overlapping prefix")
    check(distribution.contains("\"type\":\"LARGE_OBJECT\",\"start_address\":\"0x10001\",\"end_address\":\"0x20001\""),
        "large object occupies the entire second bucket")

    // Non-ASCII short options are diagnosed as whole text, including inside a cluster.
    for ((option, rejected) in [("-é", "-é"), ("-hé", "-é")]) {
        var message = ""
        try {
            parseCli(["heap", option], [CliSpec("help", "h", 0)])
        } catch (e: IllegalArgumentException) {
            message = e.message
        }
        check(message == tr("unsupported option ${rejected}", "不支持的选项 ${rejected}"), "diagnose option ${option}")
    }

    // 1. Non-NUL framing byte at header offset 21 must be rejected.
    let badHeader = BinaryWriter()
    badHeader.raw("CANGJIE PROFILE 1.0.2".toArray()); badHeader.big(1, 1); badHeader.big(4, 4); badHeader.big(0, 8)
    var rejectedBadNul = false
    try {
        Profile().parse(badHeader.bytes.toArray())
    } catch (_: IllegalArgumentException) {
        rejectedBadNul = true
    }
    check(rejectedBadNul, "reject non-NUL header byte at offset 21")

    // 2. Duplicate (period, trace) sample records accumulate additively.
    let dup = BinaryWriter()
    dup.raw("CANGJIE PROFILE 1.0.2".toArray()); dup.big(0, 1); dup.big(4, 4); dup.big(0, 8)
    dup.big(13, 1); dup.big(24, 8); dup.big(1000, 4); dup.big(2, 4)
    dup.big(1, 4); dup.big(7, 4)
    dup.big(2, 4); dup.big(7, 4)
    dup.big(13, 1); dup.big(16, 8); dup.big(1000, 4); dup.big(1, 4)
    dup.big(4, 4); dup.big(7, 4)
    let dupProfile = Profile()
    dupProfile.parse(dup.bytes.toArray())
    check(dupProfile.samples[1000][7] == 7, "accumulate duplicate period/trace sample counts")

    // 3. ProfileWriter saturates counts >= 2^32 to UInt32.Max instead of truncating to 0.
    let writer = ProfileWriter()
    writer.sample(["leaf", "root"])
    writer.counts[0] = 0x1_0000_0000u64
    let satPath = args[0] + "/saturated.data"
    writer.write(satPath, 1000)
    let satProfile = Profile.load(satPath)
    check(satProfile.samples[1000][1] == UInt64(UInt32.Max), "saturate 4-byte wire sample count")

    // 4. percent() avoids UInt64 overflow on large inputs and preserves exact rounding.
    let limit = UInt64.Max / 10000
    check(percent(limit, limit) == "100.00", "percent no overflow at limit")
    check(percent(UInt64.Max, UInt64.Max) == "100.00", "percent no overflow at UInt64.Max")
    check(percent(UInt64.Max - 1, UInt64.Max) == "100.00", "percent no overflow near UInt64.Max")
    check(percent(1, 3) == "33.33", "percent exact round down")
    check(percent(2, 3) == "66.67", "percent exact round up")
    check(percent(0, 0) == "0.00", "percent zero total")

    let stub = Array<UInt8>(64, repeat: 0)
    stub[0] = 127; stub[1] = 69; stub[2] = 76; stub[3] = 70
    stub[4] = 2; stub[5] = 1; stub[58] = 64
    let elfPath = args[0] + "/stub.elf"
    File.writeTo(elfPath, stub)
    let image = ElfImage(elfPath)
    image.symbols.add(ElfSymbol(100, 50, "outer"))
    image.symbols.add(ElfSymbol(110, 5, "inner"))
    check(image.symbol(110) == "inner", "most specific live symbol")
    check(image.symbol(115) == "outer" && image.symbol(120) == "outer", "enclosing symbol after nested end")
    check(image.symbol(150).isEmpty(), "half-open symbol interval")

    let resolver = SymbolResolver()
    resolver.maps.add(ProcessMap(10, 20, 10, "/A", None))
    check(resolver.resolve(12) == "[A+0x2]", "initial mapping")
    resolver.maps.clear()
    resolver.maps.add(ProcessMap(10, 20, 10, "/B", None))
    check(resolver.resolve(12) == "[B+0x2]", "same address after replacement")

    // Test these separately: counting the recursive frame twice can mask a missing singleton.
    for (names in [["F", "F"], ["F"]]) {
        let isolated = ProfileWriter()
        isolated.sample(names)
        let path = args[0] + "/depth-${names.size}.data"
        isolated.write(path, 1000)
        let flat = SampleReport(Profile.load(path))
        let f = flat.flatCounts()["F"]
        check(percent(f.children, flat.total) == "100.00" && percent(f.self, flat.total) == "100.00",
            "one sample at depth ${names.size} counts once for both inclusive and self")
    }

    let samples = ProfileWriter()
    samples.sample(["loop", "loop"])
    samples.sample(["loop"])
    samples.sample(["loop", "caller"])
    let samplePath = args[0] + "/recursive.data"
    samples.write(samplePath, 1000)
    let profile = Profile.load(samplePath)
    let report = SampleReport(profile)
    let counts = report.flatCounts()
    check(counts["loop"].children == 3 && counts["loop"].self == 3, "inclusive recursion and singleton leaves")
    check(counts["caller"].children == 1 && counts["caller"].self == 0, "caller only")
    var recursive = false
    for (stack in report.stacks) {
        if (stack.names.size == 2 && stack.names[1] == "loop") { recursive = true }
    }
    check(recursive, "preserve recursion in stack views")
    profile.frames[1] = StackFrame(99, 0, 0)
    check(SampleReport(profile).flatCounts().contains("[unknown #99]"), "retain missing symbol identity")
    check(profile.text(0).isEmpty(), "optional source file remains absent")
}

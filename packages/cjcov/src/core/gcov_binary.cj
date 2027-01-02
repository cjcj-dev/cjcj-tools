// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjcov.core

import std.binary.*
import std.collection.*
import std.fs.*

// The compiler emits little-endian B11* notes and counters. Record and string
// lengths are in 32-bit words. Keep every read within its enclosing record.
private class GcovReader {
    let bytes: Array<Byte>
    var pos = 0

    init(bytes: Array<Byte>) { this.bytes = bytes }

    func take(size: Int64): Array<Byte> {
        if (size > bytes.size - pos) { throw Exception("Truncated coverage record") }
        pos += size
        bytes[pos - size..pos]
    }

    func word(): Int64 { Int64(UInt32.readLittleEndian(take(4))) }

    func text(): String {
        let data = take(4 * word())
        if (data.isEmpty()) { return "" }
        let end = data.indexOf(0u8) ?? throw Exception("Unterminated coverage string")
        String.fromUtf8(data[..end])
    }

    func header(magic: Int64): Int64 {
        if (word() != magic || word() != 0x4231312a) { throw Exception("Unsupported coverage format") }
        word()
    }

    func nextRecord(): ?(Int64, GcovReader) {
        // B11* notes and counters both end with a zero tag and a zero length.
        let tag = word()
        let length = word()
        if (tag == 0) {
            if (length != 0 || pos != bytes.size) {
                throw Exception("Unexpected data after coverage records")
            }
            return None
        }
        (tag, GcovReader(take(4 * length)))
    }
}

private class Arc {
    let src: Int64
    let dst: Int64
    var hits: Int64

    init(src: Int64, dst: Int64, hits: Int64) {
        this.src = src
        this.dst = dst
        this.hits = hits
    }
}

private class Block {
    let outgoing = ArrayList<Arc>()
    let tree = ArrayList<Arc>()
    let lines = ArrayList<(String, Int64)>()
    var balance = 0
    var unknown = 0
}

class SourceCounts {
    let hits = HashMap<Int64, Int64>()
    let branches = HashMap<Int64, ArrayList<Int64>>()

    func rows(path: String, source: Array<String>, showBranches: Bool): Array<String> {
        let rows = ArrayList<String>(["-:0:Source:${path}"])
        for (i in 0..source.size) {
            let line = i + 1
            let count = if (let Some(n) <- hits.get(line)) {
                if (n == 0) { "#####" } else { n.toString() }
            } else { "-" }
            rows.add("${count}:${line}:${source[i]}")
            if (showBranches && branches.contains(line)) {
                for ((id, taken) in branches[line].enumerate()) { rows.add("branch ${id} taken ${taken}") }
            }
        }
        rows.toArray()
    }
}

private class FunctionGraph {
    let checksum: (Int64, Int64)
    var blocks = Array<Block>()
    let measured = ArrayList<Arc>()
    var hasCounters = false

    init(checksum: (Int64, Int64)) { this.checksum = checksum }

    func block(id: Int64): Block {
        if (id >= blocks.size) { throw Exception("Invalid coverage block") }
        blocks[id]
    }

    func addArc(src: Int64, dst: Int64, onTree: Bool): Unit {
        let from = block(src)
        let to = block(dst)
        let arc = Arc(src, dst, if (onTree) { -1 } else { 0 })
        from.outgoing.add(arc)
        if (onTree) {
            from.tree.add(arc)
            to.tree.add(arc)
            from.unknown++
            to.unknown++
        } else {
            measured.add(arc)
        }
    }

    func readLines(record: GcovReader): Unit {
        let target = block(record.word())
        var file = ""
        while (true) {
            let line = record.word()
            if (line == 0) {
                file = record.text()
                if (file.isEmpty()) { break }
            } else {
                if (file.isEmpty()) { throw Exception("Missing coverage source") }
                target.lines.add((file, line))
            }
        }
    }

    func counters(record: GcovReader): Unit {
        if (hasCounters || record.bytes.size != measured.size * 8) { throw Exception("Invalid counter count") }
        hasCounters = true
        for (arc in measured) {
            arc.hits = Int64.readLittleEndian(record.take(8))
            if (arc.hits < 0) { throw Exception("Invalid arc count") }
            blocks[arc.src].balance -= arc.hits
            blocks[arc.dst].balance += arc.hits
        }
    }

    // Only non-tree edges have counters. Close the function from exit to entry,
    // then recover each remaining edge at a leaf by conservation of flow.
    func solve(): Unit {
        addArc(1, 0, true)
        let pending = ArrayList<Int64>()
        for (i in 0..blocks.size) {
            if (blocks[i].unknown == 1) { pending.add(i) }
        }
        while (!pending.isEmpty()) {
            let i = pending.remove(at: pending.size - 1)
            let leaf = blocks[i]
            for (arc in leaf.tree) {
                if (arc.hits >= 0) { continue }
                arc.hits = if (arc.src == i) { leaf.balance } else { -leaf.balance }
                if (arc.hits < 0) { throw Exception("Inconsistent arc counts") }
                blocks[arc.src].balance -= arc.hits
                blocks[arc.dst].balance += arc.hits
                for (id in [arc.src, arc.dst]) {
                    blocks[id].unknown--
                    if (blocks[id].unknown == 1) { pending.add(id) }
                }
            }
        }
        for (b in blocks) {
            if (b.unknown != 0 || b.balance != 0) { throw Exception("Incomplete coverage graph") }
        }
    }

    // A visit can span several blocks on one line. Count flow leaving that
    // line and loop back edges within it, not every intermediate block.
    private func lineHits(ids: ArrayList<Int64>): Int64 {
        let next = HashMap<Int64, Int64>()
        for (id in ids) { next[id] = -1 }
        let stack = ArrayList<Int64>()
        var hits = 0
        for (id in ids where next[id] == -1) {
            stack.add(id)
            next[id] = 0
            while (!stack.isEmpty()) {
                let src = stack[stack.size - 1]
                let arcs = blocks[src].outgoing
                let i = next[src]
                if (i == arcs.size) {
                    next[src] = -2
                    stack.remove(at: stack.size - 1)
                    continue
                }
                next[src] = i + 1
                let arc = arcs[i]
                if (arc.hits == 0) { continue }
                let state = next.get(arc.dst) ?? 0
                if (state == -1) {
                    next[arc.dst] = 0
                    stack.add(arc.dst)
                } else if (state >= 0) {
                    hits = saturatingAdd(hits, arc.hits)
                }
            }
        }
        hits
    }

    func collect(sources: HashMap<String, SourceCounts>): Unit {
        solve()
        let locations = HashMap<String, HashMap<Int64, ArrayList<Int64>>>()
        for ((id, b) in blocks.enumerate()) {
            for ((file, line) in b.lines) {
                if (!sources.contains(file)) { sources[file] = SourceCounts() }
                if (!locations.contains(file)) { locations[file] = HashMap<Int64, ArrayList<Int64>>() }
                let lines = locations[file]
                if (!lines.contains(line)) { lines[line] = ArrayList<Int64>() }
                lines[line].add(id)
            }
            if (b.outgoing.size > 1 && !b.lines.isEmpty()) {
                let (file, line) = b.lines[b.lines.size - 1]
                let branches = sources[file].branches
                if (!branches.contains(line)) { branches[line] = ArrayList<Int64>() }
                for (arc in b.outgoing) { branches[line].add(arc.hits) }
            }
        }
        for ((file, lines) in locations) {
            let counts = sources[file].hits
            for ((line, ids) in lines) { counts[line] = saturatingAdd(counts.get(line) ?? 0, lineHits(ids)) }
        }
    }
}

func decodeCoverage(path: String): HashMap<String, SourceCounts> {
    let notes = GcovReader(File.readFrom(path))
    let stamp = notes.header(0x67636e6f)
    notes.text() // compilation directory
    notes.word() // unexecuted blocks flag
    let functions = HashMap<Int64, FunctionGraph>()
    let ordered = ArrayList<FunctionGraph>()
    var remainingBlocks = notes.bytes.size / 4
    var current: ?FunctionGraph = None
    while (let Some((tag, record)) <- notes.nextRecord()) {
        if (tag == 0x01000000) {
            let id = record.word()
            if (functions.contains(id)) { throw Exception("Duplicate coverage function") }
            let graph = FunctionGraph((record.word(), record.word()))
            functions[id] = graph
            ordered.add(graph)
            current = graph
        } else {
            let graph = current ?? throw Exception("Missing coverage function")
            match (tag) {
                case 0x01410000 =>
                    let count = record.word()
                    if (count < 2 || count > remainingBlocks || !graph.blocks.isEmpty()) {
                        throw Exception("Invalid block count")
                    }
                    remainingBlocks -= count
                    graph.blocks = Array<Block>(count, { _ => Block() })
                case 0x01430000 =>
                    let src = record.word()
                    while (record.pos < record.bytes.size) {
                        let dst = record.word()
                        graph.addArc(src, dst, (record.word() & 1) != 0)
                    }
                case 0x01450000 => graph.readLines(record)
                case _ => throw Exception("Unexpected coverage record ${tag}")
            }
        }
    }
    let dataPath = path.removeSuffix(".gcno") + ".gcda"
    let sources = HashMap<String, SourceCounts>()
    if (exists(dataPath)) {
        let data = GcovReader(File.readFrom(dataPath))
        if (data.header(0x67636461) != stamp) { throw Exception("Coverage stamp mismatch") }
        current = None
        while (let Some((tag, record)) <- data.nextRecord()) {
            if (tag == 0x01000000) {
                let graph = functions.get(record.word()) ?? throw Exception("Unknown coverage function")
                if (graph.checksum != (record.word(), record.word())) { throw Exception("Coverage checksum mismatch") }
                current = graph
            } else if (tag == 0x01a10000) {
                let graph = current ?? throw Exception("Missing counter function")
                graph.counters(record)
            }
        }
        for (graph in ordered) {
            if (!graph.hasCounters) { throw Exception("Missing coverage counters") }
        }
    }
    for (graph in ordered) { graph.collect(sources) }
    sources
}

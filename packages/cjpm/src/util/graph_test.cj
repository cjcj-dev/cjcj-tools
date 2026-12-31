// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.util

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*

@Test
func traverseReverseVisitsEachVertexOnceOnDeepDiamondDag(): Unit {
    let builder = DAG<String, Int64>.builder()
    builder.add("leaf", data: 0)
    var prevLeft = "leaf"
    var prevRight = "leaf"
    let layers = 30
    for (i in 0..layers) {
        let left = "L${i}"
        let right = "R${i}"
        let incoming = if (i == 0) { ["leaf"] } else { [prevLeft, prevRight] }
        builder.add(left, incoming: incoming, data: i * 2 + 1)
        builder.add(right, incoming: incoming, data: i * 2 + 2)
        prevLeft = left
        prevRight = right
    }
    builder.add("root", incoming: [prevLeft, prevRight], data: layers * 2 + 1)
    let dag = builder.finish()

    let visits = ArrayList<String>()
    dag.traverseReverse("root") { id => visits.add(id) }

    let expectedCount = layers * 2 + 2
    @Assert(visits.size, expectedCount)
    @Assert(HashSet<String>(visits).size, expectedCount)

    let closure = dag.incomingClosure(["root", prevLeft, prevRight])
    @Assert(closure.toposort.size, expectedCount)
}

@Test
func filterGraphRecomputesNewlyExposedRoots(): Unit {
    let builder = DAG<String, Int64>.builder()
    builder.add("A", data: 1)
    builder.add("B", incoming: ["A"], data: 2)
    builder.add("C", incoming: ["B"], data: 3)
    builder.add("D", incoming: ["A"], data: 4)
    let dag = builder.finish()

    // Filtering out original root A exposes B and D as zero-indegree roots.
    let sub = dag.filterGraph { id, _ => id != "A" }
    let subRoots = HashSet<String>(sub.roots)
    @Assert(subRoots.size, 2)
    @Assert(subRoots.contains("B"))
    @Assert(subRoots.contains("D"))
    @Assert(!subRoots.contains("C"))
}

@Test
func invalidPredecessorsLeaveBuilderUnchanged(): Unit {
    for (incoming in [["B"], ["A", "unknown"]]) {
        let builder = DAG<String, Int64>.builder()
        builder.add("A")
        var rejected = false
        try { builder.add("B", incoming: incoming) } catch (_: IllegalArgumentException) { rejected = true }
        @Expect(rejected)
        @Expect(builder.finish().outcoming("A").isEmpty())
        @Expect(builder.finish().toposort.size, 1)
        builder.add("B", incoming: ["A"])
        @Expect(builder.finish().incoming("B")[0], "A")
    }
}

@Test
func filterGraphKeepsDatalessVerticesAndTheirEdges(): Unit {
    let builder = DAG<String, Int64>.builder()
    builder.add("A")
    builder.add("B", incoming: ["A"], data: 2)
    let dag = builder.finish().incomingClosure(["B"])
    @Expect(dag.roots[0], "A")
    @Expect(dag.incoming("B")[0], "A")
    @Expect(!dag.data.contains("A"))
    @Expect(dag.data["B"], 2)
    let withData = dag.filterGraph { _, value => value.isSome() }
    @Expect(withData.roots[0], "B")
    @Expect(withData.toposort.size, 1)
}

@Test
func filterVerticesCanBridgeADatalessVertex(): Unit {
    let builder = DAG<String, Int64>.builder()
    builder.add("A")
    builder.add("B", incoming: ["A"])
    builder.add("C", incoming: ["B"], data: 3)
    let dag = builder.finish().filterVertices { id, value => id == "A" || value.isSome() }
    @Expect(dag.toposort.size, 2)
    @Expect(dag.incoming("C")[0], "A")
    @Expect(!dag.data.contains("A"))
}

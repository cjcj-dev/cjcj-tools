// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjcov.core

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*

@Test
func shortBranchLineReturnsFalseWithoutIndexOutOfBounds(): Unit {
    let branches = HashMap<Int64, HashMap<Int64, Int64>>()
    @Assert(!processGcovBranch(1, "branch 0 taken", branches))
    @Assert(!processGcovBranch(1, "branch", branches))
    @Assert(!processGcovBranch(1, "branch bad taken 1", branches))
    @Assert(!processGcovBranch(0, "branch 0 taken 1", branches))
    @Assert(!processGcovBranch(-1, "branch 0 taken 1", branches))
    @Assert(branches.isEmpty())
}

@Test
func repeatedBranchCountsAccumulateAndNeverLoseHit(): Unit {
    let (ok, data) = processGcovBody([
        "-:    0:Source:demo.cj",
        "1:    1:if (cond) {}",
        "branch  0 taken 1",
        "branch  0 taken 0",
        "branch  1 taken 2",
        "branch  1 taken 3",
        "branch  2 never executed"
    ])
    @Assert(ok)
    @Assert(data.branches.contains(1))
    @Assert(data.branches[1][0], 1)
    @Assert(data.branches[1][1], 5)
    @Assert(data.branches[1][2], 0)
}

@Test
func leadingBranchAndOutOfRangeRowsAreNotCounted(): Unit {
    let (ok, data) = processGcovBody([
        "-:    0:Source:demo.cj",
        "-:    0:Graph:demo.gcno",
        "branch  0 taken 2",
        "1:    2:let x = 1",
        "branch  0 taken 1",
        "1:    5:let outOfRange = 2",
        "branch  0 taken 3"
    ], maxLine: 3)
    @Assert(ok)
    @Assert(!data.branches.contains(-1))
    @Assert(!data.branches.contains(0))
    @Assert(!data.branches.contains(5))
    @Assert(data.branches.contains(2))
    @Assert(data.branches[2][0], 1)
    @Assert(data.covered.contains(2))
    @Assert(!data.covered.contains(5))
    @Assert(!data.noncode.contains(0))
}

@Test
func zeroExecutionCountIsUncoveredNotCovered(): Unit {
    let (ok, data) = processGcovBody([
        "-:    0:Source:demo.cj",
        "0:    1:let x = 1",
        "1:    2:let y = 2"
    ])
    @Assert(ok)
    @Assert(!data.covered.contains(1))
    @Assert(data.uncovered.contains(1))
    @Assert(data.covered.contains(2))
}

@Test
func mergeBranchDataSaturatesOnInt64Overflow(): Unit {
    let d1 = HashMap<Int64, Int64>([(0, Int64.Max), (1, 10)])
    let d2 = HashMap<Int64, Int64>([(0, 1), (1, 5)])
    let merged = mergeBranchData(d1, d2)
    @Assert(merged[0], Int64.Max)
    @Assert(merged[1], 15)

    let branches = HashMap<Int64, HashMap<Int64, Int64>>()
    @Assert(processGcovBranch(1, "branch 0 taken 9223372036854775807", branches))
    @Assert(processGcovBranch(1, "branch 0 taken 5", branches))
    @Assert(branches[1][0], Int64.Max)
}

@Test
func branchTokensMustBeValidEvenAfterSaturation(): Unit {
    let branches = HashMap<Int64, HashMap<Int64, Int64>>()
    for (line in ["branch -1 taken 1", "branch 1 taken bad", "branch 2 taken -1",
        "branch 3 taken 18446744073709551616x", "branch 4 never bad"]) {
        @Assert(!processGcovBranch(1, line, branches))
    }
    @Assert(branches.isEmpty())
    @Assert(processGcovBranch(1, "branch 0 taken 9223372036854775808", branches))
    @Assert(processGcovBranch(1, "branch 1 taken 18446744073709551616", branches))
    @Assert(branches[1][0], Int64.Max)
    @Assert(branches[1][1], Int64.Max)
}

@Test
func onlyCodeAnnotationsExcludeSourceRows(): Unit {
    let (ok, data) = processGcovBody([
        "-:0:Source:demo.cj",
        "1:1:println(\"@Test\")",
        "#####:2:work() // @Test",
        "-:3:/* outer /* inner */",
        "1:4:@Test */ work()",
        "1:5:let s = \"\"\"",
        "1:6:@Test",
        "1:7:\"\"\"",
        "1:8:  @TestCase"
    ])
    @Assert(ok)
    @Assert(data.covered.contains(1))
    @Assert(data.uncovered.contains(2))
    @Assert(data.covered.contains(4))
    @Assert(data.covered.contains(6))
    @Assert(data.noncode.contains(8))
}

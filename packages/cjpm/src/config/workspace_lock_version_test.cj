// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.config

import std.collection.*
import std.env.getTempDirectory
import std.fs.*
import std.unittest.*
import std.unittest.testmacro.*

@Test
func verifyMembersDefaultsTestMembersToBuildMembersSubset(): Unit {
    let previous = COMMON_INFO
    let scratch = Directory.createTemp(getTempDirectory())
    try {
        let modA = scratch.join("a")
        let modB = scratch.join("b")
        Directory.create(modA)
        Directory.create(modB)

        COMMON_INFO = CommonInfo()
        let members = ArrayList<String>(["a", "b"])
        let buildMembers = ArrayList<String>(["a"])
        let testMembers = ArrayList<String>()
        @Assert(verifyMembers(scratch.toString(), members, buildMembers, testMembers, true))
        @Assert(COMMON_INFO.buildMembers.size, 1)
        @Assert(COMMON_INFO.testMembers.size, 1)
        @Assert(COMMON_INFO.testMembers[0], COMMON_INFO.buildMembers[0])
    } finally {
        COMMON_INFO = previous
        remove(scratch, recursive: true)
    }
}

@Test
func requireVersionRejectsEmptyOpenZeroAndMaxBounds(): Unit {
    let emptyCases = [
        "(, 0.0.0)",
        "[0.0.0, 0.0.0)",
        "(9223372036854775807.9223372036854775807.9223372036854775807, )"
    ]
    for (spec in emptyCases) {
        var threw = false
        try {
            let _ = RequireVersion("pkg", spec)
        } catch (_: NoneValueException) {
            threw = true
        }
        @Assert(threw)
    }

    // Union with an empty open-zero interval must not match 0.0.0.
    let combined = RequireVersion("pkg", "(, 0.0.0), 1.0.0")
    @Assert(!combined.isMatchWith("0.0.0"))
    @Assert(combined.isMatchWith("1.0.0"))

    // Valid open upper bound 0.0.1 still matches 0.0.0.
    let validZero = RequireVersion("pkg", "(, 0.0.1)")
    @Assert(validZero.isMatchWith("0.0.0"))
    @Assert(!validZero.isMatchWith("0.0.1"))
}

@Test
func validateLockSourceRejectsEmptyGitUrlBeforeSelector(): Unit {
    let commit = "0123456789abcdef0123456789abcdef01234567"
    for (badSource in ["git+?branch=main#${commit}", "git+?tag=v1#${commit}", "git+?#${commit}"]) {
        let dep = DepInfo()
        dep.source = badSource
        var threw = false
        try {
            validateLockSource(dep)
        } catch (_: Exception) {
            threw = true
        }
        @Assert(threw)
    }

    // Positive control: non-empty URL with selector passes cleanly.
    let good = DepInfo()
    good.source = "git+https://example.com/repo.git?branch=main#${commit}"
    validateLockSource(good)
    @Assert(good.git, Some("https://example.com/repo.git"))
    @Assert(good.branch, Some("main"))
    @Assert(good.commitId, Some(commit))
}

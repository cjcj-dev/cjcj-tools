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
func workspaceComparesCompleteCanonicalComponents(): Unit {
    let previous = COMMON_INFO
    let scratch = Directory.createTemp(getTempDirectory())
    try {
        Directory.create(scratch.join("app").join("lib"), recursive: true)
        Directory.create(scratch.join("apple"))
        for ((names, valid) in [(["app", "apple"], true), (["app", "./app"], false),
            (["app/lib", "app"], false)]) {
            COMMON_INFO = CommonInfo()
            @Assert(verifyMembers(scratch.toString(), ArrayList<String>(names), ArrayList<String>(),
                ArrayList<String>(), true), valid)
        }
    } finally {
        COMMON_INFO = previous
        remove(scratch, recursive: true)
    }
}

@Test
func versionChecksEnforceInt64Components(): Unit {
    let path = "cjpm.toml"
    let maximum = SingleVersion.maxVersion().toString()
    @Assert(versionCheck(maximum, path))
    @Assert(cjcVersionCheck(maximum, path))
    @Assert(nameVersionCheck("org::pkg9223372036854775808-${maximum}"))
    @Assert(centralVersionCheck("pkg", "(, 1.0.0), [2.0.0, ${maximum}]", path))
    @Assert(RequireVersion("pkg", maximum).isMatchWith(maximum))

    let overflow = "9223372036854775808"
    for (version in ["${overflow}.0.0", "0.${overflow}.0", "0.0.${overflow}", "18446744073709551616.0.0"]) {
        @Expect(!versionCheck(version, path))
        @Expect(!cjcVersionCheck(version, path))
        @Expect(!nameVersionCheck("pkg-${version}"))
        @Expect(!centralVersionCheck("pkg", version, path))
        @Expect(!centralVersionCheck("pkg", "[${version}, )", path))
        @Expect(!centralVersionCheck("pkg", "1.0.0, (, ${version}]", path))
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

@Test
func singleVersionRequiresThreeUnsignedComponents(): Unit {
    var negative = false
    try { let _ = SingleVersion(0, -1, 0) } catch (_: IllegalArgumentException) { negative = true }
    @Expect(negative)
    for (text in ["-1.0.0", "1.-2.3", "1.2.-3", "1.2.3.4", "1.2.3.", "1", "1..3", "9223372036854775808.0.0"]) {
        var rejected = false
        try { let _ = SingleVersion(text) } catch (_: IllegalArgumentException) { rejected = true }
        @Expect(rejected)
    }
}

@Test
func versionRequirementsValidateEveryEndpointBeforeDecoding(): Unit {
    for (spec in ["[1.0.0,2.0.0!", "[,2.0.0]", "[1.0.0,]", "1.2.3,", "1.2.3, [1.0.0", "[1.0.0,",
        "1.2.3.4", "(-1.0.0,)", "1.2.3,,2.3.4"]) {
        var rejected = false
        try { let _ = RequireVersion("pkg", spec) } catch (_: NoneValueException) { rejected = true }
        @Expect(rejected)
    }
    let union = RequireVersion("pkg", "(, 1.0.0), [2.0.0, )")
    @Expect(union.isMatchWith("0.0.0"))
    @Expect(!union.isMatchWith("1.0.0"))
    @Expect(union.isMatchWith("2.0.0"))
}

@Test
func requirementWhitespaceMatchesManifestGrammar(): Unit {
    let spec = "\t[1.0.0,2.0.0]"
    @Assert(isValidRequirement(spec))
    @Expect(RequireVersion("pkg", spec).isMatchWith("1.5.0"))
    let union = RequireVersion("pkg", "\t1.0.0\t,\t[\t2.0.0\t,\t3.0.0\t)\t")
    @Expect(union.isMatchWith("1.0.0"))
    @Expect(union.isMatchWith("2.0.0"))
    @Expect(!union.isMatchWith("3.0.0"))
}

@Test
func failedWorkspaceMergeCanBeRetriedWithoutPartialChanges(): Unit {
    let workspace = CommonInfo()
    let target = TargetConfig()
    workspace.targetConfigMap["native"] = target
    target.releaseTargetInfo.compileOption = "-O2"
    let added = DepInfo()
    added.version = "1.0.0"
    target.releaseTargetInfo.dependencies["added"] = added
    let local = DepInfo()
    local.path = "./local"
    let remote = DepInfo()
    remote.git = "https://example.com/repo.git"
    workspace.scriptDependencies["conflict"] = local
    target.commonTargetInfo.scriptDependencies["conflict"] = remote

    for (_ in 0..2) {
        @Expect(!workspace.replaceTargetInfo(".", "native"))
        @Expect(!workspace.isReplaced)
        @Expect(workspace.dependencies.isEmpty())
        @Expect(workspace.compileOption, "")
        @Expect(target.commonTargetInfo.compileOption, "")
    }
    target.commonTargetInfo.scriptDependencies.remove("conflict")
    @Assert(workspace.replaceTargetInfo(".", "native"))
    @Expect(workspace.isReplaced)
    @Expect(workspace.dependencies.contains("added"))
    @Expect(workspace.compileOption, "-O2")
    @Expect(workspace.replaceTargetInfo(".", "native"))
    @Expect(workspace.compileOption, "-O2")
}

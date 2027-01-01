// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.config

import cjpm.util.tr
import std.collection.*
import stdx.serialization.serialization.*

const TYPE_ERR_INFO: String = "  - incompatible import type, only one of 'path' or 'git' is allowed"
const TYPE_ERR_INFO_ZH: String = "  - 导入类型不兼容，'path' 与 'git' 只能指定其一"

func replaceDependencyPaths(groups: Array<HashMap<String, DepInfo>>): Unit {
    for (deps in groups) {
        for (dep in deps.values()) {
            dep.path = dep.path.map { path => replaceEnvVars(path) }
        }
    }
}

public class DepInfo <: Serializable<DepInfo> & Equatable<DepInfo> {
    public var version: ?String = None
    public var path: ?String = None
    public var git: ?String = None
    public var commitId: ?String = None
    public var branch: ?String = None
    public var tag: ?String = None
    public var outputType: ?OutputType = None
    public var pathInWorkspace: ?String = None
    public var pathDepInGit: Bool = false
    public var isSimpleConfig: Bool = false
    public var importedPath: String = ""
    public var importedModuleName: String = ""
    // Resolved lock metadata; not part of cjpm.toml dependency declarations.
    public var source: ?String = None
    public var checksum: ?String = None
    public var dependencies: Array<String> = []

    public init() {}

    public init(path: String) {
        this.path = path
    }

    public func serialize(): DataModel {
        DataModelStruct()
            .addFieldIfSome("version", version)
            .addFieldIfSome("path", path)
            .addFieldIfSome("git", git)
            .addFieldIfSome("commitId", commitId)
            .addFieldIfSome("branch", branch)
            .addFieldIfSome("tag", tag)
            .addFieldIfSome(OUTPUT_TYPE, outputType)
    }

    public static func deserialize(dm: DataModel): DepInfo {
        let result = DepInfo()
        match (dm) {
            case data: DataModelStruct =>
                result.version = Option<String>.deserialize(data.get("version"))
                result.path = Option<String>.deserialize(data.get("path"))
                result.git = Option<String>.deserialize(data.get("git"))
                result.commitId = Option<String>.deserialize(data.get("commitId"))
                result.branch = Option<String>.deserialize(data.get("branch"))
                result.tag = Option<String>.deserialize(data.get("tag"))
                result.outputType = Option<OutputType>.deserialize(data.get(OUTPUT_TYPE))
            case str: DataModelString =>
                result.version = str.getValue()
                result.isSimpleConfig = true
            case _ => throw Exception("this data is not DataModelStruct")
        }
        return result
    }

    public func isCenterRepoDep(): Bool {
        registryVersion().isSome()
    }

    public func registryVersion(): ?String {
        if (isPathDep() || isGitDep()) { None } else { version }
    }

    public func isPathDep(): Bool {
        return this.path.isSome()
    }

    public func isGitDep(): Bool {
        return this.git.isSome()
    }

    func isSameDep(other: DepInfo): String {
        if ((let Some(left) <- path) && (let Some(right) <- other.path)) {
            if (left == right || pathInWorkspace == other.path || other.pathInWorkspace == path) {
                return ""
            }
            return "  - ${left}\n  - ${right}"
        } else if (this.isGitDep()) {
            let sameBranchSpecified = this.branch == other.branch
            let sameTagSpecified = this.tag == other.tag
            // for commitId it is ok to have one of them unspecified because it can be saved only in lock file
            let sameCommitSpecified = this.commitId.isNone() || other.commitId.isNone() ||
                this.hasSameCommit(other)
            let sameGitSpecified = checkGitUrl(this.git, other.git) && sameCommitSpecified &&
                sameBranchSpecified && sameTagSpecified
            if (!sameGitSpecified) {
                return tr("  - incompatible git dependency", "  - git 依赖不兼容")
            }
            return ""
        } else {
            if (this.version != other.version) {
                return tr("  - incompatible central repository dependency",
                    "  - 中心仓依赖不兼容")
            }
            return ""
        }
    }

    // Check if two git url is same
    func checkGitUrl(u1: ?String, u2: ?String): Bool {
        if ((let Some(v1) <- u1) && (let Some(v2) <- u2)) {
            return v1.removeSuffix(".git") == v2.removeSuffix(".git")
        }
        return false
    }

    // If dependencies a and b with the same name are compatible, a and b must satisfy:
    // 1. one of them is repository dependency, and another is local/git dependency
    // 2. both are local, git or repository dependency, and with the same content
    // Arguments: (isReplaced, errInfo)
    public func isAlternative(other: DepInfo): (Bool, String) {
        if ((let Some(left) <- outputType) && (let Some(right) <- other.outputType) && left != right) {
            return (false, tr("  - incompatible output type", "  - 输出类型不兼容"))
        }

        if (this.isPathDep()) {
            // Current dependency is a local dependency
            if (other.isPathDep()) {
                return (false, this.isSameDep(other))
            } else if (other.isGitDep()) {
                return (false, tr(TYPE_ERR_INFO, TYPE_ERR_INFO_ZH))
            } else {
                return (false, "")
            }
        } else if (this.isGitDep()) {
            // Current dependency is a git dependency
            if (other.isPathDep()) {
                return (false, tr(TYPE_ERR_INFO, TYPE_ERR_INFO_ZH))
            } else if (other.isGitDep()) {
                return (false, this.isSameDep(other))
            } else {
                return (false, "")
            }
        } else {
            // Current dependency is a repository dependency
            if (other.isPathDep() || other.isGitDep()) {
                return (true, "")
            } else {
                return (false, this.isSameDep(other))
            }
        }
    }

    public func updateWith(other: DepInfo): Unit {
        this.path = this.path.updatedWith(other.path)
        this.git = this.git.updatedWith(other.git)
        this.commitId = this.commitId.updatedWith(other.commitId)
        this.branch = this.branch.updatedWith(other.branch)
        this.tag = this.tag.updatedWith(other.tag)
        this.outputType = this.outputType.updatedWith(other.outputType)
        this.pathDepInGit = other.pathDepInGit
    }

    private func hasSameCommit(other: DepInfo): Bool {
        return this.commitId?.toAsciiLower() == other.commitId?.toAsciiLower()
    }

    public operator func ==(other: DepInfo): Bool {
        this.version == other.version && this.path == other.path && this.git == other.git &&
            this.hasSameCommit(other) && this.branch == other.branch &&
            this.tag == other.tag && this.outputType == other.outputType
    }

    public operator func !=(other: DepInfo): Bool {
        !(this == other)
    }
}

extend DataModelStruct {
    func addFieldIfSome<T>(name: String, val: ?T): DataModelStruct where T <: Serializable<T> {
        match (val) {
            case Some(f) => this.add(field(name, f))
            case None => ()
        }
        this
    }
}

extend<T> Option<T> {
    public func updatedWith(other: ?T): Option<T> {
        match (other) {
            case Some(_) => other
            case None => this
        }
    }
}

public func verifyDependencyConfig(requires: HashMap<String, DepInfo>, errLoc: String, modulePath: String): Bool {
    var checkFlag: Bool = true
    for ((name, v) in requires) {
        if (let Some(val) <- v.version && !centralVersionCheck(name, val, errLoc)) {
            checkFlag = false
        }

        let checkList: Array<((String, String) -> Bool, ?String)> = [(safeCheck, v.commitId), (dependenciesNameCheck, name)]

        if (!verifyAll(errLoc, checkList)) {
            checkFlag = false
        }

        if (let Some(val) <- v.path) {
            if (!depPathCheck(val, errLoc, modulePath, name)) {
                checkFlag = false
            }
        }

        if (!verifyDependencyField(v, name, modulePath)) {
            checkFlag = false
        }

        if (let Some(val) <- v.outputType) {
            if (!val.isLib) {
                eprintln(tr("Error: field 'output-type' in dependency '${name}' can only be 'static' or 'dynamic', " +
                    "please check ${errLoc}",
                    "错误：依赖 '${name}' 的 'output-type' 字段只能是 'static' 或 'dynamic'，请检查 ${errLoc}"))
                checkFlag = false
            }
        }
    }
    return checkFlag
}

// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.config

import cjpm.util.tr
import std.collection.*
import std.fs.*
import std.io.*
import std.sort.*
import std.regex.*
import stdx.serialization.serialization.*
import cjpm.toml.*
import cjpm.toml.Decoder as DecoderToml
import cjpm.toml.Encoder as EncoderToml

let MODULE_LOCK_VERSION: UInt64 = 1

// lock file model
public class ModuleLock <: Serializable<ModuleLock> {
    public var requires: HashMap<String, DepInfo> = HashMap<String, DepInfo>()
    public var scripts: HashMap<String, DepInfo> = HashMap<String, DepInfo>()
    //Used so that we can change format of this file without breaking change
    var version: UInt64 = MODULE_LOCK_VERSION

    public init() {}

    public init(requires: HashMap<String, DepInfo>) {
        for ((name, depInfo) in requires) {
            if (depInfo.isGitDep() && depInfo.pathDepInGit) {
                continue
            }
            this.requires.add(name, depInfo)
        }
    }

    public init(requires: HashMap<String, DepInfo>, scripts: HashMap<String, DepInfo>) {
        for ((name, depInfo) in requires) {
            if (depInfo.isGitDep() && depInfo.pathDepInGit) {
                continue
            }
            this.requires.add(name, depInfo)
        }
        this.scripts = scripts
    }

    public func serialize(): DataModel {
        let outputVersion = this.outputVersion()
        let res = DataModelStruct()
        res.add(field<UInt64>(VERSION, outputVersion))
        res.add(Field("requires", serializeLockDeps(this.requires, outputVersion)))
        if (!this.scripts.isEmpty()) {
            res.add(Field("scripts", serializeLockDeps(this.scripts, outputVersion)))
        }
        return res
    }

    // check/--skip-script must not run scripts just to migrate an existing v0
    // lock. Keep that format until both sections have actually been resolved.
    func outputVersion(): UInt64 {
        if (version == 0) {
            for (deps in [requires, scripts]) {
                for ((_, dep) in deps) {
                    if (dep.version.isNone() || dep.source.isNone()) {
                        return 0
                    }
                }
            }
        }
        return MODULE_LOCK_VERSION
    }

    public static func deserialize(dm: DataModel): ModuleLock {
        var dms = match (dm) {
            case data: DataModelStruct => data
            case _ => throw Exception("this data is not DataModelStruct")
        }
        let version = UInt64.deserialize(dms.get(VERSION));
        if (version > MODULE_LOCK_VERSION) {
            throw Exception(tr("cjpm.lock file has incompatible version", "cjpm.lock 文件的版本不兼容"))
        }
        var result = ModuleLock(deserializeLockDeps(dms.get("requires"), version))
        result.version = version
        let scripts = dms.get("scripts")
        if (!(scripts is DataModelNull)) {
            result.scripts = deserializeLockDeps(scripts, version)
        }
        return result
    }
}

public func loadLockFile(rootPath: String): (Bool, ModuleLock) {
    var res = ModuleLock()
    var lockFile: String = Path(rootPath).join(LOCK_FILE_NAME).toString()

    if (!fileExists(lockFile)) {
        // This file does not exist by default.
        return (true, res)
    }

    try {
        let de = DecoderToml(File.readFrom(lockFile))
        let to = de.decode()
        res = ModuleLock.deserialize(DataModel.fromToml(to))
    } catch (e: Exception) {
        eprintln(tr("Error: ${e.message}", "错误：${e.message}"))
        eprintln(tr("Error: parse the '${LOCK_FILE_NAME}' file failed", "错误：解析文件 '${LOCK_FILE_NAME}' 失败"))
        return (false, res)
    }

    return (true, res)
}

public func creatLockFile(rootPath: String, lockFile: ModuleLock): Bool {
    var lockFilePath: String = Path(rootPath).join(LOCK_FILE_NAME).toString()
    if (directoryExists(lockFilePath)) {
        eprintln(tr("Error: failed to create '${LOCK_FILE_NAME}', because a directory with the same name already exists",
            "错误：无法创建 '${LOCK_FILE_NAME}'，已存在同名目录"))
        return false
    }

    try {
        let buffer = ByteBuffer()
        let outputVersion = lockFile.outputVersion()
        buffer.write("version = ${outputVersion}\n".toArray())
        writeLockSection(buffer, "requires", lockFile.requires, outputVersion)
        if (!lockFile.scripts.isEmpty()) {
            writeLockSection(buffer, "scripts", lockFile.scripts, outputVersion)
        }
        // Serialize before opening the file so incomplete v0 metadata cannot truncate it.
        let bytes = buffer.bytes()
        if (!fileExists(lockFilePath) || File.readFrom(lockFilePath) != bytes) {
            File.writeTo(lockFilePath, bytes)
        }
    } catch (e: Exception) {
        eprintln(tr("Error: ${e.message}", "错误：${e.message}"))
        eprintln(tr("Error: generate the '${LOCK_FILE_NAME}' file failed", "错误：生成文件 '${LOCK_FILE_NAME}' 失败"))
        return false
    }

    if (!modifyFilePermission(lockFilePath)) {
        return false
    }

    return true
}

// Keep lock fields separate from DepInfo.serialize(), which also writes cjpm.toml.
func serializeLockDep(dep: DepInfo): DataModelStruct {
    let (version, source) = match ((dep.version, dep.source)) {
        case (Some(v), Some(s)) => (v, s)
        case _ => throw Exception(tr("resolve dependencies before migrating cjpm.lock to v1", "请先解析依赖，再将 cjpm.lock 迁移到 v1"))
    }
    validateLockSource(dep)
    let result = DataModelStruct()
    result.add(field("version", version))
    result.add(field("source", source))
    if (let Some(checksum) <- dep.checksum) {
        result.add(field("checksum", checksum))
    }
    if (let Some(outputType) <- dep.outputType) {
        result.add(field(OUTPUT_TYPE, outputType))
    }
    let names = HashSet<String>(dep.dependencies).toArray()
    sort(names)
    result.add(field("dependencies", names))
    return result
}

func serializeLockDeps(deps: HashMap<String, DepInfo>, version: UInt64): DataModelStruct {
    let result = DataModelStruct()
    let names = deps.keys().toArray()
    sort(names)
    for (name in names) {
        result.add(Field(name, if (version == 0) { deps[name].serialize() } else { serializeLockDep(deps[name]) }))
    }
    return result
}

func writeLockSection(buffer: ByteBuffer, section: String, deps: HashMap<String, DepInfo>, version: UInt64): Unit {
    if (deps.isEmpty()) {
        buffer.write("\n[${section}]\n".toArray())
        return
    }
    let names = deps.keys().toArray()
    sort(names)
    for (name in names) {
        buffer.write("\n[${section}.${TomlString(name)}]\n".toArray())
        EncoderToml(buffer).encode(if (version == 0) { deps[name].serialize() } else { serializeLockDep(deps[name]) })
    }
}

func deserializeLockDeps(dm: DataModel, version: UInt64): HashMap<String, DepInfo> {
    if (version == 0) {
        return HashMap<String, DepInfo>.deserialize(dm)
    }
    let table = (dm as DataModelStruct) ?? throw Exception(tr("invalid cjpm.lock dependency table",
        "cjpm.lock 中的依赖表无效"))
    let result = HashMap<String, DepInfo>()
    for (entry in table.getFields()) {
        let fields = (entry.getData() as DataModelStruct) ?? throw Exception(tr("invalid v1 lock entry",
            "无效的 v1 锁定条目"))
        let dep = DepInfo.deserialize(fields)
        dep.version = String.deserialize(fields.get("version"))
        dep.source = String.deserialize(fields.get("source"))
        dep.checksum = Option<String>.deserialize(fields.get("checksum"))
        dep.dependencies = Array<String>.deserialize(fields.get("dependencies"))
        validateLockSource(dep)
        result.add(entry.getName(), dep)
    }
    return result
}

public func isFullGitCommit(commit: String): Bool {
    return (commit.size == 40 || commit.size == 64) && Regex("[^0-9a-fA-F]").find(commit).isNone()
}

func validateLockSource(dep: DepInfo): Unit {
    let source = dep.source ?? throw Exception(tr("missing source in v1 lock entry", "v1 锁定条目缺少 source"))
    if (source.startsWith("registry+")) {
        if (source.removePrefix("registry+").isEmpty()) {
            throw Exception(tr("empty registry URL in cjpm.lock", "cjpm.lock 中的注册表 URL 为空"))
        }
        let checksum = dep.checksum ?? throw Exception(tr("missing checksum in registry lock entry",
            "注册表锁定条目缺少 checksum"))
        if (!checksum.isEmpty() && !Regex("^sha256:[0-9a-f]{64}$").matches(checksum)) {
            throw Exception(tr("registry checksum must be sha256: followed by 64 lowercase hexadecimal digits",
                "注册表 checksum 必须为 sha256: 后接 64 位小写十六进制数字"))
        }
    } else if (source.startsWith("git+")) {
        if (dep.checksum.isSome()) {
            throw Exception(tr("Git lock entry cannot contain checksum", "Git 锁定条目不能包含 checksum"))
        }
        let parts = source.removePrefix("git+").split("#")
        if (parts.size != 2 || parts[0].isEmpty() || !Regex("^([0-9a-f]{40}|[0-9a-f]{64})$").matches(parts[1])) {
            throw Exception(tr("Git source must contain a URL and full resolved commit",
                "Git 源必须包含 URL 和完整的已解析提交"))
        }
        let url = parts[0].split("?")
        if (url[0].isEmpty()) {
            throw Exception(tr("Git source must contain a URL and full resolved commit",
                "Git 源必须包含 URL 和完整的已解析提交"))
        }
        dep.git = url[0]
        dep.commitId = parts[1]
        if (url.size == 2) {
            if (url[1].startsWith("branch=")) {
                dep.branch = decodeLockRef(url[1].removePrefix("branch="))
            } else if (url[1].startsWith("tag=")) {
                dep.tag = decodeLockRef(url[1].removePrefix("tag="))
            } else {
                throw Exception(tr("invalid Git selector in cjpm.lock", "cjpm.lock 中的 Git 选择器无效"))
            }
        } else if (url.size != 1) {
            throw Exception(tr("invalid Git selector in cjpm.lock", "cjpm.lock 中的 Git 选择器无效"))
        }
    } else {
        throw Exception(tr("lock source must start with registry+ or git+", "锁定条目的 source 必须以 registry+ 或 git+ 开头"))
    }
}

public func gitLockSource(dep: DepInfo): String {
    let selector = if (let Some(branch) <- dep.branch) {
        "?branch=" + encodeLockRef(branch)
    } else if (let Some(tag) <- dep.tag) {
        "?tag=" + encodeLockRef(tag)
    } else { "" }
    let url = dep.git ?? throw NoneValueException("Missing Git URL")
    let commit = dep.commitId ?? throw NoneValueException("Missing Git commit")
    return "git+${url}${selector}#${commit.toAsciiLower()}"
}

func encodeLockRef(ref: String): String {
    let result = StringBuilder()
    let hex = "0123456789ABCDEF".toArray()
    for (value in ref.toArray()) {
        if ((value >= b'a' && value <= b'z') || (value >= b'A' && value <= b'Z') ||
            (value >= b'0' && value <= b'9') || "-._~".toArray().contains(value)) {
            result.append(String.fromUtf8([value]))
        } else {
            result.append(String.fromUtf8([b'%', hex[Int64(value / 16)], hex[Int64(value % 16)]]))
        }
    }
    return result.toString()
}

func decodeLockRef(ref: String): String {
    let bytes = ref.toArray()
    let result = ByteBuffer()
    var i: Int64 = 0
    while (i < bytes.size) {
        if (bytes[i] == b'%') {
            if (i + 2 >= bytes.size) { throw Exception(tr("invalid Git selector in cjpm.lock",
                "cjpm.lock 中的 Git 选择器无效")) }
            let hex = "0123456789abcdef"
            let hi = hex.indexOf(ref[i + 1..i + 2].toAsciiLower()) ?? throw Exception(tr("invalid Git selector in cjpm.lock",
                "cjpm.lock 中的 Git 选择器无效"))
            let lo = hex.indexOf(ref[i + 2..i + 3].toAsciiLower()) ?? throw Exception(tr("invalid Git selector in cjpm.lock",
                "cjpm.lock 中的 Git 选择器无效"))
            result.writeByte(UInt8(hi * 16 + lo))
            i += 3
        } else {
            result.writeByte(bytes[i])
            i++
        }
    }
    return String.fromUtf8(result.bytes())
}

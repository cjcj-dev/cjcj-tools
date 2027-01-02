// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.binary.*
import std.collection.*
import std.deriving.Derive
import std.fs.*

import stdx.serialization.serialization.*

import cjpm.config.*
import cjpm.util.*

func createArtifactGroup(compileTask: CompileTask): ArtifactGroup {
    func cjo(): Artifact {
        Artifact(Path(compileTask.targetPath).join("${swapOrgName(compileTask.fullName)}.cjo").toString(), CheckContents)
    }
    func artifact(name: String, checkKind: ArtifactCheckKind): Artifact {
        Artifact(Path(compileTask.targetPath).join(name).toString(), checkKind)
    }
    func wasmJsProduct(name: String, archive!: Bool = false): ArtifactGroup {
        let stem = if (archive) { name } else { name.removeSuffix(".wasm") }
        let files = ArrayList<Artifact>([
            artifact("${name}.wasm-js-exports", CheckContents),
            artifact("${stem}.providers", CheckOptionalTree)
        ])
        if (archive) {
            // Asset edits can leave both the archive and its declarations unchanged.
            for (asset in compileTask.wasmJsAssets) {
                files.add(Artifact(Path(compileTask.modulePath).join(asset).toString(), CheckContents))
            }
        } else {
            files.add(artifact("${stem}.mjs", CheckContents))
            files.add(artifact("${stem}.d.mts", CheckContents))
        }
        ArtifactGroup(artifact(name, CheckContents), cjo(), additional: files.toArray())
    }

    match (compileTask.outputType) {
        case Static =>
            let name = if (compileTask.combineFlags.isLto && !isIosLtoCombineLinkTask(compileTask)) {
                makeLtoName(compileTask.filename)
            } else {
                makeCangjieStaticlibName(compileTask.filename)
            }
            if (isWasmJsTarget(compileTask.target)) {
                return wasmJsProduct(name, archive: true)
            }
            ArtifactGroup(artifact(name, CheckContents), cjo())
        case Dynamic =>
            let name = if (compileTask.isMacro) {
                makeTargetMacroName(compileTask.filename, compileTask.target)
            } else {
                makeTargetDylibName(compileTask.filename, compileTask.target)
            }
            if (isWasmJsTarget(compileTask.target)) {
                return wasmJsProduct(name)
            }
            ArtifactGroup(artifact(name, CheckContents), cjo())
        case Exe =>
            let name = makeTargetExeName(compileTask.filename, compileTask.target)
            if (isWasmJsTarget(compileTask.target)) {
                return wasmJsProduct(name)
            }
            ArtifactGroup(artifact(name, CheckContents), cjo())
        case Chir =>
            let name = "${swapOrgName(compileTask.fullName)}.chir"
            ArtifactGroup(artifact(name, CheckContents), cjo())
        case Obj => ArtifactGroup(artifact(compileTask.objectFileName, CheckContents), cjo())
        case CompilerPlugin | Unknown(_) => ArtifactGroup(Artifact("", CheckExists), cjo())
    }
}

@Derive[Equatable]
enum ArtifactCheckKind <: ToString & Serializable<ArtifactCheckKind> {
    | CheckExists
    | CheckContents
    | CheckOptionalTree

    public func toString(): String {
        match (this) {
            case CheckExists => "check-exists"
            case CheckContents => "check-contents"
            case CheckOptionalTree => "check-optional-tree"
        }
    }

    public func serialize(): DataModel {
        DataModelString(this.toString())
    }

    static func fromString(value: String): ArtifactCheckKind {
        match (value) {
            case "check-exists" => CheckExists
            case "check-contents" => CheckContents
            case "check-optional-tree" => CheckOptionalTree
            case _ => throw Exception("Unknown kind of aftifact checking: `${value}`")
        }
    }

    public static func deserialize(dm: DataModel): ArtifactCheckKind {
        let dmstr = match (dm) {
            case dmstr: DataModelString => dmstr
            case _ => throw DataModelException("this is not DataModelString")
        }
        fromString(dmstr.getValue())
    }
}

func hashArtifactFile(path: Path): ?Hash {
    try {
        hashArtifactFile(FileInfo(canonicalize(path)))
    } catch (_: FSException) {
        None
    }
}

func hashArtifactFile(file: FileInfo): ?Hash {
    if (!file.isRegular()) { return None }
    try {
        var hasher = DefaultHasher()
        try (input = File(file.path, OpenMode.Read)) {
            let buffer = Array<Byte>(65536, repeat: 0)
            while (true) {
                // Fill the block so short reads cannot change word boundaries.
                var count = input.read(buffer)
                while (count < buffer.size && count > 0) {
                    let n = input.read(buffer[count..])
                    if (n == 0) { break }
                    count += n
                }
                let end = count - count % 8
                for (i in 0..end : 8) { hasher.write(Int64.readLittleEndian(buffer[i..i + 8])) }
                if (count < buffer.size) {
                    for (i in end..count) { hasher.write(buffer[i]) }
                    hasher.write(count - end)
                    break
                }
            }
        }
        hasher.finish()
    } catch (_: FSException) {
        None
    }
}

func getWasmSdkCacheOptions(target: String): Array<String> {
    let inputs = ArrayList<String>([state.cjcPath, state.cjcInfo.version])
    let compiler = FileInfo(canonicalize(Path(state.cjcPath)))
    inputs.add("${compiler.size}:${compiler.lastModificationTime.hashCode()}")
    let home = Path(resolveCangjieHome() ?? return inputs.toArray())
    let layout = wasmSdkLayout(target)
    for (base in ["modules", "lib", "runtime/lib"]) {
        let dir = home.join(base).join(layout)
        if (let Some(stamp) <- wasmSdkFileStamps(dir)) {
            inputs.add("${dir}:${stamp}")
        }
    }
    let templates = home.join("templates/wasm")
    if (isWasmJsTarget(target) && let Some(hash) <- hashWasmArtifactTree(templates, ignoreUnreadable: true)) {
        inputs.add("${templates}:${hash}")
    }
    return inputs.toArray()
}

private func wasmSdkFileStamps(dir: Path): ?Hash {
    try {
        let stamps = ArrayList<String>()
        for (item in Directory.readFrom(dir)) {
            let stamp = try {
                if (item.isDirectory() && !item.isSymbolicLink()) {
                    wasmSdkFileStamps(item.path)?.toString() ?? "unreadable"
                } else {
                    let entry = FileInfo(canonicalize(item.path))
                    "${entry.path}:${entry.size}:${entry.lastModificationTime.hashCode()}"
                }
            } catch (_: Exception) {
                "unreadable"
            }
            stamps.add("${item.name.size}:${item.name}:${stamp}")
        }
        Some(stamps |> unorderedHash)
    } catch (_: Exception) {
        None
    }
}

func hashWasmArtifactTree(path: Path, ignoreUnreadable!: Bool = false): ?Hash {
    try {
        let hashes = ArrayList<String>()
        for (item in Directory.readFrom(path)) {
            let hash = if (item.isDirectory() && !item.isSymbolicLink()) {
                hashWasmArtifactTree(item.path, ignoreUnreadable: ignoreUnreadable)
            } else {
                hashArtifactFile(item.path)
            }
            let digest = match (hash) {
                case Some(value) => value.toString()
                case None where ignoreUnreadable => "unreadable"
                case None => return None
            }
            hashes.add("${item.name.size}:${item.name}:${digest}")
        }
        Some(hashes |> unorderedHash)
    } catch (_: Exception) {
        None
    }
}

func hashWasmJsTestProduct(module: String): ?Hash {
    let wasm = hashArtifactFile(Path(module)) ?? return None
    let adapter = hashArtifactFile(Path(wasmJsAdapterPath(module))) ?? return None
    let providers = Artifact(module.removeSuffix(".wasm") + ".providers", CheckOptionalTree).incHash() ?? return None
    let exports = hashArtifactFile(Path(module + ".wasm-js-exports")) ?? return None
    let declarations = hashArtifactFile(Path(module.removeSuffix(".wasm") + ".d.mts")) ?? return None
    "${wasm}:${adapter}:${providers}:${exports}:${declarations}".hashCode()
}

@Derive[ToString]
struct Artifact <: Serializable<Artifact> {
    private static let PATH_FIELD = "path"
    private static let CHECK_KIND_FIELD = "checkKind"
    Artifact(
        let path: String,
        let checkKind: ArtifactCheckKind
    ) { }

    func matchesSchema(expected: Artifact): Bool {
        path == expected.path && checkKind == expected.checkKind
    }

    public func serialize(): DataModel {
        DataModelStruct()
            .add(field(PATH_FIELD, path))
            .add(field(CHECK_KIND_FIELD, checkKind))
    }

    public static func deserialize(dm: DataModel): Artifact {
        var dms = match (dm) {
            case data: DataModelStruct => data
            case _ => throw DataModelException("this data is not DataModelStruct")
        }
        let path = String.deserialize(dms.get(PATH_FIELD))
        let checkKind = ArtifactCheckKind.deserialize(dms.get(CHECK_KIND_FIELD))
        Artifact(path, checkKind)
    }
}

extend Artifact <: SerializableIncData<Artifact> {
    public func incHash(): ?Hash {
        match (checkKind) {
            case CheckExists =>
                if (!exists(path)) { return None } else { return 0 }
            case CheckContents => hashArtifactFile(Path(path))
            case CheckOptionalTree =>
                try {
                    if (exists(path)) { hashWasmArtifactTree(Path(path)) } else { Some(0) }
                } catch (_: Exception) {
                    None
                }
        }
    }
}

@Derive[ToString]
struct ArtifactGroup <: Serializable<ArtifactGroup> {
    ArtifactGroup(
        let primary: Artifact,
        let cjo: Artifact,
        let additional!: Array<Artifact> = []
    ) { }

    func matchesSchema(expected: ArtifactGroup): Bool {
        if (!primary.matchesSchema(expected.primary) || !cjo.matchesSchema(expected.cjo) ||
            additional.size != expected.additional.size) {
            return false
        }
        for (i in 0..additional.size) {
            if (!additional[i].matchesSchema(expected.additional[i])) { return false }
        }
        true
    }

    public func serialize(): DataModel {
        DataModelStruct().add(field("artifactsV2", [primary, cjo].concat(additional)))
    }

    public static func deserialize(dm: DataModel): ArtifactGroup {
        // Legacy arrays omit required companions. Reject only this cache entry.
        let group = dm as DataModelStruct ?? throw DataModelException("obsolete artifact group")
        let arr = Array<Artifact>.deserialize(group.get("artifactsV2"))
        if (arr.size < 2) { throw DataModelException("incomplete artifact group") }
        ArtifactGroup(arr[0], arr[1], additional: arr[2..])
    }
}

extend ArtifactGroup <: SerializableIncData<ArtifactGroup> {
    public func incHash(): ?Hash {
        let primaryHash = primary.incHash()
        let cjoHash = cjo.incHash()
        match ((primaryHash, cjoHash)) {
            case (Some(ph), Some(ch)) =>
                let hashes = ArrayList<Hash>([
                    "primary:${primary.path}:${ph}".hashCode(),
                    "cjo:${cjo.path}:${ch}".hashCode()
                ])
                for (artifact in additional) {
                    let hash = artifact.incHash() ?? return None
                    hashes.add("additional:${artifact.path}:${hash}".hashCode())
                }
                hashes |> unorderedHash
            case _ => None
        }
    }
}

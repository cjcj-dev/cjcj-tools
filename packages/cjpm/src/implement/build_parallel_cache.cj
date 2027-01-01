// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.collection.concurrent.*
import std.fs.*
import std.sort.sort

import stdx.serialization.serialization.*
import stdx.encoding.json.*

import cjpm.config.*
import cjpm.util.*

// Non-cacheable data (e.g. root inputs, always computed)
interface IncData {
    // case None  - Although, value is known, the current state is invalid and the task should be recomputed
    // case value - The value is valid, and can be reused
    func incHash(): ?Hash
}

// Cacheable data
interface SerializableIncData<T> <: IncData where T <: Serializable<T> {
    // case None  - Although, value is known, the current state is invalid and the task should be recomputed
    // case value - The value is valid, and can be reused
    func incHash(): ?Hash
}

struct PackageSource <: Serializable<PackageSource> {
    PackageSource(
        let dirpath: Path
    ) { }

    public func files(): Array<FileInfo> {
        return Directory.readFrom(dirpath).iterator()
            .filter { it => it.isRegular() && it.name.endsWith(".cj") && !it.name.endsWith("_test.cj") }
            .map { it => FileInfo(canonicalize(it.path)) } |> collectArray
    }

    public func serialize(): DataModel {
        dirpath.toString().serialize()
    }

    public static func deserialize(dm: DataModel): PackageSource {
        let dmstr = dm as DataModelString ?? throw DataModelException("this data is not DataModelString")
        PackageSource(Path(dmstr.getValue()))
    }
}

extend PackageSource <: SerializableIncData<PackageSource> {
    public func incHash(): ?Hash {
        if (exists(dirpath) && FileInfo(canonicalize(dirpath)).isDirectory()) {
            return Directory.readFrom(dirpath).iterator()
                .filter { it => it.isRegular() &&
                    it.name.endsWith(".cj") &&
                    !it.name.endsWith("_test.cj")
                }
                .map { it =>
                    let name = it.name
                    let source = String.fromUtf8(File.readFrom(it.path))
                    "${name.size}:${name}${source.size}:${source}"
                } |>
                unorderedHash
        }
        return None
    }
}

func pluginCacheKey(pkg: ResolveItem): String {
    if (pkg.pluginArgs.isEmpty()) { return "" }
    let inputs = pkg.pluginArgs.clone()
    inputs.add(all: pkg.pluginHashes)
    return CompilerOptions.fromArgs(inputs).optionsHash.toString()
}

struct CompilerOptions <: Serializable<CompilerOptions> {
    CompilerOptions(
        let optionsHash: Hash,
        let cacheable!: Bool = true
    ) {}
    public func serialize(): DataModel {
        optionsHash.serialize()
    }

    public static func deserialize(dm: DataModel): CompilerOptions {
        let dmint = dm as DataModelInt ?? throw DataModelException("this data is not DataModelInt")
        CompilerOptions(dmint.getValue())
    }

    static func fromArgs(options: ArrayList<String>): CompilerOptions {
        // Preserve argv boundaries: ["a b"] and ["a", "b"] are distinct inputs.
        let encoded = options.iterator() |> map { arg: String => "${arg.size}:${arg}" } |> collectString(delimiter: "")
        CompilerOptions(encoded.hashCode())
    }
}

extend CompilerOptions <: SerializableIncData<CompilerOptions> {
    public func incHash(): ?Hash {
        if (cacheable) { Some(optionsHash) } else { None }
    }
}

private class CacheItem <: Serializable<CacheItem> {
    private static let VALUE = "value"
    private static let INPUT_HASH = "inputHash"
    private static let OUTPUT_HASH = "outputHash"

    CacheItem(
        let value: DataModel,
        let inputHash: Hash,
        let outputHash: Hash
    ) { }

    public func serialize(): DataModel {
        DataModelStruct()
            .add(Field(VALUE, value))
            .add(field(INPUT_HASH, inputHash))
            .add(field(OUTPUT_HASH, outputHash))
    }

    public static func deserialize(dm: DataModel): CacheItem {
        let dms = match (dm) {
            case dms: DataModelStruct => dms
            case _ => throw DataModelException("this data is not DataModelStruct")
        }
        let value = dms.get(VALUE)
        let inputHash = Hash.deserialize(dms.get(INPUT_HASH))
        let outputHash = Hash.deserialize(dms.get(OUTPUT_HASH))
        CacheItem(value, inputHash, outputHash)
    }
}

class IncrementalCache {
    private let inMemoryCache = ConcurrentHashMap<TaskId, Hash>()
    private let persistentCache: ConcurrentHashMap<TaskId, CacheItem>

    IncrementalCache (
        private let cacheLocation!: Path,
        private let isPersistent!: (TaskId) -> Bool
    ) {
        this.persistentCache = readCacheFromJson(cacheLocation)
    }

    private func getCacheItem(id: TaskId): ?CacheItem {
        if (isPersistent(id)) {
            persistentCache.get(id)
        } else {
            None
        }
    }

    func update(id: TaskId, inputHash: Hash, outputHash: Hash, dm: DataModel): Unit {
        if (isPersistent(id)) {
            persistentCache.add(id, CacheItem(dm, inputHash, outputHash))
        } else {
            inMemoryCache.add(id, outputHash)
        }
    }

    func remove(id: TaskId): Unit {
        persistentCache.remove(id)
        inMemoryCache.remove(id)
    }

    func readValue(id: TaskId): ?DataModel {
        getCacheItem(id)?.value
    }

    func readInputHash(id: TaskId): ?Hash {
        getCacheItem(id)?.inputHash
    }

    func readOutputHash(id: TaskId): ?Hash {
        getCacheItem(id)?.outputHash ?? inMemoryCache.get(id)
    }

    private func cachedDependencies(dependencies: Array<TaskId>): Array<(String, Hash)> {
        let pairs = ArrayList<(String, Hash)>()
        for (id in dependencies) {
            if (let Some(hash) <- readOutputHash(id)) {
                pairs.add((id.toString(), hash))
            }
        }
        pairs.toArray()
    }

    private func hashDependencies(pairs: Array<(String, Hash)>): Hash {
        // Use the same task names as the persistent cache, independent of graph traversal order.
        sort(pairs, by: { a, b => a[0].compare(b[0]) })
        var hasher = DefaultHasher()
        for ((id, hash) in pairs) {
            hasher.write(id.hashCode())
            hasher.write(hash)
        }
        hasher.finish()
    }

    func computeDependenciesHash(dependencies: Array<TaskId>): ?Hash {
        let cachedDeps = cachedDependencies(dependencies)
        if (dependencies.size != cachedDeps.size) {
            return None
        }
        Some(hashDependencies(cachedDeps))
    }

    func forceComputeDepHash(dependencies: Array<TaskId>): Hash {
        hashDependencies(cachedDependencies(dependencies))
    }

    private static func readCacheFromJson(cacheLocation: Path): ConcurrentHashMap<TaskId, CacheItem> {
        let dm = readJsonFileOrEmpty(cacheLocation)
        try {
            // stdx.serialization.serialization doesn't work properly with non-string keys
            let hashmap = HashMap<String, CacheItem>.deserialize(dm)
                .iterator().map {it => (TaskId.fromString(it[0]), it[1])} |>
                collectHashMap
            ConcurrentHashMap(hashmap)
        } catch (e: Exception) {
            eprintln(tr("Warning: failed to parse cache file, clean build will be performed. File location: ${cacheLocation}",
                "警告：解析缓存文件失败，将执行全量构建。文件位置：${cacheLocation}"))
            eprintln(e.message)
            ConcurrentHashMap()
        }
    }

    func storeCache(): Unit {
        writeJsonToFile(cacheLocation, persistentCache)
    }
}

func readJsonFileOrEmpty(path: Path): DataModel {
    try {
        let barray = File.readFrom(path)
        let s = String.fromUtf8(barray)
        let json = JsonValue.fromStr(s)
        let res = DataModel.fromJson(json)
        return res
    } catch (e: Exception) {
        DataModel.fromJson(JsonObject())
    }
}

private func writeJsonToFile(path: Path, cache: ConcurrentHashMap<TaskId, CacheItem>): Unit {
    try {
        // stdx.serialization.serialization doesn't work properly with non-string keys
        let dm = (cache |> map { it => (it[0].toString(), it[1]) } |> collectHashMap).serialize()
        let json = dm.toJson()
        let s = json.toJsonString()
        let barray = s.toArray()
        File.writeTo(path, barray)
    } catch (e: Exception) {
        eprintln(tr("Warning: failed to update cache file. File location: ${path}",
            "警告：更新缓存文件失败。文件位置：${path}"))
        eprintln(e.message)
    }
}

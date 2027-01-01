// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.config

import std.collection.*
import std.deriving.*

import stdx.serialization.serialization.*

import cjpm.util.*

// Primary types

@Derive[Hashable, Equatable]
public struct Feature <: ToString & Serializable<Feature> {
    private static let builtins = HashSet<Feature>()

    public static let OS_ANDROID  = builtin("os.android")
    public static let OS_OHOS     = builtin("os.ohos")
    public static let OS_IOS      = builtin("os.ios")
    public static let OS_LINUX    = builtin("os.linux")
    public static let OS_DARWIN   = builtin("os.darwin")
    public static let OS_WINDOWS  = builtin("os.windows")

    private Feature(let value: QName) {}

    public func toString(): String {
        value.toString()
    }

    private static func builtin(value: String): Feature {
        let result = Feature(QName.fromString(value).getOrThrow())
        builtins.add(result)
        result
    }

    public prop isBuiltin: Bool {
        get() {
            builtins.contains(this)
        }
    }

    public prop isUserDefined: Bool {
        get() {
            !isBuiltin && value.size >= 3 && value.root == "user"
        }
    }

    public prop depName: ?String {
        get() {
            assertion { isBuiltin || isUserDefined }
            if (isBuiltin) {
                None
            } else { value.get(1) }
        }
    }

    public static func create(value: QName, loc!: ?Location = None): Result<Feature, CJMPError> {
        let result = Feature(value)
        if (!result.isBuiltin && !result.isUserDefined) {
            Err(FeatureParseError(loc, value))
        } else {
            Ok(result)
        }
    }

    public static func fromString(value: String): Result<Feature, CJMPError> {
        QName.fromString(value)
            .mapErr{ e => ErrorWrapper(None, e) }
            .flatMap { value => create(value, loc: None) }
    }

    public func serialize(): DataModel {
        value.toString().serialize()
    }

    public static func deserialize(dm: DataModel): Feature {
        let s = String.deserialize((dm as DataModelString) ?? DataModelString(""))
        fromString(s).getOrThrow()
    }
}

class FeatureMappingBuilder {
    private let graph = HashMap<Feature, ArrayList<Feature>>()

    init() { }

    public func addFeature(feature: Feature, mappedTo: Array<Feature>): Unit {
        if (!graph.contains(feature)) {
            graph.add(feature, ArrayList())
        }
        graph[feature].add(all: mappedTo)
    }

    public func finish(): FeatureMapping {
        let newGraph = graph.iterator()
            .map { it => (it[0], (it[1] |> collectHashSet).toArray()) } |>
            collectHashMap
        FeatureMapping(newGraph)
    }
}

public struct FeatureMapping <: Serializable<FeatureMapping> {
    public static let empty = FeatureMapping(HashMap())

    FeatureMapping(
        private let graph: HashMap<Feature, Array<Feature>>
    ) { }

    static func builder(): FeatureMappingBuilder {
        FeatureMappingBuilder()
    }

    public func serialize(): DataModel {
        (graph.iterator().map { it => (it[0].toString(), it[1]) } |> collectHashMap).serialize()
    }

    public static func deserialize(dm: DataModel): FeatureMapping {
        let graph = HashMap<String, Array<Feature>>.deserialize(dm)
            .iterator().map { it => (Feature.fromString(it[0]).getOrThrow(), it[1]) } |> collectHashMap
        FeatureMapping(graph)
    }

    // Compute the transitive closure, queuing each feature only once even in cycles.
    public func findDependantFeatures(initFeatures: Array<Feature>): HashSet<Feature> {
        let visited = HashSet<Feature>()
        let pending = ArrayDeque<Feature>()
        for (feature in initFeatures where visited.add(feature)) {
            pending.addLast(feature)
        }
        while (let Some(current) <- pending.removeFirst()) {
            let dependencies = graph.get(current) ?? continue
            for (feature in dependencies where visited.add(feature)) {
                pending.addLast(feature)
            }
        }
        visited
    }
}

public struct FeatureDeducer <: Serializable<FeatureDeducer> {
    private let _features: Array<Feature>
    private let _enabled: Bool
    private let _mapping: FeatureMapping

    public static let empty: FeatureDeducer = FeatureDeducer(enabled: false)

    public init(enabled!: Bool = true) {
        _features = []
        _enabled = enabled
        _mapping = FeatureMapping.empty
    }

    private init(it: Iterable<Feature>, mapping: FeatureMapping, enabled!: Bool = true) {
        _features = it |> collectArray
        _mapping = mapping
        _enabled = enabled
    }

    public func deduceTargetFeatures(triple: Triple): FeatureDeducer {
        if (!this._enabled) {
            return this
        }

        let feature = match ((triple.arch, triple.vendor, triple.os, triple.env)) {
            case (_, _, OS.LINUX, Env.ANDROID) => Feature.OS_ANDROID
            case (_, _, OS.LINUX, Env.OHOS) => Feature.OS_OHOS
            case (_, Vendor.APPLE, OS.IOS, _) => Feature.OS_IOS
            case (_, _, OS.LINUX, _) => Feature.OS_LINUX
            case (_, _, OS.WINDOWS, _) => Feature.OS_WINDOWS
            case (_, Vendor.APPLE, OS.DARWIN, _) => Feature.OS_DARWIN
            case _ => return this
        }

        return FeatureDeducer(this._features |> concat([feature]), this._mapping, enabled: this._enabled)
    }

    public func addFeature(feature: Feature): FeatureDeducer {
        return FeatureDeducer(this._features |> concat([feature]), this._mapping, enabled: this._enabled)
    }

    public func addFeature(features: Iterable<Feature>): FeatureDeducer {
        return FeatureDeducer(this._features |> concat(features), this._mapping, enabled: this._enabled)
    }

    public func setFeatureMapping(mapping: FeatureMapping): FeatureDeducer {
        return FeatureDeducer(this._features, mapping, enabled: this._enabled)
    }

    public func cleanFeatures(): FeatureDeducer {
        return FeatureDeducer([], this._mapping, enabled: this._enabled)
    }

    public func collect(): HashSet<Feature> {
        _mapping.findDependantFeatures(_features)
    }

    public func serialize(): DataModel {
        DataModelStruct()
            .add(field("features", _features))
            .add(field("mapping", _mapping))
    }

    public static func deserialize(dm: DataModel): FeatureDeducer {
        let dms = (dm as DataModelStruct) ?? DataModelStruct()
        let features = Array<Feature>.deserialize((dms.get("features") as DataModelSeq) ?? DataModelSeq())
        let mapping = FeatureMapping.deserialize((dms.get("mapping") as DataModelStruct) ?? DataModelStruct())
        FeatureDeducer(features, mapping, enabled: false)
    }
}

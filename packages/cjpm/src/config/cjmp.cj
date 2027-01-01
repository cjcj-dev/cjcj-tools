// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.config

import std.collection.*
import std.fs.*

import stdx.serialization.serialization.*

import cjpm.util.*

public class CJMPPackageInfo <: Serializable<CJMPPackageInfo> {
    private static let SOURCE_SET_DIR = "sourceSetDir"
    private static let SRC_DIR = "srcDir"
    private static let FEATURES = "features"
    private static let PRODUCT = "product"
    private static let CONFIGURED_PRODUCT = "configuredProduct"
    private static let OUTPUT_SUFFIX = "outputSuffix"

    public CJMPPackageInfo(
        public let sourceSetDir: Path,
        public let srcDir: Path,
        public let features: HashSet<Feature>,
        public var product: Bool,
        public let configuredProduct!: Bool = product,
        public var outputSuffix!: Path = makeOutputSuffix(sourceSetDir, product: product)
    ) { }

    // Creates a `CJMPPackageInfo` of root package of a module
    static func fromSourceSetEntry(modulePath: String, entry: SourceSetEntry): CJMPPackageInfo {
        assertion { exists(getPath(modulePath, entry.srcDir.toString())) }
        CJMPPackageInfo(entry.srcDir, Path(getPath(modulePath, entry.srcDir.toString())), entry.features, entry.product)
    }

    static func makeOutputSuffix(sourceSetDir: Path, product!: Bool): Path {
        assertion { sourceSetDir.isRelative() }
        if (product) {
            sourceSetDir.join("product")
        } else {
            sourceSetDir.join("nonproduct")
        }
    }

    // The suffix should be of a product source set
    func changeProduct(newval: Bool, isMultiplatform: Bool): Unit {
        let outputSuffix = if (isMultiplatform) {
            makeOutputSuffix(sourceSetDir, product: newval)
        } else { Path("") }
        this.product = newval
        this.outputSuffix = outputSuffix
    }

    public func serialize(): DataModel {
        DataModelStruct()
            .add(field(SOURCE_SET_DIR, sourceSetDir.toString()))
            .add(field(SRC_DIR, srcDir.toString()))
            .add(field(FEATURES, features.iterator().map { it => it.toString() } |> collectArray))
            .add(field(PRODUCT, product))
            .add(field(CONFIGURED_PRODUCT, configuredProduct))
            .add(field(OUTPUT_SUFFIX, outputSuffix.toString()))
    }

    public static func deserialize(dm: DataModel): CJMPPackageInfo {
        let dms = (dm as DataModelStruct) ?? throw DataModelException("this data is not DataModelStruct")

        let sourceSetDir = Path(String.deserialize(dms.get(SOURCE_SET_DIR)))
        let srcDir = Path(String.deserialize(dms.get(SRC_DIR)))
        let features = Array<String>.deserialize(dms.get(FEATURES))
            .map { it => Feature.fromString(it).getOrThrow() } |> collectHashSet
        let product = Bool.deserialize(dms.get(PRODUCT))
        let configuredProduct = Bool.deserialize(dms.get(CONFIGURED_PRODUCT))
        let outputSuffix = Path(String.deserialize(dms.get(OUTPUT_SUFFIX)))

        CJMPPackageInfo(sourceSetDir, srcDir, features, product, configuredProduct: configuredProduct, outputSuffix: outputSuffix)
    }
}

public struct CJMPSource <: Serializable<CJMPSource> {
    public static let empty = CJMPSource()

    public let sourceSets: DAG<String, CJMPPackageInfo>
    private var _isMultiplatform: Bool

    private init() {
        this._isMultiplatform = false
        this.sourceSets = DAG<String, CJMPPackageInfo>.builder().finish()
    }

    public init(modulePath: String, srcDir: String) {
        assertion { exists(getPath(modulePath, srcDir)) }
        let packageInfo = CJMPPackageInfo(Path(srcDir), Path(getPath(modulePath, srcDir)), HashSet(), true, outputSuffix: Path(""))
        let builder = DAG<String, CJMPPackageInfo>.builder()
        builder.add(srcDir, data: packageInfo)
        this.sourceSets = builder.finish()
        this._isMultiplatform = false
    }

    init(modulePath: String, mapping: HashMap<String, SourceSetEntry>, dag: DAG<String, Unit>) {
        this.sourceSets = dag.map { it, _ =>
            let entry = CJMPPackageInfo.fromSourceSetEntry(modulePath, mapping[it])
            entry.changeProduct(false, true)
            entry
        }
        this._isMultiplatform = true
        let last = sourceSets.toposort[sourceSets.toposort.size - 1]
        sourceSets.data[last].changeProduct(true, this._isMultiplatform)
    }

    private init(dag: DAG<String, CJMPPackageInfo>, isMultiplatform: Bool) {
        this.sourceSets = dag
        this._isMultiplatform = isMultiplatform
    }

    public prop _sources: Array<CJMPPackageInfo> {
        get() {
            sourceSets.toposort.map { it => sourceSets.data[it] } |> collectArray
        }
    }

    public func dirs(): Iterable<CJMPSource> {
        let subpackages = HashSet<String>()
        for (source in _sources) {
            tryReadDirectory(source.srcDir).iterator()
                .filter { info => info.isDirectory() }
                .forEach { it: FileInfo => subpackages.add(it.path.fileName) }
        }

        let result = ArrayList<CJMPSource>()
        for (subpackage in subpackages) {
            let packageDag = sourceSets.filterVertices { _, source =>
                source.map { info => directoryExists(info.srcDir.join(subpackage).toString()) } ?? false
            }
            let newDag = packageDag.map { _, source: CJMPPackageInfo =>
                let res = CJMPPackageInfo(
                    source.sourceSetDir,
                    source.srcDir.join(subpackage),
                    source.features,
                    source.product,
                    configuredProduct: source.configuredProduct
                )
                res.changeProduct(false, this._isMultiplatform)
                res
            }

            let last = newDag.toposort[newDag.toposort.size - 1]
            newDag.data[last].changeProduct(true, this._isMultiplatform)
            let newSource = CJMPSource(newDag, this._isMultiplatform)
            result.add(newSource)
        }
        return result
    }

    // Used only for update timestamps
    public func files(): Iterator<FileInfo> {
        _sources.iterator()
            .map { it => it.srcDir }
            .flatMap { it: Path =>
                tryReadDirectory(it).iterator().filter { info => info.isRegular() }
            }
    }

    public prop isMultiplatform: Bool {
        get() {
            _isMultiplatform
        }
    }

    public prop product: CJMPPackageInfo {
        get() {
            assertion { _sources.size > 0 }
            assertion { _sources[_sources.size - 1].product }
            _sources[_sources.size - 1]
        }
    }

    public prop allPaths: Array<Path> {
        get() {
            _sources.map { it => it.srcDir } |> collectArray
        }
    }

    public func serialize(): DataModel {
        DataModelStruct()
            .add(field("isMultiplatform", _isMultiplatform))
            .add(field("sources", sourceSets))
    }

    public static func deserialize(dm: DataModel): CJMPSource {
        var dms = match (dm) {
            case data: DataModelStruct => data
            case _ => throw Exception("this data is not DataModelStruct")
        }

        let isMultiplatform = Bool.deserialize(dms.get("isMultiplatform"))
        let dag = DAG<String, CJMPPackageInfo>.deserialize(dms.get("sources"))
        CJMPSource(dag, isMultiplatform)
    }
}

// Verifying of module configurations together with dependencies
public class VerifiedModuleInfo {
    VerifiedModuleInfo(
        public let alwaysEnabledFeatures: Array<Feature>,
        public let mapping: FeatureMapping,
        public let sourceSets: SourceLocations
    ) { }
}

public type VerifiedMap = HashMap<String, VerifiedModuleInfo>

public class SourceLocations {
    SourceLocations(
        private let graph: HashMap<String, HashSet<String>>,
        private let mapping: HashMap<String, SourceSetEntry>,
        private let toposort: Array<SourceSetEntry>
    ) { }

    public prop isEmpty: Bool {
        get() {
            toposort.size == 0
        }
    }

    // Assumptions:
    // all `feature sets` in `family` are unique
    private static func below(family: Array<SourceSetEntry>, boundingSet: HashSet<Feature>): Array<SourceSetEntry> {
        let result = ArrayList<SourceSetEntry>()
        // `index` uniquely identifies an element of a family
        for ((i, sourceSet) in family.iterator().enumerate()) {
            let featureSet = sourceSet.features
            if (boundingSet.contains(all: featureSet)) {
                var noInbetweenSets = true
                for ((j, midSourceSet) in family.iterator().enumerate() where i != j) {
                    let midFeauteSet = midSourceSet.features
                    if (midFeauteSet.contains(all: featureSet) && boundingSet.contains(all: midFeauteSet)) {
                        // The `sourceSet` is not maximal in the diagram
                        noInbetweenSets = false
                        break
                    }
                }
                if (noInbetweenSets) {
                    result.add(sourceSet)
                }
            }
        }
        result.toArray()
    }

    public func selectSourceSets(modulePath: String, globalFeatures: HashSet<Feature>): Result<CJMPSource, String> {
        let allSelected = toposort.iterator().filter { it => globalFeatures.contains(all: it.features) } |> collectArray
        let globalBelow = below(toposort, globalFeatures)

        if (globalBelow.size > 1) {
            let printer = SourceLocationsPrinter(
                allSelected.map { it => CJMPPackageInfo.fromSourceSetEntry(modulePath, it)} |> collectArray,
                globalFeatures
            )
            return Err(tr("Cannot compile multiple source sets without common parent source set\n${printer}",
                "多个源集没有共同的父源集，无法编译\n${printer}"))
        }

        if (globalBelow.size == 0) {
            let printer = SourceLocationsPrinter(
                toposort.map { it => CJMPPackageInfo.fromSourceSetEntry(modulePath, it)} |> collectArray,
                globalFeatures
            )
            return Err(tr("No source set was selected\n${printer}", "未选中任何源集\n${printer}"))
        }

        assertion { globalBelow.size == 1 }

        if (!globalBelow[0].product) {
            let printer = SourceLocationsPrinter(
                allSelected.map { it => CJMPPackageInfo.fromSourceSetEntry(modulePath, it)} |> collectArray,
                globalFeatures
            )
            return Err(tr("Provided feature set doesn't specify product to compile\n${printer}",
                "提供的特性集合未指定要编译的产物\n${printer}"))
        }

        let indegGraph = HashMap<String, ArrayList<String>>()
        for (i in allSelected.map { it => it.srcDir.toString() }) {
            for (j in allSelected.map { it => it.srcDir.toString() }) {
                if (!indegGraph.contains(j)) {
                    indegGraph.add(j, ArrayList<String>())
                }
                if (graph[i].contains(j)) {
                    indegGraph[j].add(i)
                }
            }
        }

        let sourceSetDag = DAG<String, Unit>.builder()
        for (i in allSelected.map { it => it.srcDir.toString() }) {
            sourceSetDag.add(i, incoming: indegGraph[i].toArray(), data: ())
        }

        return Ok(CJMPSource(modulePath, mapping, sourceSetDag.finish()))
    }
}

public struct SourceSetEntry {
    SourceSetEntry(
        public let name: String,
        public let srcDir: Path,
        public let features: HashSet<Feature>,
        public let product: Bool
    ) { }
}

private func tryReadDirectory(path: Path) {
    if (!directoryExists(path.toString())) {
        throw CliFailError(tr("Error: directory '${path}' does not exist or path is too long",
            "错误：目录 '${path}' 不存在或路径过长"))
    }
    Directory.readFrom(path)
}

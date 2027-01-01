// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.config

import std.collection.*
import std.fs.*

import cjpm.util.*

// Verification of individual module configurations
public class ModuleSchemaResolved {
    public static let empty = ModuleSchemaResolved([], [])
    public ModuleSchemaResolved(
        let alwaysEnabledFeatures: Array<Node<Feature>>,
        let featureDecls: Array<Node<FeatureDecl>>,
        let sourceSetDecls: Array<Node<SourceSetDecl>>
    ) { }
}

public type ResolveMap = HashMap<String, ModuleSchemaResolved>

public class FeatureDecl {
    FeatureDecl(
        let name: Feature,
        let mapping: Array<Node<Feature>>
    ) { }
}

public class SourceSetDecl {
    SourceSetDecl(
        let name: ?String,
        let srcDir: Path,
        let features: Array<Node<Feature>>,
        let product: ?Bool
    ) { }
}

public func verifyMultiplatformPre(packageName: String, _cjmpConfig: ?CJMPConfigSchema): Result<ModuleSchemaResolved, Array<CJMPError>> {
    let config = _cjmpConfig ?? return Ok(ModuleSchemaResolved.empty)

    let alwaysEnabledFeatures = verifyFeatureArrayPre(config.pkg.value.alwaysEnabledFeatures.value)
    let featureDecls = verifyFeatureDeclarationsPre(packageName, config.feature.value)
    let sourceSetDecls = verifySourceSetsPre(config.sourceSet.value)
    combineChecks(alwaysEnabledFeatures, featureDecls, sourceSetDecls).map { fields =>
        ModuleSchemaResolved(fields[0], fields[1], fields[2])
    }
}

private func verifyFeatureDeclarationsPre(packageName: String, features: Sequence<FeatureSchema>): Result<Array<Node<FeatureDecl>>, Array<CJMPError>> {
    let desugaredFeatures: Iterator<Node<(QName, Sequence<QName>)>> = features.iterator().flatMap { node =>
        match (node.value) {
            case Single(name, mapping) => [node.map { _ => (name.value, mapping.value) }].iterator()
            case Multiple(names) => names.value.iterator().map { node => node.map { it => (it, Sequence<QName>.empty()) } }
        }
    }

    let declared = HashMap<Feature, Location>()

    let checkFeature: (Node<(QName, Sequence<QName>)>) -> Result<Node<FeatureDecl>, Array<CJMPError>> = { it =>
        let location = it.loc
        it.apply { value: (QName, Sequence<QName>) =>
            let (qname, mapping) = value
            let mappings = mapping.iterator().allResult { it: Node<QName> =>
                let location = it.loc
                it.apply { it => Feature.create(it, loc: location).arrErr() }
            }

            let featureName = Feature
                .create(qname, loc: location)
                .assert({it => !declared.contains(it)}) {
                    decl => FeatureDeclDuplicate(location, decl, declared[decl])
                }
                .assert({it => !it.isBuiltin || !(mappings.ok?.isEmpty() ?? false)}) {
                    decl => FeatureDeclWithBuiltinName(location, decl)
                }
                .assert({it => it.isBuiltin || (it.isUserDefined && it.value.get(1) == packageName)}) {
                    decl => FeatureDeclNameNotMatchPkgName(location, decl, packageName)
                }
                .inspect {d => declared[d] = location}
                .arrErr()

            combineChecks(featureName, mappings).map { fields => FeatureDecl(fields[0], fields[1]) }
        }
    }

    desugaredFeatures.iterator().allResult(checkFeature)
}

private func verifySourceSetsPre(sourceSets: Sequence<SourceSetSchema>): Result<Array<Node<SourceSetDecl>>, Array<CJMPError>> {

    let declaredFeatures = HashMap<Int64, (Location, String)>()
    let declaredName = HashMap<String, Location>()
    let declaredPath = HashMap<String, (Location, ?String)>()

    let checkSourceSet: (Node<SourceSetSchema>) -> Result<Node<SourceSetDecl>, Array<CJMPError>> = { it =>
        let location = it.loc
        it.apply { it: SourceSetSchema =>
            let name = it.name.value
            let namecheck = if (let Some(name) <- name) {
                if (declaredName.contains(name)) {
                    Err<Unit, CJMPError>(SourceSetDeclNameDuplicate(location, name, declaredName[name]))
                } else {
                    declaredName[name] = location
                    Ok<Unit, CJMPError>(())
                }
            } else {
                Ok<Unit, CJMPError>(())
            }.arrErr()

            let path = it.srcDir.value.toString()
            let pathcheck = if (declaredPath.contains(path)) {
                let (oldLoc, name) = declaredPath[path]
                Err<Unit, CJMPError>(SourceSetSrcDirDuplicate(location, name, path, oldLoc))
            } else {
                declaredPath[path] = (location, it.name.value)
                Ok<Unit, CJMPError>(())
            }.arrErr()

            let featurecheck = verifyFeatureArrayPre(it.features.value)
                .assert({ it => !declaredFeatures.contains(unorderedHash(it)) }) { v =>
                    let (oldLoc, name) = declaredFeatures[unorderedHash(v)]
                    [ SourceSetFeaturesDuplicate(location, name, oldLoc) ]
                }
                .inspect { new =>
                    let name = it.name.value.map { it => "`${it}`" } ?? it.srcDir.value.toString()
                    declaredFeatures[unorderedHash(new)] = (location, name)
                }

            combineChecks(namecheck, pathcheck, featurecheck).map { fields =>
                SourceSetDecl(it.name.value, it.srcDir.value, fields[2], it.product.value)
            }
        }
    }

    sourceSets.iterator().allResult(checkSourceSet)
}

private func verifyFeatureArrayPre(seq: Sequence<QName>): Result<Array<Node<Feature>>, Array<CJMPError>> {
    seq.iterator().allResult { it =>
        let location = it.loc
        it.apply { it => Feature.create(it, loc: location).arrErr() }
    }
}

public func verifyMultiplatformPost(modulePath: String, name: String, resolveMap: ResolveMap): Result<VerifiedModuleInfo, Array<CJMPError>> {
    let moduleConf = resolveMap[name]
    let aef = verifyFeatureArrayPost(moduleConf.alwaysEnabledFeatures, resolveMap)
    let mappings = verifyFeatureDeclsPost(moduleConf.featureDecls, resolveMap)
    let sourceSets = verifySourceSetsPost(modulePath, moduleConf.sourceSetDecls, resolveMap)

    combineChecks(aef, mappings, sourceSets).map { fields =>
        VerifiedModuleInfo(fields[0], fields[1], fields[2])
    }
}

private func verifyFeatureDeclsPost(featureDecls: Array<Node<FeatureDecl>>, resolveMap: ResolveMap): Result<FeatureMapping, Array<CJMPError>> {
    let checkFeatureDecl: (FeatureDecl) -> Result<(Feature, Array<Feature>), Array<CJMPError>> = { it =>
        let name = it.name
        verifyFeatureArrayPost(it.mapping, resolveMap).map { it => (name, it) }
    }
    featureDecls.map { it => it.value }.allResult(checkFeatureDecl)
        .map { features =>
            let builder = FeatureMapping.builder()
            for (it in features) {
                builder.addFeature(it[0], it[1])
            }
            builder.finish()
        }
}

private type SourceSetTuple = (?String, Path, HashSet<Feature>, ?Bool)
private func verifySourceSetsPost(modulePath: String, sourceSetDecls: Array<Node<SourceSetDecl>>, resolveMap: ResolveMap): Result<SourceLocations, Array<CJMPError>> {
    let resolvedPaths = HashMap<String, Location>()
    let checkIndividualSourceSet: (Node<SourceSetDecl>) -> Result<Node<SourceSetTuple>, Array<CJMPError>> = { it =>
        let location = it.loc
        it.apply { it: SourceSetDecl =>
            let features = verifyFeatureArrayPost(it.features, resolveMap).map { it => it |> collectHashSet }
            let envreplaced = replaceEnvVars(it.srcDir.toString())
            let srcdircheck = safeCheckResult(envreplaced)
                .assert({ it => directoryExists(getPath(modulePath, it)) }) { it =>
                    tr("directory '${getPath(modulePath, it)}' does not exist or path is too long",
                        "目录 '${getPath(modulePath, it)}' 不存在或路径过长")
                }
                .assert({ it => checkParentDir(modulePath, Path(modulePath).join(it).toString()) }) { _ =>
                    tr("source set cannot be declared outside of module path `${canonicalize(Path(modulePath))}`",
                        "源集不能声明在模块路径 `${canonicalize(Path(modulePath))}` 之外")
                }
                .inspect { newPath => resolvedPaths[newPath.toString()] = location }
                .map { path => Path(path) }
                .mapErr { err => [ErrorWrapper(location, err)] }
            let name = it.name.apply { it => safeCheckResult(it) }.mapErr { err => [ ErrorWrapper(location, err) ] }
            let product = it.product
            combineChecks(name, features, srcdircheck).map { fields =>
                let (id, required, path) = fields
                (id, path, required, product)
            }
        }
    }

    sourceSetDecls.allResult(checkIndividualSourceSet)
        .flatMap { it => checkNoOverlappingSourceSets(resolvedPaths, it) }
        .flatMap(constructSourceLocations)
}

private func verifyFeatureArrayPost(array: Array<Node<Feature>>, resolveMap: ResolveMap): Result<Array<Feature>, Array<CJMPError>> {
    let checkFeature: (Node<Feature>) -> Result<Feature, CJMPError> = { it: Node<Feature> =>
        let location = it.loc
        let value = it.value
        assertion { value.isUserDefined || value.isBuiltin }

        let depName = value.depName ?? return Ok(value)
        if (let Some(module) <- resolveMap.get(depName)) {
            let declaredFeatures = module.featureDecls.iterator().map { it => it.value.name } |> collectHashSet
            if (!declaredFeatures.contains(value)) {
                return Err(FeatureIsNotDeclared(location, value, depName))
            } else {
                return Ok(value)
            }
        } else { return Ok(value) }
    }

    array.iterator().allResult { it => checkFeature(it).arrErr() }
}

private func checkNoOverlappingSourceSets(paths: HashMap<String, Location>, decls: Array<Node<SourceSetTuple>>): Result<Array<Node<SourceSetTuple>>, Array<CJMPError>> {
    let errors = ArrayList<CJMPError>()
    for ((parent, parentLoc) in paths) {
        for ((child, childLoc) in paths where parent != child) {
            if (checkParentDir(parent, child)) {
                errors.add(ErrorWrapper(childLoc, tr("source set is declared inside of another source set `${parentLoc}`",
                    "源集声明在另一个源集 `${parentLoc}` 内部")))
            }
        }
    }

    if (errors.size != 0) {
        return Err(errors.toArray())
    } else { return Ok((decls)) }
}

private func constructSourceLocations(sourceSets: Array<Node<SourceSetTuple>>): Result<SourceLocations, Array<CJMPError>> {
    let sourceSetsMap = HashMap<String, Node<SourceSetTuple>>()

    let graph = HashMap<String, HashSet<String>>()
    let indegree = HashMap<String, Int64>()
    let outdegree = HashMap<String, Int64>()

    for (sourceSet in sourceSets) {
        let srcDir = sourceSet.value[1].toString()
        sourceSetsMap[srcDir] = sourceSet
        graph[srcDir] = HashSet()
        indegree[srcDir] = 0
        outdegree[srcDir] = 0
    }

    for (from in sourceSetsMap.keys()) {
        for (to in sourceSetsMap.keys() where from != to) {
            let fromFeatures = sourceSetsMap[from].value[2]
            let toFeatures = sourceSetsMap[to].value[2]
            // from less specific to more specific
            if (toFeatures.contains(all: fromFeatures)) {
                graph[from].add(to)
                indegree[to] = indegree[to] + 1
                outdegree[from] = outdegree[from] + 1
            }
        }
    }

    // Transitive reduction
    for (i in graph.keys()) {
        for (j in graph.keys()) {
            if (graph[i].contains(j)) {
                for (k in graph.keys() where k != i && k != j) {
                    if (graph[i].contains(k) && graph[k].contains(j)) {
                        indegree[j]--
                        graph[i].remove(j)
                    }
                }
            }
        }
    }

    let starts = indegree.iterator().filterMap { it =>
        if (it[1] == 0) {
            let node = sourceSetsMap[it[0]]
            let name = node.value[0] ?? node.value[1].toString()
            (node.loc, name)
        } else { None<(Location, String)> }
    } |> collectArray

    if (starts.size > 1) {
        return Err([ MultipleEntrySourceSets(starts) ])
    }

    let toposort = ArrayList<String>()
    let queue = ArrayDeque<String>()
    for (from in graph.keys() where indegree[from] == 0) {
        queue.addLast(from)
    }
    while (let Some(from) <- queue.removeFirst()) {
        toposort.add(from)
        for (to in graph[from]) {
            indegree[to]--
            if (indegree[to] == 0) {
                queue.addLast(to)
            }
        }
    }

    assertion { toposort.size == graph.size } // No cyclic source set should occur

    let mapping = HashMap<String, SourceSetEntry>()
    let sourceSetEntries = toposort.iterator().map { it =>
        let (name, srcDir, features, product) = sourceSetsMap[it].value
        let ssname = name ?? srcDir.toString()
        let isProduct = if (outdegree[it] == 0) {
            if (let Some(false) <- product) {
                eprintln(tr("Warning: source set `${ssname}` is most specific and is always product, `product = false` is ignored",
                    "警告：源集 `${ssname}` 最为具体，始终作为产物，`product = false` 将被忽略"))
            }
            true
        } else { product ?? false }
        let result = SourceSetEntry(ssname, srcDir, features, isProduct)
        mapping[it] = result
        result
    } |> collectArray

    return Ok(SourceLocations(graph, mapping, sourceSetEntries))
}

// Verifying command-line passed options
public func verifyCliEnabledFeatures(array: Array<Feature>, resolveMap: ResolveMap): Result<Array<Feature>, Array<CJMPError>> {
    let checkFeature: (Feature) -> Result<Feature, CJMPError> = { value: Feature =>
            assertion { value.isUserDefined || value.isBuiltin }
            let depName = value.depName ?? return Ok(value)
            if (let Some(module) <- resolveMap.get(depName)) {
                let declaredFeatures = module.featureDecls.iterator().map { it => it.value.name } |> collectHashSet
                if (!declaredFeatures.contains(value)) {
                    return Err(FeatureIsNotDeclared(None, value, depName))
                } else {
                    return Ok(value)
                }
            } else { return Ok(value) }
        }

    array.iterator().allResult({ it => checkFeature(it).arrErr() })
}

// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.config

import std.collection.*

import cjpm.util.*

// Error handling, pretty-printing and utils
public enum CJMPError <: ToString {
    | TypeError(Location, String)
    | MissingFieldError(Location, String)
    | MultipleAlternativesError(Location, Array<Array<CJMPError>>)
    | FeatureDeclDuplicate(Location, Feature, Location)
    | FeatureDeclWithBuiltinName(Location, Feature)
    | FeatureDeclNameNotMatchPkgName(Location, Feature, String)
    | SourceSetDeclNameDuplicate(Location, String, Location)
    | SourceSetSrcDirDuplicate(Location, ?String, String, Location)
    | SourceSetFeaturesDuplicate(Location, String, Location)
    | FeatureIsNotDeclared(?Location, Feature, String)
    | MultipleEntrySourceSets(Array<(Location, String)>)
    | FeatureParseError(?Location, QName)
    | ErrorWrapper(?Location, String)

    public func toString(): String {
        match (this) {
            case TypeError(loc, expectedType) =>
                PrettyPrinter.printInternal(loc, tr("field type error. Expected type is `${expectedType}`",
                    "字段类型错误，应为 `${expectedType}` 类型"))
            case MissingFieldError(loc, expectedType) =>
                PrettyPrinter.printInternal(loc, tr("field not found. Expected type is `${expectedType}`",
                    "找不到字段，应为 `${expectedType}` 类型"))
            case MultipleAlternativesError(loc, alternatives) =>
                let sb = StringBuilder()
                sb.append(tr("failed to parse `${loc}`:\n", "解析 `${loc}` 失败：\n"))
                for ((alt, errs) in alternatives.iterator().enumerate()) {
                    sb.append(tr("  alternative ${alt + 1}:\n", "  候选 ${alt + 1}：\n"))
                    for (err in errs) {
                        sb.append("    ${err}\n")
                    }
                }
                sb.toString()
            case FeatureDeclDuplicate(loc, decl, origLoc) =>
                PrettyPrinter.printInternal(loc, tr("feature `${decl}` was already declared at `${origLoc}`",
                    "特性 `${decl}` 已在 `${origLoc}` 处声明"))
            case FeatureDeclWithBuiltinName(loc, decl) =>
                PrettyPrinter.printInternal(loc, tr("cannot declare feature with the name of a builtin `${decl}` without specifying mapping",
                    "未指定映射时，不能声明与内置特性 `${decl}` 同名的特性"))
            case FeatureDeclNameNotMatchPkgName(loc, decl, packageName) =>
                PrettyPrinter.printInternal(loc, tr("The name of feature declaration `${decl}` should start with `user.${packageName}.`",
                    "声明的特性名 `${decl}` 应以 `user.${packageName}.` 开头") )
            case SourceSetDeclNameDuplicate(loc, name, origLoc) =>
                PrettyPrinter.printInternal(loc, tr("source set with the same name `${name}` is declared at `${origLoc}`",
                    "同名源集 `${name}` 已在 `${origLoc}` 处声明"))
            case SourceSetSrcDirDuplicate(loc, maybeName, path, origLoc) =>
                let name = if (let Some(name) <- maybeName) { " `${name}`"} else { "" }
                PrettyPrinter.printInternal(loc, tr("source set${name} with the same src-dir `${path}` is declared at `${origLoc}`",
                    "src-dir 同为 `${path}` 的源集${name} 已在 `${origLoc}` 处声明"))
            case SourceSetFeaturesDuplicate(loc, name, origLoc) =>
                PrettyPrinter.printInternal(loc, tr("source set ${name} with the same features is declared at `${origLoc}`",
                    "特性相同的源集 ${name} 已在 `${origLoc}` 处声明"))
            case FeatureIsNotDeclared(loc, feature, depName) => PrettyPrinter.printInternal(loc, tr("feature `${feature}` is not declared by dependency `${depName}`",
                "依赖 `${depName}` 未声明特性 `${feature}`"))
            case MultipleEntrySourceSets(locations) =>
                let sb = StringBuilder()
                sb.append(tr("Error: multiple entry source sets, only one is allowed.\n",
                    "错误：存在多个入口源集，只允许一个。\n"))
                for ((loc, name) in locations) {
                    sb.append("    `${loc}`: ${name}\n")
                }
                sb.toString()
            case FeatureParseError(loc, qname) =>
                PrettyPrinter.printInternal(loc, tr("feature `${qname}` should be either builtin (like `${Feature.OS_LINUX}`) or start with `user.packageName.`",
                    "特性 `${qname}` 应为内置特性（如 `${Feature.OS_LINUX}`），或以 `user.packageName.` 开头"))
            case ErrorWrapper(loc, message) => PrettyPrinter.printInternal(loc, message)
        }
    }
}

public struct SourceLocationsPrinter <: ToString {
    SourceLocationsPrinter(
        private let sourceLocations: Array<CJMPPackageInfo>,
        private let features: Iterable<Feature>,
        private let project!: ?String = None
    ) {}

    public init(source: CJMPSource, features: Iterable<Feature>, project!: ?String = None) {
        this.sourceLocations = source._sources
        this.features = features
        this.project = project
    }

    public func toString() {
        let sb = StringBuilder()

        if (let res <- (features |> collectString(delimiter: ", ")) && !res.isEmpty()) {
            sb.append(tr("Enabled features: { ${res} }\n", "已启用的特性：{ ${res} }\n"))
        } else { sb.append(tr("Enabled features: { }\n", "已启用的特性：{ }\n"))}

        if (let Some(projectName) <- project) {
            sb.append(tr("Source code locations for the multiplatform dependency `${projectName}`:",
                "多平台依赖 `${projectName}` 的源码位置："))
        } else {
            sb.append(tr("Source code locations for the current multiplatform project:",
                "当前多平台项目的源码位置："))
        }
        sb.append('\n')
        sb.append('\n')
        for (source in sourceLocations) {
            sb.append("${SourcesPrinter(source)}")
        }
        sb.toString()
    }
}

private struct SourcesPrinter <: ToString {
    SourcesPrinter(private let source: CJMPPackageInfo) {}

    public func toString(): String {
        let productStr = if (source.product) { tr("; product", "；产物") } else { "" }
        let featuresStr = if (source.features.size == 0) { tr("features: <none>", "特性：<无>") } else { tr("features: ${source.features |> collectString(delimiter: ", ")}",
            "特性：${source.features |> collectString(delimiter: ", ")}") }
        "  ${source.srcDir}  [${featuresStr}${productStr}]\n"
    }
}

public class PrettyPrinter {
    static func printInternal(location: ?Location, message: String): String {
        if (let Some(loc) <- location) {
            tr("Error at `${loc}`: ${message}", "`${loc}` 处出错：${message}")
        } else {
            message
        }
    }
}

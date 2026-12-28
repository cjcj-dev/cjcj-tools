// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.config

import cjpm.toml.*
import cjpm.util.tr
import std.collection.*
import std.regex.Regex
import std.sort.sort
import stdx.serialization.serialization.*

// The generic TOML-to-DataModel conversion represents dates as strings. Reject them
// before conversion so only actual string literals can become paths, IDs or options.
func checkPluginLiterals(value: TomlValue, field: String): Unit {
    match (value) {
        case table: TomlObject =>
            for ((key, item) in table.value) { checkPluginLiterals(item, "${field}.${key}") }
        case items: TomlArray =>
            for (item in items.value) { checkPluginLiterals(item, field) }
        case _: TomlString | _: TomlBoolean | _: TomlInteger | _: TomlFloat => ()
        case _ => throw Exception(tr("Invalid date or time in '${field}'", "'${field}' 中不允许日期或时间"))
    }
}

public func validPluginTarget(target: String): Bool {
    target == "native" || target == "wasm"
}

private func pluginString(value: DataModel, field: String): String {
    if (let Some(s) <- (value as DataModelString) && !s.getValue().isEmpty()) {
        return s.getValue()
    }
    throw Exception(tr("'${field}' must be a nonempty string", "'${field}' 必须是非空字符串"))
}

private func pluginTable(value: DataModel, field: String): DataModelStruct {
    (value as DataModelStruct) ?? throw Exception(tr("'${field}' must be a table", "'${field}' 必须是表"))
}

private func pluginTarget(value: DataModel, field: String): String {
    let target = pluginString(value, field)
    if (!validPluginTarget(target)) {
        throw Exception(tr("'${field}' must be 'native' or 'wasm'", "'${field}' 必须为 'native' 或 'wasm'"))
    }
    target
}

private func checkPluginKey(key: String, field: String): Unit {
    if (key.isEmpty() || key == "." || key == ".." || Regex("[^a-zA-Z0-9_.-]").find(key).isSome()) {
        throw Exception(tr("Invalid '${field}' name '${key}', expected letters, digits, '_', '.' or '-'",
            "'${field}' 名称 '${key}' 无效，应使用英文字母、数字、'_'、'.' 或 '-'"))
    }
}

func parsePluginPackage(pkg: Package, fields: DataModelStruct): Unit {
    for (entry in fields.getFields() where ["plugin-id", "plugin-target"].contains(entry.getName())) {
        let key = entry.getName()
        if (pkg.outputType != CompilerPlugin) {
            throw Exception(tr("'package.${key}' requires output-type = 'compiler-plugin'",
                "'package.${key}' 要求 output-type 为 'compiler-plugin'"))
        }
        if (key == "plugin-id") {
            let id = pluginString(entry.getData(), "package.plugin-id")
            checkPluginKey(id, "package.plugin-id")
            pkg.pluginId = id
        } else {
            pkg.pluginTarget = pluginTarget(entry.getData(), "package.plugin-target")
        }
    }
}

public class CompilerPluginConfig {
    public let source = DepInfo()
    public var artifact: ?String = None
    public var target: ?String = None
    public var id: ?String = None
    public var enabled = true
    public let applyTo = ArrayList<String>()
    public let options = HashMap<String, String>()

    public func matches(moduleName: String, packageName: String): Bool {
        enabled && (applyTo.isEmpty() || applyTo.iterator().any { pattern =>
            pattern == moduleName || pattern == packageName ||
                (pattern.endsWith(".*") && packageName.startsWith(pattern.removeSuffix("*")))
        })
    }

    public func arguments(path: String, defaultId: String): ArrayList<String> {
        let args = ArrayList<String>()
        if (!enabled) { return args }
        args.add(all: ["--plugin", path])
        let keys = options.keys().toArray()
        sort(keys)
        for (key in keys) {
            args.add(all: ["--plugin-option", "${id ?? defaultId}:${key}=${options[key]}"])
        }
        args
    }

    private func parseOptions(table: DataModelStruct, field: String): Unit {
        for (entry in table.getFields()) {
            let key = entry.getName()
            checkPluginKey(key, field)
            options[key] = match (entry.getData()) {
                case s: DataModelString => s.getValue()
                case b: DataModelBool => b.getValue().toString()
                case i: DataModelInt => i.getValue().toString()
                case _ => throw Exception(tr("'${field}.${key}' must be a string, boolean or integer",
                    "'${field}.${key}' 必须是字符串、布尔值或整数"))
            }
        }
    }

    func parse(name: String, table: DataModelStruct): Unit {
        let prefix = "compiler-plugins.${name}"
        var sources = 0
        var refs = 0
        for (entry in table.getFields()) {
            let key = entry.getName()
            let field = "${prefix}.${key}"
            let value = entry.getData()
            if (["path", "git", "artifact", "wasm"].contains(key)) { sources++ }
            if (["tag", "branch", "commitId"].contains(key)) { refs++ }
            match (key) {
                case "path" => source.path = pluginString(value, field)
                case "git" => source.git = pluginString(value, field)
                case "tag" => source.tag = pluginString(value, field)
                case "branch" => source.branch = pluginString(value, field)
                case "commitId" => source.commitId = pluginString(value, field)
                case "artifact" | "wasm" =>
                    let path = pluginString(value, field)
                    if (!path.endsWith(".wasm") && (key == "wasm" ||
                        !(path.endsWith(".so") || path.endsWith(".dll") || path.endsWith(".dylib")))) {
                        throw Exception(tr("Invalid compiler plugin file '${path}' for '${field}'",
                            "'${field}' 的编译器插件文件 '${path}' 无效"))
                    }
                    artifact = path
                case "id" =>
                    let pluginId = pluginString(value, field)
                    checkPluginKey(pluginId, field)
                    id = pluginId
                case "target" => target = pluginTarget(value, field)
                case "enabled" =>
                    let flag = (value as DataModelBool) ?? throw Exception(tr("'${field}' must be a boolean",
                        "'${field}' 必须是布尔值"))
                    enabled = flag.getValue()
                case "options" => parseOptions(pluginTable(value, field), field)
                case "apply-to" =>
                    let seq = (value as DataModelSeq) ?? throw Exception(tr("'${field}' must be an array of strings",
                        "'${field}' 必须是字符串数组"))
                    for (item in seq.getItems()) { applyTo.add(pluginString(item, field)) }
                case _ => throw Exception(tr("Unknown compiler plugin field '${field}'", "未知编译器插件字段 '${field}'"))
            }
        }
        if (sources != 1) {
            throw Exception(tr("'${prefix}' requires exactly one source (path, git, artifact or wasm)",
                "'${prefix}' 必须且只能指定一个来源（path、git、artifact 或 wasm）"))
        }
        if (refs > 1 || (refs > 0 && source.git.isNone())) {
            throw Exception(tr("'${prefix}' accepts at most one of tag, branch or commitId with git only",
                "'${prefix}' 仅 git 来源可指定 tag、branch 或 commitId 之一"))
        }
        if (target.isSome() && artifact.isSome()) {
            throw Exception(tr("'${prefix}.target' requires path or git", "'${prefix}.target' 需要 path 或 git 来源"))
        }
    }
}

func parseCompilerPlugins(value: DataModel): HashMap<String, CompilerPluginConfig> {
    let result = HashMap<String, CompilerPluginConfig>()
    if (value is DataModelNull) { return result }
    for (entry in pluginTable(value, "compiler-plugins").getFields()) {
        let name = entry.getName()
        checkPluginKey(name, "compiler-plugins")
        let plugin = CompilerPluginConfig()
        plugin.parse(name, pluginTable(entry.getData(), "compiler-plugins.${name}"))
        result[name] = plugin
    }
    result
}

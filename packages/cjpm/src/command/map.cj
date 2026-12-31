// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.command

import std.collection.*
import std.convert.*
import cjpm.implement.*
import cjpm.util.tr

let MAP_LONG_OPTION: Array<String> = ["json", "cycles", "hotspots", "no-tests", "package=", "limit="]
let MAP_SHORT_OPTION: String = "p:"
let MAP_VALUE_OPTIONS = ["-p", "--package", "--limit"]

let MAP_USAGE: String = """
Generate an agent-first codebase map (module graph, cycles, symbol index, hotspots)

Usage:
  cjpm map [option]

Available options:
  -h, --help                  help for map
  --lang <auto|zh|en>         language of cjpm messages (default: auto)
  --json                      emit machine-readable JSON output
  --cycles                    detect and display package dependency cycles (Tarjan SCC)
  --hotspots                  display hotspot rankings (largest/complex symbols and coupled packages)
  --limit <N>                 maximum entries per hotspot ranking (default: 10)
  -p, --package <value>       filter map output to a package or package prefix
  --no-tests                  exclude *_test.cj source files"""

let MAP_USAGE_ZH: String = """
生成面向智能体的代码库拓扑图（模块依赖图、循环检测、符号索引与热点排行）

用法：
  cjpm map [选项]

可用选项：
  -h, --help                  显示 map 的帮助信息
  --lang <auto|zh|en>         cjpm 消息的语言（默认：auto）
  --json                      输出机器可读的 JSON 格式
  --cycles                    使用 Tarjan SCC 检测并显示包循环依赖
  --hotspots                  显示热点排行（最大/最复杂符号及高耦合包）
  --limit <N>                 每项热点排行的最大条目数（默认：10）
  -p, --package <value>       仅输出指定包或包前缀的映射信息
  --no-tests                  排除 *_test.cj 测试源码文件"""

class MapCommand <: Handle {
    init(args: Array<String>) {
        this.cmdName = args[0]
        this.arguments = args[1..]
        this.shortOptionSpec = MAP_SHORT_OPTION
        this.longOptionSpecs = MAP_LONG_OPTION
    }

    public override func printHelp(): Unit {
        println(tr(MAP_USAGE, MAP_USAGE_ZH))
        return
    }

    public override func printPass(): Unit {
        return
    }

    private func handleLimit(argMap: HashMap<String, String>, mapConfig: MapConfig): Bool {
        let (limitStr, limitFlag) = getArgValue(argMap, "--limit")
        if (!limitFlag) {
            return true
        }
        try {
            let parsed = Int64.parse(limitStr)
            if (parsed <= 0) {
                eprintln(tr("Error: the 'limit' option requires a positive integer argument",
                    "错误：选项 'limit' 需要一个正整数参数"))
                return false
            }
            mapConfig.limit = parsed
            return true
        } catch (_: Exception) {
            eprintln(tr("Error: the 'limit' option requires a positive integer argument",
                "错误：选项 'limit' 需要一个正整数参数"))
            return false
        }
    }

    public override func handleCommand(): Bool {
        let (argMap, unparseArgs) = getParseOption(this.arguments, MAP_SHORT_OPTION, MAP_LONG_OPTION)
        let mapConfig = MapConfig()
        mapConfig.isJson = getBoolOption(argMap, "--json")
        mapConfig.showCycles = getBoolOption(argMap, "--cycles")
        mapConfig.showHotspots = getBoolOption(argMap, "--hotspots")
        mapConfig.noTests = getBoolOption(argMap, "--no-tests")
        mapConfig.filterPkg = getArgValue(argMap, "-p", "--package")[0]

        if (!handleLimit(argMap, mapConfig)) {
            return false
        }

        if (unparseArgs.size != 0) {
            for (val in MAP_VALUE_OPTIONS) {
                if (unparseArgs.contains(val)) {
                    eprintln(tr("Error: the '${val}' option needs a value",
                        "错误：选项 '${val}' 需要一个值"))
                    return false
                }
            }
            eprintln(tr("Error: unknown command '${unparseArgs[0]}' for cjpm map",
                "错误：cjpm map 不支持命令 '${unparseArgs[0]}'"))
            return false
        }

        return doMap(mapConfig)
    }
}

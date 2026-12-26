// Copyright (c) Huawei Technologies Co., Ltd. 2025-2026. All rights reserved.
// Licensed under Apache-2.0 with Runtime Library Exception.
package cjprof
import std.collection.*
import std.fs.File

func help(): Unit {
    println(tr("Usage: cjprof [--help] [--lang <auto|zh|en>] COMMAND [ARGS]\n\nThe supported commands are:\n  -v        Print version of cjprof\n  heap      Dump heap into a dump file or analyze the heap dump file\n  record    Run a command and record its profile data into data file\n  report    Read profile data file and display the profile",
        "用法：cjprof [--help] [--lang <auto|zh|en>] 命令 [参数]\n\n支持的命令：\n  -v        打印 cjprof 的版本\n  heap      将堆转储到文件，或分析堆转储文件\n  record    运行命令并将其性能剖析数据记录到数据文件\n  report    读取性能剖析数据文件并显示剖析结果"))
}
func heapHelp(): Unit {
    println(tr("Usage: cjprof heap [options]\n  -d, --dump PID         request live runtime heap dump\n  -o, --output FILE      dump destination (default cjprof.data)\n  -i, --input FILE       input dump file (default cjprof.data)\n  -t, --show-thread      show threads and stacks\n  --show-reference[=NAMES] show outgoing references, names separated by ;\n  --incoming-reference   show incoming references\n  -D, --depth N          maximum reference depth (default 10)\n  -V, --verbose          parser information\n  --json                 structured heap analysis",
        "用法：cjprof heap [选项]\n  -d, --dump PID         请求转储运行中进程的堆\n  -o, --output FILE      转储目标文件（默认 cjprof.data）\n  -i, --input FILE       输入的转储文件（默认 cjprof.data）\n  -t, --show-thread      显示线程和栈\n  --show-reference[=NAMES] 显示出引用，名称以 ; 分隔\n  --incoming-reference   显示入引用\n  -D, --depth N          最大引用深度（默认 10）\n  -V, --verbose          解析器信息\n  --json                 结构化堆分析"))
}
func heap(args: Array<String>): Int64 {
    var input = "cjprof.data"; var output = "cjprof.data"; var pid: Int32 = 0
    var threads = false; var refs = false; var incoming = false; var verbose = false; var json = false
    var http = false; var port: UInt16 = 8080
    var names = ""; var depth: Int64 = 10
    let parsed=parseCli(args,[CliSpec("depth","D",1),CliSpec("dump","d",1),CliSpec("dump-report","",2),
        CliSpec("help","h",0),CliSpec("incoming-reference","",0),CliSpec("input","i",1),CliSpec("output","o",1),
        CliSpec("show-reference","",2),CliSpec("show-thread","t",0),CliSpec("verbose","V",0),CliSpec("legacy-r","r",2),CliSpec("json","",0)])
    if(!parsed.operands.isEmpty()) { throw IllegalArgumentException(tr("unexpected heap operand ${parsed.operands[0]}",
        "heap 命令不接受的参数 ${parsed.operands[0]}")) }
    for(option in parsed.options) {
        let value=option.value ?? ""
        match(option.name) {
            case "help" => heapHelp(); return 0
            case "input" => input=value
            case "output" => output=value
            case "dump" => let id=cliPositive(value); if(id>2147483647) { throw IllegalArgumentException(tr("Invalid pid",
                "无效的 pid")) }; pid=Int32(id)
            case "depth" =>
                try { let d=cliPositive(value); if(d>2147483647) { throw IllegalArgumentException("depth") }; depth=Int64(d) }
                catch(_: Exception) { println(tr("warning: Invalid depth value, use the default value (${depth}).",
                    "警告：无效的深度值，使用默认值（${depth}）。")) }
            case "show-thread" => threads=true
            case "show-reference" => refs=true; names=value
            case "incoming-reference" => incoming=true
            case "verbose" => verbose=true
            case "json" => json=true
            case "dump-report" =>
                http=true
                if(option.value.isSome()) { try { let p=cliPositive(value); if(p<=65535) { port=UInt16(p) } } catch(_: Exception) {} }
            case _ => throw IllegalArgumentException(tr("unsupported heap option ${option.name}",
                "heap 命令不支持的选项 ${option.name}"))
        }
    }
    if (pid != 0) { return dumpHeap(pid,output) }
    if (http) {
        var cached: Option<Analysis> = None
        try { cached = ProfileCache.load(input); println("DatabaseCache::load: ${input}.cjprof.db") } catch (_: Exception) { }
        let a = if (let Some(hit) <- cached) { hit } else {
            let bytes = File.readFrom(input)
            let profile = Profile(); profile.parse(bytes)
            let fresh = Analysis(profile)
            try { ProfileCache.save(input, fresh, UInt64(bytes.size), ProfileCache.fingerprint(bytes)); println("Cache save done: ${input}.cjprof.db") }
            catch (e: Exception) { println(tr("warning: cache save failed: ${e.message}",
                "警告：保存缓存失败：${e.message}")) }
            fresh
        }
        startHttp(a, port); return 0
    }
    let p = Profile.load(input)
    let a = Analysis(p)
    if (json) { println(a.json()); return 0 }
    if (verbose) { println("[PROFILE] version=${p.version} idSize=${p.idSize} objects=${a.nodes.size}") }
    if (!threads && !refs) { a.showObjects() }
    if (threads) { a.showThreads() }
    if (refs) { a.showReferences(names, depth, incoming) }
    return 0
}
main(arguments: Array<String>): Int64 {
    let args = extractLocaleOption(arguments) ?? return 1
    try {
        if (args.isEmpty()) { help(); return 0 }
        match (args[0]) {
            case "-v" | "--version" => println("Cangjie Profile: 1.3.0-alpha.08"); return 0
            case "heap" => return heap(args)
            case "report" => return report(args)
            case "record" => return record(args)
            case _ => help(); return 0
        }
    } catch (e: Exception) { println(tr("error: ${e.message}", "错误：${e.message}")); return 1 }
}

package cjpm.command

import cjpm.implement.doShow
import cjpm.util.tr

class ShowCommand <: Handle {
    init(args: Array<String>) {
        cmdName = args[0]
        arguments = args[1..]
        longOptionSpecs = ["sig", "callers", "json", "no-tests"]
    }

    public override func printHelp(): Unit {
        println(tr("""
Find declarations by name, Type.member or package-qualified name.

Usage:
  cjpm show <symbol> [option]

Available options:
  -h, --help                  help for show
  --lang <auto|zh|en>         language of cjpm messages (default: auto)
  --sig                       print signatures without location prefixes
  --callers                   include possible call sites by name (no type resolution)
  --json                      emit definitions and requested callers as JSON
  --no-tests                  exclude *_test.cj source files""", """
按名称、类型.成员或包限定名查找声明。

用法：
  cjpm show <符号> [选项]

可用选项：
  -h, --help                  显示 show 的帮助信息
  --lang <auto|zh|en>         cjpm 消息的语言（默认：auto）
  --sig                       仅显示签名，不显示位置前缀
  --callers                   按名称显示可能的调用位置（不解析类型）
  --json                      以 JSON 格式输出定义和所请求的调用位置
  --no-tests                  排除 *_test.cj 测试源码文件"""))
    }

    public override func printPass(): Unit {}

    public override func handleCommand(): Bool {
        let (options, names) = getParseOption(arguments, shortOptionSpec, longOptionSpecs)
        if (names.size != 1 || names[0].trimAscii().isEmpty() || names[0].startsWith("-")) {
            eprintln(tr("Usage: cjpm show <symbol> [--sig] [--callers] [--json] [--no-tests]",
                "用法：cjpm show <符号> [--sig] [--callers] [--json] [--no-tests]"))
            return false
        }
        return doShow(names[0], getBoolOption(options, "--sig"), getBoolOption(options, "--callers"),
            getBoolOption(options, "--json"), getBoolOption(options, "--no-tests"))
    }
}

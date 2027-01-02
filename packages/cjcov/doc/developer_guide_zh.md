# 仓颉覆盖率工具开发者指南

## 开源项目介绍

`cjcov (Cangjie Coverage)` 仓颉覆盖率工具是一款基于仓颉语言编程规范开发的代码覆盖率工具。其整体技术架构如图所示：

![cjcov架构设计图](../figures/cjcov_architecture.jpg)

## 构建

环境配置和安装步骤见[仓库说明](../../../README_zh.md)。工具专用参数由 [build.mjs](../build/build.mjs) 解析。

## API 和配置说明

### 命令介绍

使用命令行操作 `cjcov [option] file [option] file`

`cjcov` 直接读取仓颉编译器生成的小端 `B11*` 格式 `.gcno` 文件及同目录下的同名 `.gcda` 文件，无需外部转换工具。缺少 `.gcda` 时按未执行统计；格式或校验信息不匹配时报告错误。`--keep` 将本次生成的 `.gcov` 文件保存在输出目录的 `cjcov_logs` 独立子目录中。

`cjcov -h` 获取帮助信息，选项介绍如下：

```text
Usage: cjcov [options]

A tool used to summarize the coverage in html reports.

Options:
  -v, --version                 Print the version number, then exit.
  -h, --help                    Show this help message, then exit.
  -r ROOT, --root=ROOT          The root directories of your source files, defaults to '.', the current directory.
                                File names are reported relative to this root.
  -o OUTPUT, --output=OUTPUT    The output directories of html reports, defaults to '.', the current directory.
  -b, --branches                Report the branch coverage. (It is an experimental feature and may generate imprecise branch coverage.)
  --verbose                     Print some detail messages, including parsing data for the gcov file.
  --html-details                Generate html reports for each source file.
  -x, --xml                     Generate a xml report.
  -j, --json                    Generate a json report.
  -k, --keep                    Keep gcov files after processing.
  -s SOURCE, --source=SOURCE    The directories of cangjie source files.
  -e EXCLUDE, --exclude=EXCLUDE
                                The cangjie source files starts with EXCLUDE will not be showed in coverage reports.
  -i INCLUDE, --include=INCLUDE
                                The cangjie source files starts with INCLUDE will be showed in coverage reports.
```

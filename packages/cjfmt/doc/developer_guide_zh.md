# 仓颉格式化工具开发者指南

## 系统架构

`cjfmt (Cangjie Formatter)` 仓颉格式化工具是一款专为仓颉语言设计的代码格式化工具。`cjfmt` 支持自动调整代码缩进、空格与换行，帮助开发者轻松维护整洁、统一的代码风格。其整体技术架构如图所示：

![cjfmt架构设计图](../figures/cjfmt架构.jpg)

如架构图所示，`cjfmt` 整体架构如下：

- 命令行参数管理：`cjfmt` 的命令参数处理模块，支持通过命令完成文件级源码格式化、目录级源码格式化、片段代码格式化，同时支持格式化风格配置以及格式化结果的输出等;

- 配置管理：用户可通过配置文件 `cangjie-format.toml` 进行格式化风格配置，包括缩进宽度、行宽限制、换行风格等；

- 输入模块：处理代格式化源码的输入，可接收源码目录、源码文件、源码片段输入，并将输入转发给格式化模块进行处理；

- 源码编译：调用仓颉编译器的前端能力完成待格式化源码的词法分析与语法分析，并完成AST（对应的抽象语法树）的构建;

- 格式化：遍历AST节点，并生成嵌套表示的中间结构，基于格式化策略对中间结构完成相关处理和向目标源码的转换；

- 输出模块：处理格式化源码的输出，支持覆写输入文件或输出到新的目录或文件。

## 构建

环境配置和安装步骤见[仓库说明](../../../README_zh.md)。工具专用参数由 [build.mjs](../build/build.mjs) 解析。

在仓库根目录指定同一编译器前端的模块、静态库和运行时配置对象。

```sh
node build.mjs build --tool cjfmt --build-root "$work" -- \
  --frontend-cjo "$frontend/target/release" --frontend-lib "$frontend/target/release" \
  --frontend-native "$frontend/runtime_shim/cjc_runtime_config.o"
node build.mjs install --tool cjfmt --build-root "$work" --prefix "$work/formatter"
```

## API 和配置说明

### 命令介绍

使用命令行操作 `cjfmt [option] file [option] file`

`cjfmt -h` 帮助信息，选项介绍

```text
Usage:
     cjfmt -f fileName [-o fileName] [-l start:end]
     cjfmt -d fileDir [-o fileDir]
Options:
   -h            Show usage
                     eg: cjfmt -h
   -v            Show version
                     eg: cjfmt -v
   -f            Specifies the file in the required format. The value can be a relative path or an absolute path.
                     eg: cjfmt -f test.cj
   -d            Specifies the file directory in the required format. The value can be a relative path or an absolute path.
                     eg: cjfmt -d test/
   -o <value>    Output. If a single file is formatted, '-o' is followed by the file name. Relative and absolute paths are supported;
                 If a file in the file directory is formatted, a path must be added after -o. The path can be a relative path or an absolute path.
                     eg: cjfmt -f a.cj -o ./fmta.cj
                     eg: cjfmt -d ~/testsrc -o ./testout
   -c <value>    Specify the format configuration file, Relative and absolute paths are supported.
                 If the specified configuration file fails to be read, cjfmt will try to read the default configuration file in CANGJIE_HOME
                 If the default configuration file also fails to be read, will use the built-in configuration.
                     eg: cjfmt -f a.cj -c ./config/cangjie-format.toml
                     eg: cjfmt -d ~/testsrc -c ~/home/project/config/cangjie-format.toml
   -l <region>   Only format lines in the specified region for the provided file. Only valid if a single file was specified.
                 Region has a format of [start:end] where 'start' and 'end' are integer numbers representing first and last lines to be formated in the specified file.
                 Line count starts with 1.
                     eg: cjfmt -f a.cj -o ./fmta.cj -l 1:25
```

### 文件格式化

`cjfmt -f`

- 格式化并覆盖源文件，支持相对路径和绝对路径。

```shell
cjfmt -f ../../../test/uilang/Thread.cj
```

- 选项`-o` 新建一个`.cj`文件导出格式化后的代码，源文件和输出文件支持相对路径和绝对路径。

```shell
cjfmt -f ../../../test/uilang/Thread.cj -o ../../../test/formated/Thread.cj
```

### 目录格式化

`cjfmt -d`

目录模式只处理普通的 `.cj` 文件。扫描时跳过符号链接、Windows 重解析点（包括目录联接）和特殊文件，并输出警告。输入、输出目录路径及输出文件均不允许通过链接访问。源文件或输出文件有多个硬链接时，cjfmt 拒绝处理该文件并返回非零退出码。Windows 上请使用本地盘符路径或相对路径。macOS 上若 `/tmp` 是符号链接，请使用 `/private/tmp`。

从输入目录开始，最多扫描 128 层子目录和 1,000,000 个目录项。超过任一限制时，cjfmt 在写入前停止扫描并报错。

- 选项 `-d` 让开发者指定扫描仓颉源代码目录，对文件夹下的仓颉源码格式化，支持相对路径和绝对路径。

```shell
cjfmt -d test/              // 源文件目录为相对目录

cjfmt -d /home/xxx/test     // 源文件目录为绝对目录
```

- 选项 `-o` 为输出目录，可以是已存在的路径，若不存在则会创建相关的目录结构，支持相对路径和绝对路径；目录的最大长度 MAX_PATH 不同的系统之间存在差异，如 Windows 上这个值一般不能超过 260；在 Linux 上这个值一般建议不能超过 4096。

```shell
cjfmt -d test/ -o /home/xxx/testout

cjfmt -d /home/xxx/test -o ../testout/

cjfmt -d testsrc/ -o /home/../testout   // 源文件文件夹testsrc/不存在；报错：error: Source file path not exist!
```

### 格式化配置文件

`cjfmt -c`

- 选项 `-c` 允许开发者指定客制化的格式化工具配置文件。

```shell
cjfmt -f a.cj -c ./cangjie-format.toml
```

### 片段格式化

`cjfmt -l`

- 选项 `-l` 允许开发者指定应格式化文件的某一部分进行格式化，格式化程序将仅对提供的行范围内的源代码应用规则。
- `-l` 选项仅适用于格式化单个文件（选项 `-f`）。如果指定了目录（选项 `-d`），则 `-l` 选项无效。

```shell
cjfmt -f a.cj -o .cj -l 10:25 // 仅格式化第10行至第25行
```

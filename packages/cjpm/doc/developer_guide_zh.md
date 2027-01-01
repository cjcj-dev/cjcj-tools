# 仓颉项目管理工具开发者指南

## 系统架构

`cjpm` 是仓颉语言的项目管理工具，该工具使用仓颉语言实现，其设计目标是简化用户的工作流。`cjpm` 提供项目创建、项目构建、项目运行、单元测试等能力。本工具的整体架构如图所示：

![cjpm架构设计图](../figures/cjpm架构.jpg)

如架构图所示，`cjpm` 整体架构如下：

- 命令行参数处理：`cjpm` 的命令参数处理模块，支持通过命令完成项目初始化、编译构建、产物运行、测试用例运行、依赖打印、依赖更新、产物安装和卸载、产物清理等。
- 配置管理：用户可通过配置文件 `cjpm.toml` 进行各项配置，包括项目信息、依赖配置、平台隔离配置、工作空间配置。同时，`cjpm` 会对配置的合法性进行各项检查。
- 依赖管理：`cjpm` 会管理用户配置的源码依赖项，包括配置合法性检查、增量识别、配置内容更新与解析、配置内容显示等功能；同时，`cjpm` 支持配置 C 语言和仓颉语言的二进制文件依赖；支持命令行打印依赖信息。
- 项目构建：`cjpm` 会自动化完成依赖信息解析，并形成包级别依赖拓扑图，并按依赖拓扑序调用仓颉编译器完成各包的编译，最终完成项目构建；同时，支持并行编译和增量编译。
- 项目测试：`cjpm` 支持编译项目中的测试代码并运行单元测试，`cjpm` 支持运行单包测试，也支持模块级的测试。
- 编译器对接模块：用于与仓颉编译器交互的模块，实现了命令式编译器调用和调用结果转发。

注意，`cjpm` 是仓颉项目的项目管理工具，它的产物类型是静态库、动态库、可执行文件和编译器插件。如需完成 OpenHarmony 的 HAP/APP 构建打包，还需要配合 DevEco Studio 提供的 `DevEco Hvigor` 工具使用。

## 构建

环境配置和安装步骤见[仓库说明](../../../README_zh.md)。工具专用参数由 [build.mjs](../build/build.mjs) 解析。

## API 和配置说明

`cjpm` 提供以下主要命令和 `toml` 配置文件，用于项目构建和配置管理。

### 命令介绍

执行 `cjpm -h` 后，会打印 `cjpm` 的命令列表，如下所示：

```text
Cangjie Project Manager

Usage:
  cjpm [subcommand] [option]

Available subcommands:
  init             Init a new cangjie module
  check            Check the dependencies
  update           Update cjpm.lock
  tree             Display the package dependencies in the source code
  build            Compile the current module
  run              Compile and run an executable product
  test             Unittest a local package or module
  bench            Run benchmarks in a local package or module
  clean            Clean up the target directory
  bundle           Make distributable tarball of current module
  publish          Publish a module to central repository
  install          Install a cangjie binary
  uninstall        Uninstall a cangjie binary

Available options:
  -h, --help       help for cjpm
  -v, --version    version for cjpm

Use "cjpm [subcommand] --help" for more information about a command.
```

常用命令介绍如下：

1. `init` 命令：

    `init` 用于初始化一个新的仓颉模块或者工作空间。初始化模块时，默认在当前文件夹创建配置文件 `cjpm.toml`，并新建 `src` 源码文件夹。初始化工作空间时仅会创建 `cjpm.toml` 文件，默认会扫描该路径下已有的仓颉模块并添加到 `members` 字段中。若已存在 `cjpm.toml` 文件，或源码文件夹内已存在 `main.cj`，则会跳过对应的文件创建步骤。

2. `build` 命令：

    `build` 用于构建当前仓颉项目，执行该命令前会先检查依赖项，检查通过后调用 `cjc` 进行构建。

3. `run` 命令：

    `run` 用于运行当前仓颉项目构建出的二进制产物。`run` 命令会默认执行 `build` 命令的流程，以生成最终用于运行的二进制文件。

4. `clean` 命令：

    `clean` 命令会清除当前仓颉项目的编译产物。

### 查看工作区

在项目根目录运行以下命令即可扫描源码，无需构建项目。两个命令均可通过 `--no-tests` 排除 `*_test.cj` 文件。

```sh
cjpm map --cycles --hotspots --limit 5
cjpm map --json
cjpm show Box.read --sig
cjpm show lib.Box.read --callers --json
```

`map` 汇总包、导入和顶层符号，使用 Tarjan 算法查找循环依赖，并按代码规模、分支复杂度和包耦合度列出热点。JSON 输出包含文件列表、依赖边、循环、符号和热点排行。

`show` 接受简单名称、成员名或包限定名，列出匹配的重载。文本模式下 `--sig` 隐藏文件位置。JSON 的 `definitions` 包含签名。指定 `--callers` 后，`callers` 按简单名称列出可能的调用位置。扫描器跳过注释和字符串，不解析接收者类型或重载。

### 编译器插件

请使用支持编译器插件的 SDK。原生插件在宿主编译器进程内运行，请仅加载可信的动态库。工作空间成员继承工作空间的插件配置，可通过同名条目覆盖。相对路径以声明该条目的配置文件所在目录为基准。

```toml
[compiler-plugins]
compose = { path = "../compose", options = { metrics = true } }
router = { git = "https://example.org/router.git", tag = "v1.0.0", target = "wasm" }
serde = { artifact = "plugins/serde.wasm", apply-to = ["app.model", "app.model.*"] }
```

每个条目必须且只能指定一个来源。`path` 和 `git` 指向插件源码包，`artifact` 指向预编译的 `.so`、`.dylib`、`.dll` 或 `.wasm` 文件。别名 `wasm` 仅接受 `.wasm` 文件。Git 来源可选填 `tag`、`branch` 或完整的 `commitId` 之一。设置 `enabled = false` 可跳过插件。省略 `apply-to` 或使用空数组时，插件应用于模块中的所有包。模块名匹配整个模块，包名精确匹配指定包，`pkg.*` 匹配其各级子包。

选项值可为字符串、整数或布尔值。可用 `id` 覆盖插件声明的 ID。未声明 ID 时，选项使用条目名。执行 `cjpm build --export-compile-commands compile_commands.json` 可查看编译参数。源码插件的构建缓存位于 `<target-dir>/compiler-plugins`。

开发插件时，在 `[package]` 中设置 `output-type = "compiler-plugin"`。生成的 `<artifact>.plugin.json` 清单包含插件 ID、版本、构建目标、产物路径和 SHA-256 摘要。清单中的 `id` 使用 `plugin-id` 的值，未设置时使用包名。默认值 `plugin-target = "native"` 表示构建宿主平台的动态库，交叉编译时也按此规则处理。设置为 `"wasm"` 可构建 WASI 命令。可通过 `cjpm build --plugin-target=wasm` 或使用方插件条目的 `target` 覆盖目标，两者均支持 `native` 和 `wasm`。

### 构建脚本

模块目录下的 `build.cj`（或 `build` 指定的文件）会为宿主平台编译，并在编译该模块的包之前执行。脚本可以导入 `[build-dependencies]` 中的依赖。

脚本通过向标准输出打印 `cjpm::KEY=VALUE` 行来控制构建（`cjpm:KEY=VALUE` 等价）。其余输出写入脚本日志。

| 指令 | 作用 |
| --- | --- |
| `rerun-if-changed=PATH` | 文件或目录变更时重新执行，相对路径基于配置文件所在目录。 |
| `rerun-if-env-changed=VAR` | 环境变量变更时重新执行。 |
| `link-lib=[KIND=]NAME` | 链接库，`KIND` 为 `static`、`dylib` 或 `framework`。 |
| `link-search=[KIND=]PATH` | 添加库目录，`KIND` 为 `native`、`dependency`、`framework` 或 `all`。 |
| `link-arg=FLAG` | 向链接器传递一个参数。 |
| `cjc-arg=FLAG` | 编译本模块时向 `cjc` 传递一个参数。 |
| `cjc-cfg=KEY[=VALUE]` | 编译本模块时传递 `--cfg KEY=VALUE`，仅写 `KEY` 时等同于 `KEY=true`。 |
| `cjc-env=VAR=VALUE` | 编译本模块时为 `cjc` 设置环境变量。 |
| `metadata=KEY=VALUE` | 为直接依赖方的脚本设置 `DEP_<LINKS>_<KEY>`，需要配置 `links`。 |
| `warning=MESSAGE` | 打印警告。 |
| `error=MESSAGE` | 打印错误并终止构建。 |

`link-lib`、`link-search` 和 `link-arg` 同样作用于依赖该模块的可执行文件和动态库。

如果没有打印任何 `rerun-if-*` 行，模块内任意文件变更都会使脚本重新执行；否则复用 `OUT_DIR/.cjpm-build-out.json` 中保存的指令。

脚本可以读取 `OUT_DIR`、`TARGET`、`HOST`、`NUM_JOBS`、`OPT_LEVEL`、`DEBUG`、`PROFILE`、`CJPM_TARGET_DIR`、`CJPM_MANIFEST_DIR`、`CJPM_MANIFEST_LINKS`、`CJPM_PKG_NAME`、`CJPM_PKG_VERSION`、`CJPM_CJC`、`CJPM_AR`、`CJPM_SDK_ROOT`、`CJPM_CFG_TARGET_OS`、`CJPM_CFG_TARGET_ARCH`、`CJPM_CFG_TARGET_ENV`、`CJPM_CFG_TARGET_FAMILY`、`CJPM_CFG_TARGET_POINTER_WIDTH`，以及 `CJPM_CFG_UNIX` 或 `CJPM_CFG_WINDOWS`。生成的文件应写入 `OUT_DIR`。

源码中包含 `cjpm::` 或读取 `"DEP_..."` 变量，或配置了 `links`、`build` 路径或 `[build-dependencies]` 的脚本使用该协议，执行时参数为 `pre-build`；`post-build`、`pre-test` 等其他钩子仅在源码中出现其名称时执行。其余脚本仍在每次命令中以 `pre-<命令>` 和 `post-<命令>` 参数执行。

### 选择编译器

`cjpm build --cjc <path>` 使用指定的 `cjc` 编译模块。该选项适用于所有命令；未指定时依次使用环境变量 `CJPM_CJC` 和 `CJC`。构建脚本及其依赖仍使用 `PATH` 中的 `cjc` 编译。

### 配置管理

模块配置文件 `cjpm.toml` 用于配置一些基础信息、依赖项、编译选项等内容，`cjpm` 主要通过这个文件进行解析执行。

使用 `commitId` 或 `cjpm install --git` 的 `--commit` 指定 Git 版本时，请填写完整的提交 ID（40 或 64 位十六进制字符，字母不区分大小写）。分支名和标签名不能为空或以 `-` 开头，并须符合 Git 对相应引用名称的要求。

配置文件代码如下所示：

```toml
[package] # 单模块配置字段，与 workspace 字段不能同时存在
  cjc-version = "1.0.0" # 所需 `cjc` 的最低版本要求，必需
  name = "demo" # 模块名及模块 root 包名，必需
  organization = "" # 组织名, 非必需
  description = "nothing here" # 描述信息，非必需
  version = "1.0.0" # 模块版本信息，必需
  compile-option = "" # 额外编译命令选项，非必需
  override-compile-option = "" # 额外全局编译命令选项，非必需
  link-option = "" # 链接器透传选项，可透传安全编译命令，非必需
  output-type = "executable" # 编译输出产物类型，必需
  src-dir = "" # 指定源码存放路径，非必需
  target-dir = "" # 指定产物存放路径，非必需
  script-dir = "" # 指定构建脚本产物存放路径，非必需
  build = "build.cj" # 构建脚本路径，设为 `false` 时忽略 build.cj，非必需
  links = "" # 构建脚本所链接的本地库名称，非必需
  package-configuration = {} # 单包配置选项，非必需
  include = ["src"] # 指定打包范围（gitignore 风格 glob），非必需
  exclude = ["*.txt"] # 指定打包排除范围（gitignore 风格 glob），非必需

  # 中心仓制品展示相关字段
  authors = ["Tom", "Joan"] # 作者 ID 列表，非必需
  repository = "" # 制品仓代码 url，非必需
  homepage = "" # 制品主页 url，非必需
  documentation = "" # 制品文档页 url，非必需
  tag = [] # 制品标签，非必需
  category = [] # 制品分类，非必需
  license = [] # 协议列表，非必需

[workspace] # 工作空间管理字段，与 package 字段不能同时存在
  members = [] # 工作空间成员模块列表，必需
  build-members = [] # 工作空间编译模块列表，需要是成员模块列表的子集，非必需
  test-members = [] # 工作空间测试模块列表，需要是编译模块列表的子集，非必需
  compile-option = "" # 应用于所有工作空间成员模块的额外编译命令选项，非必需
  override-compile-option = "" # 应用于所有工作空间成员模块的额外全局编译命令选项，非必需
  link-option = "" # 应用于所有工作空间成员模块的链接器透传选项，非必需
  target-dir = "" # 指定产物存放路径，非必需
  script-dir = "" # 指定构建脚本产物存放路径，非必需

[dependencies] # 源码依赖配置项，非必需
  coo = { git = "xxx"，branch = "dev" } # 导入 `git` 依赖
  doo = { path = "./pro1" } # 导入源码依赖

[test-dependencies] # 测试阶段的依赖配置项，格式和 dependencies 相同，非必需

[build-dependencies] # 构建脚本的依赖配置项，为宿主平台编译，格式和 dependencies 相同，非必需

[script-dependencies] # [build-dependencies] 的旧名称，两者会合并

[replace] # 依赖替换配置项，格式和 dependencies 相同，非必需

[ffi.c] # 导入 C 语言的库依赖，非必需
  clib1.path = "xxx"

[profile] # 命令剖面配置项，非必需
  build = {} # build 命令配置项
  test = {} # test 命令配置项
  bench = {} # bench 命令配置项
  customized-option = {} # 自定义透传选项

[target.x86_64-unknown-linux-gnu] # 后端和平台隔离配置项，非必需
  compile-option = "value1" # 额外编译命令选项，适用于特定 target 的编译流程和指定该 target 作为交叉编译目标平台的编译流程，非必需
  override-compile-option = "value2" # 额外全局编译命令选项，适用于特定 target 的编译流程和指定该 target 作为交叉编译目标平台的编译流程，非必需
  link-option = "value3" # 链接器透传选项，适用于特定 target 的编译流程和指定该 target 作为交叉编译目标平台的编译流程，非必需

[target.x86_64-w64-mingw32.dependencies] # 适用于对应 target 的源码依赖配置项，非必需

[target.x86_64-w64-mingw32.test-dependencies] # 适用于对应 target 的测试阶段依赖配置项，非必需

[target.x86_64-unknown-linux-gnu.bin-dependencies] # 仓颉二进制库依赖，适用于特定 target 的编译流程和指定该 target 作为交叉编译目标平台的编译流程，非必需
  path-option = ["./test/pro0", "./test/pro1"] # 以文件目录形式配置二进制库依赖
[target.x86_64-unknown-linux-gnu.bin-dependencies.package-option] # 以单文件形式配置二进制库依赖
  "pro0.xoo" = "./test/pro0/pro0.xoo.cjo"
  "pro0.yoo" = "./test/pro0/pro0.yoo.cjo"
  "pro1.zoo" = "./test/pro1/pro1.zoo.cjo"
```

其中，常用字段的说明如下：

1. 依赖配置

    - `dependencies` 字段：

        该字段通过源码方式导入依赖的其它仓颉模块，里面配置了当前构建所需要的其它模块的信息。目前，该字段支持本地路径依赖和远程 `git` 依赖。

        ```toml
        [dependencies]
        pro0 = { path = "./pro0" }
        ```

        通过 SSH 查询 Git 依赖的分支、标签或 `HEAD` 时，`cjpm` 使用调用方设置的 `GIT_SSH_COMMAND`，后续拉取沿用同一命令。仅当该变量未设置时，`cjpm` 才使用内置 SSH 命令。调用方指定的命令失败时，`cjpm` 直接报错，不切换命令重试。直接指定 `commitId` 时，由 Git 按自身配置选择 SSH 命令。以上设置仅作用于当前依赖的 Git 子进程。

    - `ffi.c` 字段：

        该字段用于进行当前仓颉模块外部依赖 `c` 库的配置。该字段配置了依赖该库所需要的信息，包含库名和路径。

        ```toml
        [ffi.c]
        hello = { path = "./src/" }
        ```

    - `target.[target-name].bin-dependencies` 字段：

        该字段用于导入已编译好的、适用于指定 `target` 的仓颉库产物文件。仓颉二进制依赖需要用 `target` 字段进行平台隔离。

        ```toml
        [target.x86_64-unknown-linux-gnu.bin-dependencies]
            path-option = ["./test/pro0", "./test/pro1"]
        [target.x86_64-unknown-linux-gnu.bin-dependencies.package-option]
            "pro0.xoo" = "./test/pro0/pro0.xoo.cjo"
            "pro0.yoo" = "./test/pro0/pro0.yoo.cjo"
            "pro1.zoo" = "./test/pro1/pro1.zoo.cjo"
        ```

2. 跨平台配置

    `cjpm.toml` 使用 `target` 字段进行跨平台配置。同一项目在不同平台上编译时，会应用不同的配置。

    ```toml
    [target.x86_64-unknown-linux-gnu]
        compile-option = "value1"
        override-compile-option = "value2"
        link-option = "value3"
    [target.x86_64-unknown-linux-gnu.dependencies]
    [target.x86_64-unknown-linux-gnu.test-dependencies]
    [target.x86_64-unknown-linux-gnu.bin-dependencies]
        path-option = ["./test/pro0", "./test/pro1"]
    [target.x86_64-unknown-linux-gnu.bin-dependencies.package-option]
        "pro0.xoo" = "./test/pro0/pro0.xoo.cjo"
        "pro0.yoo" = "./test/pro0/pro0.yoo.cjo"
        "pro1.zoo" = "./test/pro1/pro1.zoo.cjo"
    [target.x86_64-unknown-linux-gnu.ffi.c]
        "ctest" = "./test/c"

    [target.x86_64-unknown-linux-gnu.debug]
        [target.x86_64-unknown-linux-gnu.debug.test-dependencies]

    [target.x86_64-unknown-linux-gnu.release]
        [target.x86_64-unknown-linux-gnu.release.bin-dependencies]
    ```

# cjcj-tools

[English](README.md) · [cjcj.dev](https://cjcj.dev) · [cjcj-docs](https://github.com/cjcj-dev/cjcj-docs)

[cjcj-dev/cjcj-tools](https://github.com/cjcj-dev/cjcj-tools) 为 [cjcj](https://github.com/cjcj-dev/cjcj) 仓颉工具链提供十个开发工具。可以用 `cjpm` 一次构建所有命令行程序，也可以通过 [build.mjs](build.mjs) 选择工具进行构建、安装和打包。

运行 `node build.mjs list` 查看 `--tool` 接受的工具名。各工具位于 `packages/<工具名>/`，[packages/build/](packages/build/) 存放共用的构建脚本。

| 工具 | 用途 | 额外构建依赖 |
| --- | --- | --- |
| [cjpm](packages/cjpm/doc/developer_guide_zh.md) | 管理依赖、构建和测试项目 | 与 SDK 匹配的 stdx 库 |
| [cjfmt](packages/cjfmt/doc/developer_guide_zh.md) | 格式化仓颉源码 | 编译器前端模块、静态库和运行时配置 |
| [cjlint](packages/cjlint/doc/developer_guide_zh.md) | 静态检查代码 | 编译器前端和分析用 SDK |
| [lsp](packages/lsp/SERVER.md) | 通过标准输入输出按语言服务器协议（LSP）处理编辑器请求 | 编译器前端和 stdx JSON |
| [hle](packages/hle/doc/user_guide_zh.md) | 根据 ArkTS 或 C 声明生成仓颉互操作代码 | stdx，安装时还需 Node.js、npm 模块和 cjbind |
| [cjcov](packages/cjcov/doc/developer_guide_zh.md) | 生成代码覆盖率报告 | 与 SDK 匹配的 stdx 库 |
| [cjcompat](packages/cjcompat/doc/developer_guide.md) | 比较库的 API 和 ABI | 编译器前端 |
| [cjhead](packages/cjhead/doc/user_guide.md) | 生成声明文件 | 编译器前端 |
| [cjprof](packages/cjprof/README.md) | 分析堆转储、采集 CPU 调用链 | 构建 Java 桥接库时需要 JDK、Lombok、C 编译器和运行时头文件 |
| [cjtrace-recover](packages/cjtrace-recover/doc/developer_guide_zh.md) | 根据符号映射还原堆栈 | 已构建的编译器前端 |

## 构建工作区

加载 cjcj SDK 环境，确保 `CANGJIE_HOME` 指向 SDK，并且可通过 `PATH` 找到 `cjpm` 和 `cjc`。以下 Linux x86-64 示例假定编译器和 [cjcj-stdx](https://github.com/cjcj-dev/cjcj-stdx) 已在同级目录中构建完成。在仓库根目录执行：

```sh
export CANGJIE_STDX_PATH="$PWD/../cjcj-stdx/target/linux_x86_64_cjnative/static/stdx"
export CANGJIE_FRONTEND_PATH="$PWD/../cjcj/target/release"
export CANGJIE_FRONTEND_SHIM_PATH="$PWD/../cjcj/runtime_shim"
cjpm build --target-dir "$PWD/target"
```

[cjpm.toml](cjpm.toml) 列出十个可执行包。[LSP 服务器](packages/lsp/server/) 通过依赖引入 LSP 核心库和协议库。前端模块、静态库和运行时支持文件应来自同一次编译器构建。

工作区按包名将可执行文件写入 `target/release/bin/`。安装脚本将 `cangjie_lsp` 和 `cjtrace_recover` 分别安装为 `cangjie-lsp` 和 `cjtrace-recover`。构建 cjprof 共享库和 Java 桥接库的方法见 [cjprof 构建说明](packages/cjprof/README.md)。

## 构建并安装 cjpm

单独构建 `cjpm` 需要 Node.js 22 或更高版本、SDK 和匹配的 stdx 模块与静态库。脚本直接调用 `cjc`，无需先构建整个工作区。

```sh
export CANGJIE_STDX_PATH="$PWD/../cjcj-stdx/target/linux_x86_64_cjnative/static/stdx"
work="$PWD/target"
node build.mjs build --tool cjpm --build-root "$work" -- -t release --jobs 4
node build.mjs install --tool cjpm --build-root "$work" --prefix "$work/install"
"$work/install/bin/cjpm" --version
```

`--` 后的参数会传给对应工具的 `build/build.mjs`。构建产物写入 `<build-root>/<工具名>`。单个工具直接安装到 `--prefix` 指定的目录。

用这些脚本为 macOS 交叉编译 `cjpm`、`cjcov`、`hle`、`cjcompat` 或 `cjtrace-recover` 时，将 `CJCJ_DARWIN_TOOL_TARGET` 设为 `x86_64-apple-darwin` 或 `aarch64-apple-darwin`。请使用包含目标平台库的宿主 SDK，并提供为该目标构建的工具依赖。

## 测试

```sh
node tests/public-entry.mjs
node --test tests/native-host.test.mjs packages/build/native-host.test.mjs packages/hle/tests/download-binary.test.mjs
(cd packages/cjpm && cjpm test --target-dir "$work/cjpm-tests")
node build.mjs test --tool cjpm --suite tests/public/i18n.mjs -- "$work/install/bin/cjpm" "$work/i18n"
```

前两条命令检查构建和安装命令、宿主环境及 cjbind 下载脚本。第三条命令使用 SDK 中的 `cjpm` 运行单元测试，最后一条检查刚安装的程序如何选择界面语言。`--suite` 的路径相对于工具目录。部分集成测试需要安装 npm 包 `zx`。

`tests/public-entry.mjs` 还会检查工具的构建配置是否引入编译器后端或 C++ 运行库。Linux 上可在工作区构建后运行 `node tests/tool-linkage.mjs --bin-dir target/release/bin`，或在安装全部工具后运行 `node tests/tool-linkage.mjs --prefix "$work/tools"`。两条命令都会用 `readelf` 检查十个可执行文件，后者还会检查 cjprof 的两个共享库。

## 同时构建多个工具

用逗号分隔工具名，或用 `all` 选择全部工具。为每个选中的工具提供一项 JSON 配置。设置好上述 SDK 和 stdx 环境后，可将以下内容保存为 `inputs.json`。

```json
{
  "cjpm": { "build": ["-t", "release", "--jobs", "4"] },
  "cjcov": { "build": ["-t", "release"] }
}
```

```sh
work="$PWD/target"
node build.mjs build --tool cjpm,cjcov --inputs inputs.json --build-root "$work"
node build.mjs install --tool cjpm,cjcov --inputs inputs.json --build-root "$work" --prefix "$work/tools"
node build.mjs package --tool cjpm,cjcov --prefix "$work/tools" --archive "$work/tools.tar.gz"
```

每项配置默认继承当前环境，可通过 `env` 单独覆盖。多个工具分别安装到 `<prefix>/<工具名>`。打包时按各工具安装时生成的 `.<工具名>-products.json` 清单归档，忽略安装目录中的其他文件。归档文件应放在安装目录之外。

首次构建 HLE 或 LSP 时请使用空目录。在仓库内构建时，请使用仓库或工具自身的 `target/` 目录。安装 HLE 时，通过 [HLE 构建脚本](packages/hle/build/build.mjs) 的 `--dependencies` 参数或 `CJCJ_HLE_DEPENDENCIES` 环境变量指定 JSON 文件，说明目标平台的 Node.js、npm 模块和 cjbind 依赖。

## 许可

[Apache License 2.0 及运行时库例外条款](LICENSE)

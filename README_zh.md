# cjcj-tools

[English](README.md)

本仓库包含十个仓颉开发工具。运行 `node build.mjs list` 可查看工具名。各工具的源码、构建脚本和测试位于 `packages/<工具名>/`。

| 工具 | 用途 | 额外构建依赖 |
| --- | --- | --- |
| [cjpm](packages/cjpm/doc/developer_guide_zh.md) | 管理依赖、构建和测试项目 | 与 SDK 匹配的 stdx 库 |
| [cjfmt](packages/cjfmt/doc/developer_guide_zh.md) | 格式化仓颉源码 | 编译器前端模块、静态库和运行时配置 |
| [cjlint](packages/cjlint/doc/developer_guide_zh.md) | 静态检查代码 | 编译器前端和分析用 SDK |
| [lsp](packages/lsp/SERVER.md) | 通过标准输入输出提供语言服务 | 编译器前端和 stdx JSON |
| [hle](packages/hle/doc/user_guide_zh.md) | 生成仓颉互操作代码 | stdx，安装时还需 Node.js、npm 模块和 cjbind |
| [cjcov](packages/cjcov/doc/developer_guide_zh.md) | 生成代码覆盖率报告 | 与 SDK 匹配的 stdx 库 |
| [cjcompat](packages/cjcompat/doc/developer_guide.md) | 比较库的 API 和 ABI | 编译器前端 |
| [cjhead](packages/cjhead/doc/user_guide.md) | 生成声明文件 | 编译器前端 |
| [cjprof](packages/cjprof/README.md) | 分析堆转储和 CPU 采样数据 | JDK、Lombok、C 编译器和运行时头文件 |
| [cjtrace-recover](packages/cjtrace-recover/doc/developer_guide_zh.md) | 根据符号映射还原堆栈 | 已构建的编译器前端 |

## 构建并安装 cjpm

建议使用 Node.js 22 或更高版本。在 Linux 上，先加载 SDK 环境，将 `CANGJIE_STDX_PATH` 设为对应平台的 stdx 模块和静态库所在目录。以下命令在仓库根目录执行。

```sh
source /path/to/sdk/envsetup.sh
export CANGJIE_STDX_PATH=/path/to/stdx/linux_x86_64_cjnative/static/stdx
work="$PWD/target"
node build.mjs build --tool cjpm --build-root "$work" -- -t release --jobs 4
node build.mjs install --tool cjpm --build-root "$work" --prefix "$work/install"
"$work/install/bin/cjpm" --version
```

`--` 后的参数会传给对应工具的 `build/build.mjs`。构建产物写入 `<build-root>/<工具名>`。单个工具直接安装到 `--prefix` 指定的目录。

在其他宿主上为 macOS 构建 cjpm、cjcov、hle 或 cjcompat 时，将 `CJCJ_DARWIN_TOOL_TARGET` 设为 `x86_64-apple-darwin` 或 `aarch64-apple-darwin`。SDK 须能在构建宿主上运行，并包含目标平台的库。

## 测试

```sh
node tests/public-entry.mjs
node --test tests/native-host.test.mjs packages/build/native-host.test.mjs packages/hle/tests/download-binary.test.mjs
(cd packages/cjpm && cjpm test --target-dir "$work/cjpm-tests")
node build.mjs test --tool cjpm --suite tests/public/i18n.mjs -- "$work/install/bin/cjpm" "$work/i18n"
```

前两条命令检查构建入口、宿主环境和 cjbind 下载脚本。第三条命令使用 SDK 中的 cjpm 运行单元测试，最后一条测试刚安装的程序。`--suite` 的路径相对于工具目录。部分集成测试需要安装 npm 包 `zx`。

`tests/public-entry.mjs` 还会检查工具的构建配置是否引入编译器后端或 C++ 运行库。Linux 上可在工作区构建后运行 `node tests/tool-linkage.mjs --bin-dir target/release/bin`，或在安装全部工具后运行 `node tests/tool-linkage.mjs --prefix "$work/tools"`。两条命令都会用 `readelf` 检查十个可执行文件，后者还会检查 cjprof 的两个共享库。

## 同时构建多个工具

用逗号分隔工具名，或用 `all` 选择全部工具。为每个选中的工具提供一项 JSON 配置。设置好上述 SDK 和 stdx 环境后，可将以下内容保存为 `inputs.json`。

```json
{
  "cjpm": { "build": ["-t", "release", "--jobs", "4"] },
  "hle": { "install": ["--dependencies", "/path/to/hle-dependencies.json"] }
}
```

```sh
node build.mjs build --tool cjpm,hle --inputs inputs.json --build-root "$work"
node build.mjs install --tool cjpm,hle --inputs inputs.json --build-root "$work" --prefix "$work/tools"
node build.mjs package --tool cjpm,hle --prefix "$work/tools" --archive "$work/tools.tar.gz"
```

每项配置默认继承当前环境，可通过 `env` 单独覆盖。多个工具分别安装到 `<prefix>/<工具名>`。打包时按各工具安装时生成的 `.<工具名>-products.json` 清单归档，忽略安装目录中的其他文件。归档文件应放在安装目录之外。

首次构建 HLE 或 LSP 时请使用空目录。后续构建会先检查目录的 `.cjcj-tool-build` 所有权标记。在仓库内构建时，请使用仓库或工具自身的 `target/` 目录。

[Apache License 2.0 及运行时库例外条款](LICENSE)

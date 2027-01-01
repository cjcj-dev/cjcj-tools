# 异常堆栈信息还原工具开发指南

`cjtrace-recover` 从符号映射文件恢复异常堆栈中的函数名和源文件路径。命令行解析、映射文件读取、重复符号检查、堆栈恢复及 demangle 全部用仓颉执行。

## 源码与依赖

- `src/cjtrace-recover.cj`：正式命令入口及恢复算法。
- 编译器仓库 `packages/mangle/src`：直接复用其 `CangjieDemangle.cj`、`Demangler.cj`、`DeCompression.cj` 和 `DemangleUtils.cj`。
- `cjpm.toml`：链接编译器前端已构建的 `mangle@cjcj` 静态模块，不构建或链接旧 C++ demangler。

构建直接使用编译器产出的 mangle 模块，不复制源码，也不打补丁。demangler 的修正直接提交到编译器仓库的 `packages/mangle`。

## 构建、安装和归档

需要 Cangjie SDK 以及已构建的编译器前端。在仓库根目录执行 `cjpm build` 会构建全部工具；只构建本工具时在本目录执行：

```console
export CANGJIE_FRONTEND_PATH=/path/to/cjcj/target/release
export CANGJIE_FRONTEND_SHIM_PATH=/path/to/cjcj/runtime_shim
cjpm build --target-dir /path/to/build
```

`build/build.mjs` 供根目录的 `build.mjs` 调用。它的 `build` 只转发到 `cjpm build`，`install --prefix DIR` 安装 `bin/cjtrace-recover`、`lib` 中的 SDK runtime 动态库以及许可证（Windows DLL 安装在 `bin`）。安装步骤需要 `CANGJIE_HOME` 和 Node.js 20+。

Linux 的 rpath 为 `$ORIGIN/../lib`，macOS 为 `@loader_path/../lib`。构建类型支持 `debug` 和 `release`。

交叉构建 Windows x64 时，使用宿主机的 `cjpm` 和 `cjc`。`CANGJIE_HOME` 下需要 Windows x64 标准库、运行库及配套的 MinGW 库。两个前端路径必须指向 **Windows 目标** 的产物：`basic`、`utils`、`lex`、`ast`、`mangle` 五个 `@cjcj` 模块和 `cjc_runtime_config.o`。在本目录执行：

```console
export CANGJIE_FRONTEND_PATH=/path/to/cjcj/target/x86_64-w64-mingw32/release
export CANGJIE_FRONTEND_SHIM_PATH=/path/to/windows/runtime_shim
node build/build.mjs build --target windows-x86_64 --target-sysroot /path/to/llvm-mingw/x86_64-w64-mingw32
node build/build.mjs install --prefix /path/to/install
```

SDK 已包含所需的 MinGW 工具链文件时可省略 `--target-sysroot`，也可直接执行 `cjpm build --target x86_64-w64-mingw32`。直接用 `cjpm` 构建后，安装时需显式传入 `--target windows-x86_64`。安装结果为 `bin/cjtrace-recover.exe` 及同目录下的目标运行库 DLL。

## 功能和测试

正式用法见 `cjtrace-recover -h` 和用户指南。映射行含“原符号 混淆符号 [路径]”，支持多个逗号分隔的映射文件。重复映射可补全缺失路径；原符号冲突或两个非空路径冲突返回 1。未映射帧及非帧文本保留，指定 runtime 帧过滤；`SOURCE` 路径和零行号按原规则恢复。非法 mangled name 保留原符号，不让解析异常终止整份堆栈恢复。CLI、文件读取及映射格式错误保留非零退出。

专属测试：

- `tests/public/concurrent-symbols.mjs`：真实 cjc 编译/运行/nm 产生压缩并发符号和普通控制，再消费公开恢复入口。
- `tests/public/compiler-reference.mjs`：实际对象未定义引用与已链接定义同名，验证两端及文件行消费者。
- `tests/public/recovery-contract.mjs`：CLI、错误退出、重复映射、CRLF、Windows 路径、过滤、文件行及完整语法分支矩阵；可传旧工具做有限差分。
- `tests/public/symbol-corpus.mjs`：真实 cjc ELF 的全部适用符号，经公开 map/trace 入口，与固定原生语法参考逐符号比较。
- `tests/public/demangler-probe.cj`：直接测试产品所用同一模块的类型 API，用既有 primitive-types 测试验证裸 D 拒绝及 Dh/i 独立控制。此装置不安装。

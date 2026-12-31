# 仓颉兼容检查工具

`cjcompat` 比较真实编译器生产的两个 CJO，按 API、ABI 或两者报告库演进兼容性。CLI、声明对应、规则和报告均由 `src/` 中的仓颉源码实现。CJO 验证和反序列化复用固定编译器的 `modules/ASTSerialization` 与 `frontend/CjoSignatureMaterializer`；类型关系复用其语义类型和 `TypeManager`。

正式入口为 `Main → ParseOptions → Library → Comparison.Run → Comparison.Print`。两侧分别持有 AST、源文件映射、类型管理器和依赖包图。未支持或损坏的格式由原编译器 reader 拒绝。

## 构建与安装

构建依赖已安装的 host 仓颉 SDK，以及由 `--frontend` 指定的编译器源码树及其仓颉 package 构建输出、既有原生 shim 与匹配 LLVM。SDK 和依赖库应由其各自生产入口准备；本构建不修改这些输入。

```text
node packages/cjcompat/build/build.mjs build --sdk <host-sdk> \
  --frontend <compiler-source> --compiler-libs <cjpm-target/release> \
  --runtime-config /path/to/cjc_runtime_config.o --shim <existing-cjselfhost_llvmshim.o> --llvm <libLLVM-15.so> \
  --build-dir <component-build> --jobs 4
node packages/cjcompat/build/build.mjs install --build-dir <component-build> --prefix <independent-install>
node packages/cjcompat/build/build.mjs package --build-dir <component-build> \
  --prefix <independent-install> --output <outside-install>/cjcompat.tar.gz
```

`--compiler-libs` 默认为 `<frontend>/target/release`，`--shim` 默认为 `<frontend>/runtime_shim/cjselfhost_llvmshim.o`；`--compiler-source` 是 `--frontend` 的别名。构建前检查源码树的 CJO schema、`hasSerializedBody` 与已编译的 package，不匹配时直接报错。`--frontend-ref <commit>` 可选，用于断言源码树的提交。

`--type` 可选 `debug` 或 `release`，默认值为 `release`。运行时需能加载宿主 SDK 的运行库和匹配的 LLVM。

## 使用

```text
export CANGJIE_HOME=<sdk-directory>
<independent-install>/bin/cjcompat --old <old.cjo> --new <new.cjo>
<independent-install>/bin/cjcompat --old <old.cjo> --new <new.cjo> --api
<independent-install>/bin/cjcompat --old <old.cjo> --new <new.cjo> --abi --import-path <dependency-directory>
```

未给比较模式时检查 API 和 ABI；两个标志可同时给出。`--import-path` 可重复。依赖按 CJO 所在目录、显式搜索目录、`CANGJIE_PATH` 和 SDK modules 查找。`-h` 显示帮助，`-v` 显示版本，`--printDebugInfo` 输出声明差异。

兼容输出 `Compatible!`；不兼容输出 `Incompatible!`，随后给 `[API]`、`[ABI]` 或 `[API/ABI]` 的规则说明与 BEFORE/AFTER 源位置。两种有效比较均返回 0；参数错误、缺失依赖、格式或版本读错返回 1。

## 测试

```text
node packages/cjcompat/tests/build.mjs --frontend <compiler-source>
node packages/cjcompat/tests/compare.mjs <cjcompat> <new-work-dir>
```

`build.mjs` 检查构建输入的校验；`compare.mjs` 需要设置 `CANGJIE_HOME`，用其中的 `cjc` 生成 CJO 并比较。

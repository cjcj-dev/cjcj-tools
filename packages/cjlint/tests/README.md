# cjlint 构建与测试

在仓库根目录执行以下命令。`SDK` 提供构建工具所用的编译器和运行库，`ANALYSIS_SDK` 提供待分析程序使用的模块。`FRONTEND` 指向已构建的编译器源码目录，`LLVM` 指向匹配的 LLVM 动态库。

```sh
work="$PWD/target"
node build.mjs build --tool cjlint --build-root "$work" -- \
  --sdk "$SDK" --frontend-source "$FRONTEND" --frontend-ref "$(git -C "$FRONTEND" rev-parse HEAD)" \
  --frontend-artifacts "$FRONTEND/target/release" \
  --frontend-runtime-object "$FRONTEND/runtime_shim/cjc_runtime_config.o" \
  --llvm-shim "$FRONTEND/runtime_shim/cjselfhost_llvmshim.o" --llvm-library "$LLVM"
node build.mjs install --tool cjlint --build-root "$work" --prefix "$work/lint" -- \
  --analysis-sdk "$ANALYSIS_SDK"
node build.mjs test --tool cjlint --suite tests/controls-test.mjs -- \
  --prefix "$work/lint" --work "$work/controls"
```

替换 `--suite` 可运行其他测试，每个套件使用独立的新工作目录。`changed-lines-test.mjs` 在临时 Git 仓库中检查 `--ratchet-diff` 的改动行筛选，`test-rules-and-baselines.mjs` 检查测试规则和 JSON 基线比较。

`product-test.mjs` 支持 `--rules`、`--case` 和 `--cli-only`。涉及 stdx 的用例还需通过 `--import-path` 指定与前端兼容的 stdx 模块目录。规则配置和告警屏蔽方法见[开发者指南](../doc/developer_guide_zh.md)。

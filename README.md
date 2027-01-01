# cjcj-tools

[简体中文](README_zh.md)

This repository contains ten Cangjie development tools. Run `node build.mjs list` to see their names. Each tool has its own source, build script and tests under `packages/<tool>/`.

| Tool | Purpose | Additional build inputs |
| --- | --- | --- |
| [cjpm](packages/cjpm/doc/developer_guide.md) | Manage packages, builds and tests | Matching stdx libraries |
| [cjfmt](packages/cjfmt/doc/developer_guide.md) | Format Cangjie source | Compiler frontend modules, archives and runtime configuration |
| [cjlint](packages/cjlint/tests/README.md) | Check source against lint rules | Compiler frontend and an analysis SDK |
| [lsp](packages/lsp/SERVER.md) | Provide language services over stdio | Compiler frontend and stdx JSON |
| [hle](packages/hle/doc/user_guide.md) | Generate Cangjie bindings | stdx, plus Node.js, npm modules and cjbind for installation |
| [cjcov](packages/cjcov/doc/developer_guide_zh.md) | Report code coverage | Matching stdx libraries |
| [cjcompat](packages/cjcompat/doc/developer_guide.md) | Compare library APIs and ABIs | Compiler frontend |
| [cjhead](packages/cjhead/README.md) | Generate declaration files | Compiler frontend |
| [cjprof](packages/cjprof/README.md) | Analyze heap dumps and CPU profiles | JDK, Lombok, C compiler and runtime headers |
| [cjtrace-recover](packages/cjtrace-recover/doc/developer_guide_zh.md) | Recover stack traces from symbol maps | Built compiler frontend |

## Build all tools

One `cjpm build` at the repository root builds every tool listed in [cjpm.toml](cjpm.toml):

```sh
source /path/to/sdk/envsetup.sh
export CANGJIE_STDX_PATH=/path/to/stdx/linux_x86_64_cjnative/static/stdx
export CANGJIE_FRONTEND_PATH=/path/to/cjcj/target/release
export CANGJIE_FRONTEND_SHIM_PATH=/path/to/cjcj/runtime_shim
cjpm build --target-dir "$PWD/target"
```

The executables are written to `target/release/bin`. The frontend must come from a compiler revision that matches these sources. The tools that link the frontend have manifests for Linux and macOS only. The cjprof shared library and Java bridge still come from `node build.mjs build --tool cjprof`.

## Build and install cjpm

The examples use Node.js 22 or later. On Linux, load the SDK environment and set `CANGJIE_STDX_PATH` to the directory containing the matching stdx modules and static libraries. Run these commands from the repository root.

```sh
source /path/to/sdk/envsetup.sh
export CANGJIE_STDX_PATH=/path/to/stdx/linux_x86_64_cjnative/static/stdx
work="$PWD/target"
node build.mjs build --tool cjpm --build-root "$work" -- -t release --jobs 4
node build.mjs install --tool cjpm --build-root "$work" --prefix "$work/install"
"$work/install/bin/cjpm" --version
```

Arguments after `--` go to the selected tool's `build/build.mjs`. Each build writes to `<build-root>/<tool>`. A single tool installs directly under `--prefix`.

To build cjpm, cjcov, hle or cjcompat for macOS on another host, set `CJCJ_DARWIN_TOOL_TARGET` to `x86_64-apple-darwin` or `aarch64-apple-darwin`. The SDK must run on the build host and contain the target libraries.

## Test

```sh
node tests/public-entry.mjs
node --test tests/native-host.test.mjs packages/build/native-host.test.mjs packages/hle/tests/download-binary.test.mjs
(cd packages/cjpm && cjpm test --target-dir "$work/cjpm-tests")
node build.mjs test --tool cjpm --suite tests/public/i18n.mjs -- "$work/install/bin/cjpm" "$work/i18n"
```

The first two commands check the dispatcher, the host setup and the cjbind downloader. The unit tests use the SDK's cjpm. The last command tests the newly installed binary. Suite paths are relative to the package directory. Some integration tests import the `zx` npm package.

`tests/public-entry.mjs` also checks the build files for backend and C++ runtime dependencies. On Linux, run `node tests/tool-linkage.mjs --bin-dir target/release/bin` after a workspace build, or `node tests/tool-linkage.mjs --prefix "$work/tools"` after installing all ten tools. Both commands require `readelf` and check every executable; the install check also covers the two cjprof shared libraries.

## Build multiple tools

Select a comma-separated list or `all` and supply one JSON entry per selected tool. For example, save the following as `inputs.json` after setting the SDK and stdx environment above.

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

Each entry inherits the shell environment and can override it with `env`. Multiple tools install into separate `<prefix>/<tool>` directories. Packaging uses each tool's installed `.<tool>-products.json` list and ignores unrelated files in the prefix. Keep the archive outside that directory.

Use an empty build directory for the first HLE or LSP build. Subsequent builds check the `.cjcj-tool-build` ownership marker before updating the directory. Inside this checkout, use `target/` or the tool's own `target/` directory.

[Apache License 2.0 with Runtime Library Exception](LICENSE)

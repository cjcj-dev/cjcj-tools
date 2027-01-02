# cjcj-tools

[简体中文](README_zh.md) · [cjcj.dev](https://cjcj.dev) · [cjcj-docs](https://github.com/cjcj-dev/cjcj-docs)

[cjcj-dev/cjcj-tools](https://github.com/cjcj-dev/cjcj-tools) provides ten development tools for the [cjcj](https://github.com/cjcj-dev/cjcj) Cangjie toolchain. Build the command-line programs together with `cjpm`, or use [build.mjs](build.mjs) to build, install and package individual tools.

Run `node build.mjs list` to list the names accepted by `--tool`. Each tool lives in `packages/<tool>/`. The [packages/build/](packages/build/) directory contains shared build helpers.

| Tool | Purpose | Additional build inputs |
| --- | --- | --- |
| [cjpm](packages/cjpm/doc/developer_guide.md) | Manage packages, builds and tests | Matching stdx libraries |
| [cjfmt](packages/cjfmt/doc/developer_guide.md) | Format Cangjie source | Compiler frontend modules, archives and runtime configuration |
| [cjlint](packages/cjlint/tests/README.md) | Check source against lint rules | Compiler frontend and an analysis SDK |
| [lsp](packages/lsp/SERVER.md) | Serve editor requests over the Language Server Protocol (LSP) on standard input and output | Compiler frontend and stdx JSON |
| [hle](packages/hle/doc/user_guide.md) | Generate Cangjie bindings from ArkTS or C declarations | stdx, plus Node.js, npm modules and cjbind for installation |
| [cjcov](packages/cjcov/doc/developer_guide_zh.md) | Report code coverage | Matching stdx libraries |
| [cjcompat](packages/cjcompat/doc/developer_guide.md) | Compare library APIs and ABIs | Compiler frontend |
| [cjhead](packages/cjhead/README.md) | Generate declaration files | Compiler frontend |
| [cjprof](packages/cjprof/README.md) | Analyze heap dumps and record CPU call chains | JDK, Lombok, C compiler and runtime headers for the Java bridge |
| [cjtrace-recover](packages/cjtrace-recover/doc/developer_guide_zh.md) | Recover stack traces from symbol maps | Built compiler frontend |

## Build the workspace

Activate the cjcj SDK so `CANGJIE_HOME` points to the SDK and `cjpm` and `cjc` are on `PATH`. The following Linux x86-64 examples assume that the compiler and [cjcj-stdx](https://github.com/cjcj-dev/cjcj-stdx) have been built in sibling directories. Run from the repository root:

```sh
export CANGJIE_STDX_PATH="$PWD/../cjcj-stdx/target/linux_x86_64_cjnative/static/stdx"
export CANGJIE_FRONTEND_PATH="$PWD/../cjcj/target/release"
export CANGJIE_FRONTEND_SHIM_PATH="$PWD/../cjcj/runtime_shim"
cjpm build --target-dir "$PWD/target"
```

[cjpm.toml](cjpm.toml) lists ten executable packages. The [LSP server](packages/lsp/server/) pulls in the LSP core and protocol libraries. Use frontend modules, archives and runtime support files from the same compiler build.

The workspace writes executables to `target/release/bin/` using package names. The installer uses `cangjie-lsp` for `cangjie_lsp` and `cjtrace-recover` for `cjtrace_recover`. For the cjprof shared libraries and Java bridge, use the [cjprof build instructions](packages/cjprof/README.md).

## Build and install cjpm

To build just `cjpm`, use Node.js 22 or later, the SDK and the matching stdx modules and static libraries. This build invokes `cjc` directly and does not require a workspace build.

```sh
export CANGJIE_STDX_PATH="$PWD/../cjcj-stdx/target/linux_x86_64_cjnative/static/stdx"
work="$PWD/target"
node build.mjs build --tool cjpm --build-root "$work" -- -t release --jobs 4
node build.mjs install --tool cjpm --build-root "$work" --prefix "$work/install"
"$work/install/bin/cjpm" --version
```

Arguments after `--` go to the selected tool's `build/build.mjs`. Each build writes to `<build-root>/<tool>`. A single tool installs directly under `--prefix`.

To cross-compile `cjpm`, `cjcov`, `hle`, `cjcompat` or `cjtrace-recover` for macOS with these scripts, set `CJCJ_DARWIN_TOOL_TARGET` to `x86_64-apple-darwin` or `aarch64-apple-darwin`. Use a host SDK with the target libraries and supply the target builds of the tool's dependencies.

## Test

```sh
node tests/public-entry.mjs
node --test tests/native-host.test.mjs packages/build/native-host.test.mjs packages/hle/tests/download-binary.test.mjs
(cd packages/cjpm && cjpm test --target-dir "$work/cjpm-tests")
node build.mjs test --tool cjpm --suite tests/public/i18n.mjs -- "$work/install/bin/cjpm" "$work/i18n"
```

The first two commands check the build and install commands, host configuration and cjbind downloader. The third runs unit tests with the SDK's `cjpm`. The last checks the installed binary's language selection. Suite paths are relative to the tool directory. Some integration tests import the `zx` npm package.

`tests/public-entry.mjs` also checks the build files for backend and C++ runtime dependencies. On Linux, run `node tests/tool-linkage.mjs --bin-dir target/release/bin` after a workspace build, or `node tests/tool-linkage.mjs --prefix "$work/tools"` after installing all ten tools. Both commands require `readelf` and check every executable; the install check also covers the two cjprof shared libraries.

## Build multiple tools

Select a comma-separated list or `all` and supply one JSON entry per selected tool. For example, save the following as `inputs.json` after setting the SDK and stdx environment above.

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

Each entry inherits the shell environment and can override it with `env`. Multiple tools install into separate `<prefix>/<tool>` directories. Packaging uses each tool's installed `.<tool>-products.json` list and ignores unrelated files in the prefix. Keep the archive outside that directory.

Use an empty build directory for the first HLE or LSP build. Inside the repository, use `target/` or the tool's own `target/` directory. For HLE installation, pass `--dependencies` to the [HLE build script](packages/hle/build/build.mjs) or set `CJCJ_HLE_DEPENDENCIES` to the JSON file describing Node.js, npm modules and cjbind for the target platform.

## License

[Apache License 2.0 with Runtime Library Exception](LICENSE)

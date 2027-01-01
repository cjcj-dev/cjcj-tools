# Cangjie Project Manager Developer Guide

## System Architecture

`cjpm` is a project management tool for cangjie language, implemented in Cangjie language. It is designed to simplify user workflows. `cjpm` provides capabilities for project creation, project building, project execution, unit testing, and more. The overall architecture of this tool is illustrated as follows:

![cjpm Architecture Diagram](../figures/cjpm-architecture.jpg)

As shown in the architecture diagram, the overall structure of `cjpm` is as follows:

- Command-line Argument Processing: The command-line argument processing module of `cjpm` supports project initialization, compilation and building, output execution, test case execution, dependency printing, dependency updates, output installation and uninstallation, and output cleanup via commands.
- Configuration Management: Users can configure various settings via the `cjpm.toml` configuration file, including project information, dependency configurations, platform isolation settings, and workspace configurations. `cjpm` also performs checks to ensure the validity of these configurations.
- Dependency Management: `cjpm` manages user-configured source dependencies, including configuration validity checks, incremental identification, configuration updates and parsing, and configuration display. It also supports configuring binary dependencies for C and Cangjie languages, along with command-line dependency printing.
- Project Building: `cjpm` automates dependency parsing to generate package-level dependency graphs. It then invokes the Cangjie compiler to compile packages in dependency order, completing the project build. `cjpm` supports parallel and incremental compilation.
- Project Testing: `cjpm` supports compiling test code within projects and running unit tests. It supports both single-package testing and module-level testing.
- Compiler Integration Module: This module facilitates interaction with the Cangjie compiler, implementing imperative compiler invocation and result forwarding.

Note that `cjpm` is a package management tool for the Cangjie project, and its product types are static libraries, dynamic libraries, executables, and compiler plugins. To complete the HAP/APP build and packaging of OpenHarmony, it is also necessary to use the DevEco Hvigor tool provided by DevEco Studio.

## Build

See the [repository guide](../../../README.md) for setup and installation. The [package build script](../build/build.mjs) handles tool-specific options.

### Compiler launcher

Set `CANGJIE_COMPILER_LAUNCHER=sccache` to run Cangjie compilations started by
cjpm through sccache. A non-empty `CJPM_CJC_WRAPPER` takes precedence over
`CANGJIE_COMPILER_LAUNCHER`. cjpm trims leading and trailing whitespace from
each setting and uses the next setting when the result is empty.

Use a launcher executable name or path. To pass arguments to the launcher,
separate the executable and each argument with semicolons, for example
`/path/to/launcher;--flag;argument with spaces`. Spaces and backslashes inside
each entry are literal, including in an executable path such as
`C:\Program Files\sccache\sccache.exe`. cjpm appends the resolved compiler path
and compiler arguments after the launcher prefix. Version queries and
dependency scans invoke the compiler directly. The compilation database
continues to record the compiler path and its arguments.

## API and Configuration Guide

`cjpm` provides the following main commands and `toml` configuration files for project building and configuration management.

### Command Overview

Executing `cjpm -h` displays the command list for `cjpm`, as shown below:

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

Key commands are described below:

1. `init` command:
    - Initializes a new Cangjie module or workspace. For modules, it creates a `cjpm.toml` configuration file and a `src` directory by default. For workspaces, it only creates `cjpm.toml` and scans existing Cangjie modules to populate the `members` field. Skips file creation if `cjpm.toml` or `main.cj` already exists.

2. `build` command:
    - Builds the current Cangjie project. Dependency checks are performed before invoking `cjc` for compilation.

3. `run` command:
    - Executes the compiled binary artifact of the current Cangjie project. Implicitly runs the `build` command to generate the executable.

4. `clean` command:
    - Cleans build artifacts of the current Cangjie project.

### Inspect a workspace

Run these commands at the project root. Both scan source files without building the project. Add `--no-tests` to omit `*_test.cj` files.

```sh
cjpm map --cycles --hotspots --limit 5
cjpm map --json
cjpm show Box.read --sig
cjpm show lib.Box.read --callers --json
```

`map` summarizes packages, imports and top-level symbols. It uses Tarjan's algorithm to group dependency cycles and ranks hotspots by size, branching complexity and package coupling. JSON includes the file list, edges, cycles, symbols and rankings.

`show` accepts a simple name, a member name or a package-qualified name. It lists matching overloads. In text output, `--sig` hides file locations. JSON includes signatures in `definitions`. With `--callers`, the `callers` array lists possible call sites by simple name. The scanner skips comments and strings and does not resolve receiver types or overloads.

### Compiler plugins

Use a plugin-capable SDK. Native plugins execute inside the host compiler, so load only trusted libraries. A workspace member inherits each plugin unless it defines an entry with the same name. Relative paths start at the directory containing the declaration.

```toml
[compiler-plugins]
compose = { path = "../compose", options = { metrics = true } }
router = { git = "https://example.org/router.git", tag = "v1.0.0", target = "wasm" }
serde = { artifact = "plugins/serde.wasm", apply-to = ["app.model", "app.model.*"] }
```

Choose exactly one source per entry. Use `path` or `git` for a plugin package, or `artifact` for a prebuilt `.so`, `.dylib`, `.dll` or `.wasm` file. The `wasm` alias accepts only `.wasm`. Git accepts one optional `tag`, `branch` or full `commitId`. Set `enabled = false` to skip a plugin. Omit `apply-to` or use an empty array to select all packages in the module. A module name selects the whole module. A package name selects that package, and `pkg.*` selects its descendants.

Option values may be strings, integers or booleans. The optional `id` overrides the plugin's declared ID. Without a declared ID, options use the entry name. Use `cjpm build --export-compile-commands compile_commands.json` to inspect the arguments. Source builds are cached under `<target-dir>/compiler-plugins`.

To build a plugin, set `output-type = "compiler-plugin"` in `[package]`. The generated `<artifact>.plugin.json` records the ID, version, target, artifact path and SHA-256 digest. The manifest’s `id` uses `plugin-id` if set and the package name otherwise. The default `plugin-target = "native"` builds a host library even during cross-compilation. Set it to `"wasm"` for a WASI command. Override it using `cjpm build --plugin-target=wasm` or the consumer entry's `target`. Both accept `native` and `wasm`.

### Build scripts

`build.cj` in the module directory, or the file named by `build`, is compiled for the host and runs before the packages of the module are compiled. `[build-dependencies]` can be imported by the script.

A script controls the build by printing `cjpm::KEY=VALUE` lines to standard output (`cjpm:KEY=VALUE` is equivalent). Other output goes to the script log.

| Directive | Effect |
| --- | --- |
| `rerun-if-changed=PATH` | Run again when the file or directory changes. Relative to the manifest. |
| `rerun-if-env-changed=VAR` | Run again when the environment variable changes. |
| `link-lib=[KIND=]NAME` | Link a library; `KIND` is `static`, `dylib` or `framework`. |
| `link-search=[KIND=]PATH` | Add a library directory; `KIND` is `native`, `dependency`, `framework` or `all`. |
| `link-arg=FLAG` | Pass one argument to the linker. |
| `cjc-arg=FLAG` | Pass one argument to `cjc` for this module. |
| `cjc-cfg=KEY[=VALUE]` | Pass `--cfg KEY=VALUE` for this module. `KEY` alone means `KEY=true`. |
| `cjc-env=VAR=VALUE` | Set an environment variable of `cjc` for this module. |
| `metadata=KEY=VALUE` | Set `DEP_<LINKS>_<KEY>` for the scripts of direct dependents. Requires `links`. |
| `warning=MESSAGE` | Print a warning. |
| `error=MESSAGE` | Print an error and stop the build. |

`link-lib`, `link-search` and `link-arg` also apply to executables and dynamic libraries which depend on the module.

Without any `rerun-if-*` line, the script runs again whenever a file of the module changes. Otherwise its previous directives are reused from `OUT_DIR/.cjpm-build-out.json`.

The script receives `OUT_DIR`, `TARGET`, `HOST`, `NUM_JOBS`, `OPT_LEVEL`, `DEBUG`, `PROFILE`, `CJPM_TARGET_DIR`, `CJPM_MANIFEST_DIR`, `CJPM_MANIFEST_LINKS`, `CJPM_PKG_NAME`, `CJPM_PKG_VERSION`, `CJPM_CJC`, `CJPM_AR`, `CJPM_SDK_ROOT`, `CJPM_CFG_TARGET_OS`, `CJPM_CFG_TARGET_ARCH`, `CJPM_CFG_TARGET_ENV`, `CJPM_CFG_TARGET_FAMILY`, `CJPM_CFG_TARGET_POINTER_WIDTH`, and `CJPM_CFG_UNIX` or `CJPM_CFG_WINDOWS`. Write generated files to `OUT_DIR`.

```cangjie
import std.env.*

main() {
    let out = getVariable("OUT_DIR").getOrThrow()
    // ... build libfoo.a in OUT_DIR ...
    println("cjpm::rerun-if-changed=native/foo.c")
    println("cjpm::link-search=native=${out}")
    println("cjpm::link-lib=static=foo")
}
```

A script uses this protocol if its source contains `cjpm::` or reads a `"DEP_..."` variable, or if the manifest sets `links`, a `build` path or `[build-dependencies]`. It is then run with the argument `pre-build`; other hooks such as `post-build` or `pre-test` run only if the source names them. All other scripts keep running on every command with the `pre-<command>` and `post-<command>` arguments.

### Selecting the compiler

`cjpm build --cjc <path>` compiles the modules with the given `cjc`. The option works with every command; `CJPM_CJC` and then `CJC` are used when it is absent. Build scripts and their dependencies are still compiled with the `cjc` in `PATH`.

### Configuration Management

The module configuration file `cjpm.toml` defines basic information, dependencies, compile options, etc. `cjpm` primarily parses and executes based on this file.

When pinning a Git dependency with `commitId` or using `cjpm install --git` with `--commit`, supply the full commit ID (40 or 64 hexadecimal digits, case-insensitive). Branch and tag names must be nonempty, must not start with `-`, and must follow Git naming rules for the respective reference type.

Example configuration:

```toml
[package] # Single-module configuration (mutually exclusive with [workspace])
  cjc-version = "1.0.0" # Minimum required `cjc` version (required)
  name = "demo" # Module name and root package name (required)
  organization = "" # Organization name (optional)
  description = "nothing here" # Description (optional)
  version = "1.0.0" # Module version (required)
  compile-option = "" # Additional compile options (optional)
  override-compile-option = "" # Additional global compile options (optional)
  link-option = "" # Linker passthrough options (optional)
  output-type = "executable" # Output artifact type (required)
  src-dir = "" # Source directory path (optional)
  target-dir = "" # Output directory path (optional)
  script-dir = "" # Build script artifact directory (optional)
  build = "build.cj" # Build script path, or `false` to ignore build.cj (optional)
  links = "" # Name of the native library linked by the build script (optional)
  package-configuration = {} # Per-package configuration (optional)
  include = ["src"] # Package inclusion patterns using gitignore-style globs (optional)
  exclude = ["*.txt"] # Package exclusion patterns using gitignore-style globs (optional)

  # Fields displayed for artifacts published to the central repository
  authors = ["Tom", "Joan"] # Author IDs (optional)
  repository = "" # Source repository URL (optional)
  homepage = "" # Project homepage URL (optional)
  documentation = "" # Documentation URL (optional)
  tag = [] # Artifact tags (optional)
  category = [] # Artifact categories (optional)
  license = [] # License list (optional)

[workspace] # Workspace configuration (mutually exclusive with [package])
  members = [] # Workspace member modules (required)
  build-members = [] # Subset of members to build (optional)
  test-members = [] # Subset of build-members to test (optional)
  compile-option = "" # Workspace-wide compile options (optional)
  override-compile-option = "" # Workspace-wide global compile options (optional)
  link-option = "" # Workspace-wide linker options (optional)
  target-dir = "" # Output directory path (optional)
  script-dir = "" # Build script artifact directory (optional)

[dependencies] # Source dependencies (optional)
  coo = { git = "xxx", branch = "dev" } # Git dependency
  doo = { path = "./pro1" } # Local path dependency

[test-dependencies] # Test-phase dependencies (format same as [dependencies], optional)

[build-dependencies] # Build script dependencies, compiled for the host (format same as [dependencies], optional)

[script-dependencies] # Older name of [build-dependencies]; both are merged

[replace] # Dependency replacement (format same as [dependencies], optional)

[ffi.c] # C library dependencies (optional)
  clib1.path = "xxx"

[profile] # Command profile configuration (optional)
  build = {} # Build command configuration
  test = {} # Test command configuration
  bench = {} # Benchmark command configuration
  customized-option = {} # Custom passthrough options

[target.x86_64-unknown-linux-gnu] # Platform-specific configuration (optional)
  compile-option = "value1" # Platform-specific compile options
  override-compile-option = "value2" # Platform-specific global compile options
  link-option = "value3" # Platform-specific linker options

[target.x86_64-w64-mingw32.dependencies] # Platform-specific source dependencies (optional)

[target.x86_64-w64-mingw32.test-dependencies] # Platform-specific test dependencies (optional)

[target.x86_64-unknown-linux-gnu.bin-dependencies] # Platform-specific binary dependencies
  path-option = ["./test/pro0", "./test/pro1"] # Directory-based binary dependencies
[target.x86_64-unknown-linux-gnu.bin-dependencies.package-option] # File-based binary dependencies
  "pro0.xoo" = "./test/pro0/pro0.xoo.cjo"
  "pro0.yoo" = "./test/pro0/pro0.yoo.cjo"
  "pro1.zoo" = "./test/pro1/pro1.zoo.cjo"
```

Key configuration fields:

1. Dependency Configuration:
    - `dependencies`: Imports source dependencies for other Cangjie modules. Supports local path and remote Git dependencies.
      ```toml
      [dependencies]
      pro0 = { path = "./pro0" }
      ```

      When resolving a Git branch, tag, or `HEAD` over SSH, `cjpm` uses the caller's `GIT_SSH_COMMAND` for both lookup and fetch. It uses the built-in SSH command only if the variable is unset. If the caller's command fails, `cjpm` reports the error without retrying with another command. For an explicit `commitId`, Git selects the SSH command using its own configuration. These settings apply only to Git subprocesses for the current dependency.

    - `ffi.c`: Configures external C library dependencies.
      ```toml
      [ffi.c]
      hello = { path = "./src/" }
      ```
    - `target.[target-name].bin-dependencies`: Imports pre-built Cangjie binary artifacts for specific platforms.
      ```toml
      [target.x86_64-unknown-linux-gnu.bin-dependencies]
          path-option = ["./test/pro0", "./test/pro1"]
      [target.x86_64-unknown-linux-gnu.bin-dependencies.package-option]
          "pro0.xoo" = "./test/pro0/pro0.xoo.cjo"
          "pro0.yoo" = "./test/pro0/pro0.yoo.cjo"
          "pro1.zoo" = "./test/pro1/pro1.zoo.cjo"
      ```

2. Cross-Platform Configuration:
    - The `target` field enables platform-specific configurations. Different configurations are applied when compiling the same project on different platforms.
      ```toml
      [target.x86_64-unknown-linux-gnu]
          compile-option = "value1"
          override-compile-option = "value2"
          link-option = "value3"
      ``````toml
        "pro0.yoo" = "./test/pro0/pro0.yoo.cjo"
        "pro1.zoo" = "./test/pro1/pro1.zoo.cjo"
    [target.x86_64-unknown-linux-gnu.ffi.c]
        "ctest" = "./test/c"

    [target.x86_64-unknown-linux-gnu.debug]
        [target.x86_64-unknown-linux-gnu.debug.test-dependencies]

    [target.x86_64-unknown-linux-gnu.release]
        [target.x86_64-unknown-linux-gnu.release.bin-dependencies]
    ```

# cjpm build script integration tests

Run from this directory with Node.js 20.1 or later, a native 64-bit Linux or
macOS SDK, a C compiler and an archiver. Source the SDK environment first so
`CANGJIE_HOME`, `cjc` on `PATH` and the runtime libraries agree. Use a
`cjpm` built with the build script lifecycle changes. Older versions are
expected to fail these tests.

```sh
CJPM=/absolute/path/to/cjpm node --test --test-concurrency=1 *.test.mjs
```

`CJPM` defaults to `cjpm` on `PATH`. `CC` and `AR` can name individual
executables. No package installation, network access or external C library
is needed. Each test creates fresh local packages under `TMPDIR` (or the
system temporary directory). Choose a writable, executable filesystem.
Set `KEEP_WORK=1` to keep the directories and print their paths.

To investigate a single case, for example:

```sh
KEEP_WORK=1 node --test --test-name-pattern='compile C, archive' native.test.mjs
```

| File | Checks |
| --- | --- |
| `inputs.test.mjs` | Debug and release inputs, output location, script selection and host build dependencies. The Windows and WASI cases intentionally terminate via a script diagnostic before target compilation. |
| `cache.test.mjs` | Execution counts across edits, ignored inputs, default watches, replacement watches, diagnostic streams and failure recovery. |
| `compiler.test.mjs` | Compiler selection, per-package arguments, conditional compilation, environment, cache replay and linker map generation. |
| `environment.test.mjs` | The target directory seen by every hook, scripts of packages which differ only in the organization, paths with spaces and a missing home directory. |
| `dependencies.test.mjs` | Metadata from direct dependencies, normalization, cache reuse, isolation and missing `links`. |
| `native.test.mjs` | The `tiny/` project, changes to C and Cangjie sources, library and search path forms, shared libraries and macOS frameworks. |

The scripts append to a trace outside the package so observations cannot
invalidate the cache. The compiler tests copy `compiler.mjs` into the test
directory. It records arguments and the test variable, then invokes the SDK
compiler. The native tests inspect the archive and run the resulting binary
directly to avoid starting a second build via `cjpm run`.

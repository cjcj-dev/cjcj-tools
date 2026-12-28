# Cangjie stdio LSP server

The executable is built from `server/src/main.cj`, `cangjie_lsp_core`, and
`cangjie_lsp_protocol`. It links the selected Cangjie frontend packages and
normal stdx JSON targets. It does not launch or link the former C++ LSP backend.

`build.mjs --server stdio` builds the core and executable through CJPM. Supply
`--sdk`, `--cjpm`, `--frontend-packages`, `--runtime-config`, `--json-build`,
`--llvm-shim`, `--llvm-library`, `--build`, and `--install` explicitly. The JSON
build directory must be the normal stdx CMake output for the same development
host compiler, including targets `cangjieCJNATIVEJson`, `stdx.encoding.json`, and
`stdx.serialization.serialization`. Host runtime dependencies are installed in
`lib`; the binary uses an origin-relative linker RPATH. The analyzed target SDK
is selected separately at runtime:

```
bin/cangjie-lsp --sdk /absolute/target/sdk
```

The current implemented protocol surface is initialize/initialized,
shutdown/exit, incremental UTF-16 didOpen/didChange/didClose, definition,
references, document highlights, document symbols, hover, prepareRename/rename,
completion, plugin quick fixes, and published frontend diagnostics. Same-directory open documents
are analyzed together using cached source buffers and declaration identity.
Local absolute file URIs are decoded at the protocol boundary. The server
advertises only its implemented semantic request capabilities; it does not
claim the entire old server protocol. The supported
same-directory and explicit CJPM project modes are described below.

`tests/server-client.mjs EXE TARGET_SDK EVIDENCE_DIRECTORY` is a real framed
stdio client. It checks fragmented initialization, fragmented non-BMP UTF-8,
member definition, cross-file definition/references, type diagnostics, repair,
close, unknown-method/JSON errors, orderly shutdown, early exit, and truncated
frames. Run the same client against the independent installation and the fresh
unpacked installation. The explicit target SDK remains an input; it is not
silently replaced by the compiler's host SDK.

## Background analysis

The reader applies every UTF-16 edit in order. One worker takes the newest
pending generation of open buffers, URI spellings, project settings and file
events. After the first analysis, the worker allows 8 ms for a batch of edits.
New generations supersede pending work and cancel active work at package and
indexing boundaries. The worker checks the generation again before swapping
the snapshot and publishing versioned diagnostics.

Hover, definition, document symbols and completion use the latest completed
snapshot while typing. Before the first result for an open file, the server
returns null or an empty list. Completion marks cold and pending results
incomplete. Close, watched files and configuration changes invalidate the
selected graph. Requests that need the new graph are deferred while the
reader continues to process input. Quick fixes require current diagnostics.
Rename validation runs on the worker and rejects a superseded generation.

Shutdown acknowledges the request and drops pending work. Exit and EOF join
the worker and release cached compilers. Cancellation is cooperative. A
native macro already running in the frontend must return before teardown.

Run `node tests/async-client.mjs EXE SDK WORK` to hold a real macro in flight,
send a burst of edits, verify replies and snapshot replacement, and exercise
shutdown under load. Modes `eof` and `exit` exercise early termination. Mode
`bench` times five bursts of eight edits on a five-file macro package. Both
latencies start before the first edit. The client pipelines hover then
completion and waits for final diagnostics before starting the next sample.

## Package analysis and recovery

Each compilation database command owns one compiler and one index. Without a
database, the server groups open files by directory. Setting `workspaceFolders`
or `rootUri` also includes unopened sibling `.cj` files except `_test.cj`.
Open buffers override disk. Closing a buffer restores disk contents, and
`workspace/didChangeWatchedFiles` refreshes unopened sources.

Each refresh compares sorted source paths, hashes and contents, effective
arguments, database identity and content hash, locale, subpackage selection,
and file metadata for imported CJOs, macro libraries and plugins. A content
match reuses the package analysis with the current document versions.
When the compilation database bytes and path match, the server can reuse
the parsed commands after checking that each source and directory still
exists and resolves to the same path. Missing or overlay-only rows require
fresh selection. The worker still reads unopened sources and checks artifacts.
Diagnostics and quick fixes always come from the live analysis. The server
logs one `LSP_ANALYSIS` line per package analysis cache miss, including work
that finishes after a newer edit supersedes it.

A package with errors can still supply resolved identifiers from unaffected
code. During syntax or macro errors, hover, completion and definition can consult the last
successful analysis of the same package with matching configuration and
artifacts. The request line and preceding text must be unchanged. When the
old occurrence has a definition, its source must pass the same check.
Closing an overlay drops its package's recovery snapshot even if the disk
file has a parse error. A later edit cannot cancel that invalidation. A missing
or invalid project graph clears these results. Rename still requires successful
current semantics across the selected project.

An edit that changes package inputs still runs package-wide semantic analysis.
The v0.0.9 frontend can reuse independent macro expansions when the user
lists deterministic macros in `CJCJ_MACRO_PURE` (comma-separated names such
as `macros.Identity`). Leave macros that depend on files, clocks or mutable
state out of this list. The frontend evicts entries in FIFO order at 2,048
entries on supported hosts. The worker clears this cache on invalidation
and after closing the last buffer. Set `CANGJIE_LSP_TRACE_CACHE=1` to log
per-commit package and file view counts, recovery views, expansion hits,
misses, resident entries and project graph reuse to stderr.

Use trusted macro libraries. The compiler evaluates them in the server process.
The server catches frontend exceptions and reports diagnostics. Native crashes
and hangs inside a library remain possible. The SDK's `LSPMacroServer` requires
a compatible macro runtime and is not selected automatically.

Run `node tests/package-client.mjs EXE SDK WORK` for directory and project
cache counts, partial errors, and macro edits. Mode `storm` exercises 50
incremental edits, a sibling rename and a close over broken disk contents.
Mode `close` checks diagnostic clearing, coalesced edits and reopening.
The `bench` mode measures five
edits per workload through diagnostics and hover. The macro case requires a
matching host SDK with `--compile-macro` and dynamic standard libraries.

`textDocument/documentHighlight` uses the selected snapshot's resolved declaration
identity and returns declaration/reference ranges only in the requested file.
Highlights use kind Text (1). An unresolved target during a failed analysis
returns null. A valid position without a symbol returns an empty array.
Unknown standalone documents keep the invalid-params response.
`server-client.mjs ... highlight` exercises shadowing, UTF-16 after a non-BMP
character, unopened siblings, buffer/disk changes and error snapshot recovery
through stdio. Mode `highlight-control` makes an independent definition query.
The project modes and the remaining protocol/macro obligations above continue
to apply. New source is not dynamic qualification by itself.

## Explicit CJPM projects

Use the matching CJPM candidate's normal build to publish a standard arguments-based compilation database:

```text
cjpm build -i --target-dir <selected-target> --export-compile-commands /absolute/project/compile_commands.json
```

This selects normal workspace members, source directories, path/binary dependencies and target configuration. The same CompileTask argument expansion serves executed and cached tasks. The database includes every selected source compile task; scheduler-only job admission is not a semantic input. Publication happens after successful build/post-build processing. Starting a new export removes the old database, so a failed build cannot leave the previous graph available as current. The database describes the selected compilation; it is not compiler execution history.

Start the server with its explicit analysis prefix, then initialize with `initializationOptions: {compilationDatabase: "/absolute/project/compile_commands.json"}`. `workspace/didChangeConfiguration` uses the same field in `settings`; watched-file notifications reread the selected database and disk sources. Empty compilationDatabase returns to the existing standalone-document mode.

Project mode indexes only files listed in the selected database. Open buffers override their disk files; close restores disk contents. Paths are resolved relative to each command's directory without changing the server process working directory or host environment. Target/cfg/import arguments pass to CompilerInvocation, while explicit --sdk remains the analysis modules selection. Ambiguous multiple commands for one source are rejected: select a single target/build configuration. Shell command-only databases and source response files are not supported.

Cross-package source queries use the frontend's CJO export identities and actual source declarations, not pointer equality across CompilerInstances or name matching. Binary-only dependencies return no fabricated definition location. Imported type information still comes from the selected CJO: rebuild the normal project after changing a dependency's exported API and notify the server/configuration refresh. A source overlay does not silently manufacture a new CJO. Local declarations retain their own instance identity.

This is Linux host development analysis with the fixed shared frontend and matching major1 analysis prefix. It does not establish macro, complete SDK, other-platform or all-protocol qualification. P/core/leaf fixtures are deliberately not a full SDK.

## Compiler plugins

Use a trusted compilation database. Opening its sources can run native plugins
inside the server. For sandboxed execution, select the WASI plugin artifact in
CJPM. The frontend uses the same WASI runner as the compiler.

The server reads `--plugin` and `--plugin-option` from each selected command.
Both split and `=` forms work. Relative plugin paths use the command directory.
After changing `[compiler-plugins]`, rebuild with `--export-compile-commands`
and notify the server of the database change.

Parse generators and semantic checkers run on editor snapshots. Plugin
diagnostics include the plugin ID, optional code and related locations.
`textDocument/codeAction` returns matching quick fixes as workspace edits.
The editor applies the edits and sends `didChange` to refresh diagnostics.

For Linux builds, select the matching compiler checkout with `--cjcj-dir` or
`CJCJ_DIR` to link the compiler support archive and heap initialization shim
from `runtime_shim`. Keep `--frontend-packages` pointed at the matching compiled
packages. With the plugin SDK active, run the native and WASI Compose test
from the tools repository root.

```sh
node build.mjs test --tool lsp --suite tests/plugin-client.mjs -- \
  "$LSP_EXE" "$CANGJIE_HOME" "$WORK" "$CJPM" "$CJCJ_DIR"
```

## Semantic hover

`textDocument/hover` returns plaintext resolved identifier/type with the request occurrence UTF-16 range. Declaration identifiers, resolved expression references and member names use the same snapshot as definition/references. Reference and member types come from the resolved AST occurrence, including instantiated generics and selected overloads; declarations use their own semantic type. Display uses the selected frontend's type renderer (for example its uninstantiated generic is `Generics-T`, while `same<Int64>` has the instantiated `(Int64) -> Int64` type). It does not expose declaration bodies or initializers as hover text.

Damaged declarations, missing or invalid types and unresolved positions return null when no safe recovery is available. Unknown nonproject documents keep the existing invalid-params response. The snapshot owns all AST types; no cross-instance pointer or name matching is used. Source documentation extraction is not advertised.

`node tests/hover-client.mjs EXE ANALYSIS_SDK EVIDENCE_DIRECTORY PROJECT [all|target|control|project]` uses real framed stdio. The project argument is an existing normal CJPM-generated database with direct/transitive/binary dependencies; it is not generated by this client. The default checks declared/inferred types, parameter/member references, generic instantiation, overload selection, shadowing, UTF-16 ranges, buffer changes, invalid snapshots, project refresh and natural shutdown. Target isolates hover's type pipeline and control makes an independent definition query. Run against the normal installation and the fresh unpacked installation with the original install hidden. Linux host finite evidence is recorded separately; other platforms, macros and full SDK qualification remain separate.

## Semantic rename

The client must advertise workspace.workspaceEdit.documentChanges. prepareRename returns the current UTF-16 identifier range and placeholder. rename returns versioned documentChanges (null version for unopened disk files); the server never applies them. Source declarations and uses are selected by frontend binding identity, including parameter labels, type names and source import tokens. An import alias retains its own spelling; invoking rename on the alias rather than its source declaration is rejected. Open, abstract, override/interface member sets and inherited same-name member associations are rejected at prepare when the complete relationship is not supported. Fields and ordinary unrelated methods are not rejected merely because the frontend inserted Object as a base.

The candidate is compiled through normal SEMA. In a selected source project, each successfully analyzed candidate package is exported through the existing AST writer to a request-local CJO directory before its dependents are analyzed. Those files are removed after validation and never replace the project's build artifacts. Every collected reference and declaration is compared before and after, using source anchors and export identities across instances; successful compilation alone does not establish absence of capture. Failed semantics, ambiguous or unavailable source bindings, illegal identifiers, changed source/version/database, or changed reference relationships reject the whole edit. Binary-only definitions, macros and unknown external dependents are outside the editable source graph.

After applying a cross-package edit, the client must rebuild through the same normal CJPM graph and refresh the server's project inputs. The request's temporary semantic CJO is not an installed library or a replacement for the normal build. The explicit analysis prefix and execution host remain separate.

The real stdio test is tests/rename-client.mjs EXE ANALYSIS_SDK EVIDENCE_DIRECTORY PROJECT MODE. Modes local, target, control, members, workspace, capability, and project isolate their respective contracts. Project mode consumes a normal compilation database and a recorded normal CJPM build recipe, applies edits, rebuilds and runs the resulting program. Cut mode is supplied by the external isolated product-source experiment, not a server switch. Tests record original wire and process status; a failed client may terminate its server for cleanup, which is recorded separately from natural shutdown. Source support does not grant unexecuted platform, macro, full LSP or SDK qualification.

## Semantic completion

The worker indexes lexical scopes, imports, accessible receiver and inherited
members, visible extensions and instantiated member types. A parse error at a
trailing dot can prevent plugin declaration generation. In that case the
worker can run one additional probe and retain only the missing member list.
The original diagnostics and fixes remain authoritative.

Completion uses the live UTF-16 identifier range for the replacement edit,
filters the indexed names by prefix, and prefers the resolved occurrence
type for an existing reference. The request does no candidate recompilation.
An item describes a visible symbol and does not guarantee that the entire
program will compile after insertion. Edits carry no protocol version and
should be applied only to the buffer used for the request. Notify the server
of changes to closed files and project artifacts through watched-file events.

The real consumer is tests/completion-client.mjs EXE ANALYSIS_SDK EVIDENCE_DIRECTORY PROJECT MODE. Named modes isolate actual member, shadowing, generic, import, package-access and error cases; project mode applies edits and invokes the normal CJPM build/loader/program recipe. Wire and natural/cleanup exit statuses are retained. Linux host evidence is recorded per product and test revision: already completed subsets are not represented as one final-ELF full matrix. Exact product cuts and final unpacked consumption remain required before this feature's complete finite handoff; macro, other-platform, full LSP and full SDK qualifications remain separate.

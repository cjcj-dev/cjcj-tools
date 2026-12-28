# v0.0.9 tools backport, December 24–28, 2026

The audit used the shared Git refs from the detached tools checkout at `82ebaf3e`. The first-parent range `18bb0a1e..5a99921f` contains 41 merges. Of these, 11 were ported, 12 already had equivalent behavior and 18 did not apply. Each row compares the merge to its first parent. The December 24 lower bound, !1493 (`18bb0a1e`), is itself an upstream version update, **NOT-APPLICABLE-TO-PURE-CJ-TOOLS** and excluded from the range and counts.

**PORTED** identifies production or documentation changes. **ALREADY-SAFE** includes cases where the local implementation already has the desired behavior and only tests were needed. **NOT-APPLICABLE-TO-PURE-CJ-TOOLS** identifies absent capabilities, different build systems and upstream release metadata.

## Disposition by merge

| Dec | PR | Merge | Disposition | Local evidence or change |
|---|---|---|---|---|
| 28 | !1550 | 5a99921f | PORTED | LSP maps expanded expression identifiers back to source tokens for hover. Tests cover receivers, methods, arguments, repeated names, punctuation and UTF-16. |
| 28 | !1523 | e498c680 | ALREADY-SAFE | Completion context is per request. The lexer and snapshot check positions. No shared current token, import flag or C++ type hierarchy state. |
| 28 | !1528 | 6378afa3 | NOT-APPLICABLE-TO-PURE-CJ-TOOLS | No Syscap parser or SyscapCheck service. |
| 28 | !1513 | fe7366a4 | NOT-APPLICABLE-TO-PURE-CJ-TOOLS | No compatVersion-dependent CJD index or global C++ project options. |
| 28 | !1533 | 6d2afe7d | ALREADY-SAFE | Rename uses resolved occurrences and optional declaration locations. Empty or damaged bindings cannot supply an editable target. The C++ override-method traversal is absent. |
| 28 | !1553 | 38c4c6ad | ALREADY-SAFE | Formatter annotation lines end before assignment width decisions. Added simple and tuple declaration checks at width 48. |
| 28 | !1547 | 79016d09 | NOT-APPLICABLE-TO-PURE-CJ-TOOLS | cjcompat uses the Node producer. There is no Python logging setup or CMake compiler version probe to patch. |
| 28 | !1555 | 76d3cec2 | PORTED | cjprof retains repeated local frames, normalizes namespace separators once, invalidates old caches and includes pinned objects in distances and paths. Added report and cache regressions. |
| 28 | !1556 | 06253298 | ALREADY-SAFE | Formatter emits accessor tokens in source order. Tested both orders and attached comments. |
| 28 | !1540 | 731d01c2 | ALREADY-SAFE | Single-line interpolation retains explicit statement separators. Added multiple statements and a nested block with a second formatting pass. |
| 28 | !1552 | 159c207e | ALREADY-SAFE | List layout owns line breaks. Added wrapping, empty call and duplicate-break checks for parameters, imports and calls. |
| 28 | !1510 | 88643e9c | PORTED | cjfmt accepts leading output options, checks the output parent and final suffix, and rejects a suffix-derived alias of the source. |
| 28 | !1501 | 7c5c365d | NOT-APPLICABLE-TO-PURE-CJ-TOOLS | No signature-help or CodeLens ordered sets. Initialization tests check both capabilities remain absent. |
| 28 | !1511 | bb8ef7cb | NOT-APPLICABLE-TO-PURE-CJ-TOOLS | No SQLite batch index or Statements.sql. |
| 28 | !1519 | 5faa9246 | ALREADY-SAFE | Hover and prepare-rename consume compiler identifier ranges. Quoted identifiers exclude the delimiters. File moves and C++ generic type rendering are absent. |
| 28 | !1521 | ab32413e | NOT-APPLICABLE-TO-PURE-CJ-TOOLS | No thread-memoized SQLite connection pool. |
| 28 | !1534 | 691bc2fc | ALREADY-SAFE | Worker state belongs to package snapshots. Removed-source, close, project and macro-storm sessions exercise cache eviction and graph reuse. No shared file-move or override-method scratch state. |
| 28 | !1532 | b29e2788 | ALREADY-SAFE | Navigation and document highlights guard missing semantic documents. Highlight controls and damaged snapshot queries pass. No C++ selection tree. |
| 26 | !1557 | 0056bcf6 | NOT-APPLICABLE-TO-PURE-CJ-TOOLS | Upstream alpha release version changes do not apply to this branch. |
| 26 | !1524 | d084dbb6 | PORTED | LSP keeps the last prefix byte, handles missing interpolation delimiters and recovers local and member candidates with precise replacement spans. |
| 26 | !1520 | 0c060d54 | ALREADY-SAFE | The worker coalesces analysis updates and retains request replies. Async, close and storm sessions exercise that distinction. |
| 26 | !1537 | df17d624 | PORTED | cjpm validates install and uninstall names, preserves local Git paths as separate arguments, checks origin and HEAD, scopes temporary cleanup, and filters only library paths assembled by cjpm. |
| 26 | !1541 | ec74f221 | NOT-APPLICABLE-TO-PURE-CJ-TOOLS | Changes C++ LSP CrashReporter and its logging tests. No cjpm files or equivalent crash report writer. |
| 26 | !1549 | 1d0fd92f | NOT-APPLICABLE-TO-PURE-CJ-TOOLS | C++ FindDeclUsageTest exercises a missing TypeAliasTy declaration. No local CheckTypeEqual pointer comparison. |
| 26 | !1544 | defe5845 | PORTED | Both HLE guides document trusted declarations and analyzer scripts, generated code review and unsupported quoted method names. |
| 26 | !1543 | 00f4e66a | PORTED | cjpm wraps nonempty OHOS package and binary dependency link arguments in as-needed flags. User options, JS assets, forced libraries and C libraries stay outside. |
| 26 | !1507 | b8ac2222 | NOT-APPLICABLE-TO-PURE-CJ-TOOLS | No SQLite literal tokenizer or search query. |
| 26 | !1506 | 40e195bb | NOT-APPLICABLE-TO-PURE-CJ-TOOLS | No BackgroundIndexDB symbol query. Document symbols come from the semantic snapshot. |
| 26 | !1505 | 55c4f983 | NOT-APPLICABLE-TO-PURE-CJ-TOOLS | No persistent SQL schema for index locations. |
| 26 | !1503 | 8f00f458 | NOT-APPLICABLE-TO-PURE-CJ-TOOLS | No SQLite blob, column, connection or statement wrappers. |
| 26 | !1496 | 423f7877 | NOT-APPLICABLE-TO-PURE-CJ-TOOLS | No semantic token provider. Initialization checks this explicitly. |
| 26 | !1546 | d302934f | PORTED | cjprof counts unmatched IDs and sizes across pages, recomputes selected-root totals and differences, and includes all hidden descendants in type cutoffs. The existing dominator solver and per-report flame tree already avoid the C++ state bugs. |
| 25 | !1434 | edb851e2 | PORTED | Macro member completion uses source coordinates and bounded worker recovery. The generated property fixture covers an empty member, partial name and resolved name. |
| 25 | !1499 | 4c326b8b | NOT-APPLICABLE-TO-PURE-CJ-TOOLS | No document link provider or resolve handler. Covered at initialization. |
| 25 | !1545 | 3e748950 | PORTED | cjfmt completes a bounded directory scan before writing, skips linked and special entries, checks link counts and rejects linked paths. Preserves the local relative output layout. |
| 25 | !1463 | d2a3cd8e | ALREADY-SAFE | cjlint uses endsWith for .cfg. Added short-name and embedded-suffix cases. |
| 25 | !1487 | 72c287e0 | ALREADY-SAFE | Findings are deduplicated by source position and message, ordered before rendering and written explicitly after startup. New invalid-configuration tests verify prior reports survive. |
| 25 | !1492 | 9c80ac4d | PORTED | Only a successfully read explicit exclusion file replaces defaults. Added missing, directory and malformed JSON cases. The process API handles compiler launches and waiting. |
| 24 | !1478 | e301b304 | NOT-APPLICABLE-TO-PURE-CJ-TOOLS | C++ LSP coverage fixtures, Syscap data and CMake registration. No cjpm production change. |
| 24 | !1497 | a50072ba | NOT-APPLICABLE-TO-PURE-CJ-TOOLS | No CodeLens provider or resolve handler. Covered at initialization. |
| 24 | !1502 | 2ad41839 | NOT-APPLICABLE-TO-PURE-CJ-TOOLS | This fixes CodeLens positions and semantic token highlighting. The local documentHighlight service is a separate operation. |

## Wasm pipeline decision

Keep both the target check in `supportCompilePipelineParallel` and the task check in `createPackageCompileTasks`. The latter also covers a Wasm guest in a native build graph. The task guard dates to `4dca7c06`. The pipeline can split a final product into separate object compilation and linking. A ready dependency interface alone does not establish that the final link retains all exports.

A file-system trace of static library builds for `wasm32-unknown-wasi`, `wasm32-unknown-js` and native x86-64 showed creation of `probe.cjo`, creation of `probe.cjo.flag`, and successful removal of the flag. JS also emitted `libprobe.a.wasm-js-exports`. The build monitor saw the three dependency CJOs in both Wasm experiments.

A scratch-only build of cjpm bypassed both restrictions. A chain of three static libraries with 200 extra functions each and one executable ran with four jobs. Each target used six clean builds per setting in off/on/on/off order repeated three times. All 24 executions printed 42. The table gives median wall seconds for builds only.

| Target | Off | On | Reduction |
|---|---:|---:|---:|
| WASI | 1.340 | 1.309 | 2.3% |
| JS | 1.405 | 1.207 | 14.1% |

These timings describe one small graph. The JS public suite fell from **36/46 to 33/46** when splitting was enabled. The generated `api.d.mts` lost the `answer` export. The declaration check and both original and repackaged JS consumers failed. The checked-in regression explicitly opts the dynamic library into the profile to exercise the guard.

The regular and experimental builds shared ten JS failures in the test-provider chain and three WASI failures (**39/42** each). The SDK could not resolve `std.unittest.testmacro` for Wasm. The WASI exception checks expected “throwing an exception” and an abort status of 134, while the runtime printed “Exception: boom” and returned 1. Component target checks passed **22/22**. These public integration results are separate from the unit tests. A future change can evaluate static-only scheduling independently of the final link.

## Verification

All builds used `CANGJIE_HOME=/root/cj_build/bench_v008/native_v008` with scratch products under `/tmp/v009_bp_tools`. The frontend was staged in scratch. The formatter consumer compiler used the v0.0.9 frontend with `--runtime-abi=legacy-c` through `CJFMT_TEST_CJC` because the SDK compiler rejected the existing inline assembly fixture. The default consumer compiler remains the SDK compiler. cjpm linked the compatible static stdx libraries from `bench_v008/stdx_v007`.

| Suite | Passing results |
|---|---|
| cjfmt production | Installed and unpacked each passed 541 functional checks, 16 macro checks, 15 region checks, one configured-comment case and 21 new upstream cases. The production driver passed 9 checks and all 26 commands returned their expected statuses, including negative controls. |
| cjfmt other | Layout follow-ups 34/34, Wave 2 layout 9/9, localization 6/6, corpus 3/3 files, producer cache 16/16. |
| cjlint | 406 product + 22 controls + 26 report = **454/454**. The separate localization script also passed. |
| cjpm | **65/65** unit cases via direct SDK `cjc --test`, covering command 5, config 16, implement 43 and watcher 1. No skipped cases. |
| LSP contracts | **71/71** checks across core 17, semantic 28, completion 7 and rename/export 19. |
| LSP clients | **103/103** process sessions including 26 upstream completion and 8 macro hover sessions. The analysis SDK controls used a scratch module tree and a disposable leaf CJO. |
| cjprof | Report regressions 14/14, category and cache checks 113/113, CLI 460/460, CLI compatibility 154/154, HTTP 74/74, retained-size probe 4/4. The report help expectation was aligned with the existing compatibility suite and now also checks usage text. |

The SDK `cjpm test` wrapper stopped before execution. Its export-for-test step rejects the existing private extensions of `PackageSource` and `CompilerOptions` in `build_parallel.cj`. Direct test compilation used the same packages, linked dependencies and fixtures. No extensions were changed to bypass this limitation.

LSP completion recovery probes at most one expression per failed analysis on the worker, copies only candidate strings and releases the probe AST. It leaves published diagnostics, rename bindings, request queues and Wave 3 cache logic intact. Linux formatter directory operations use held descriptors, no-follow component opens, `statx` and `/proc/self/fd`. Windows and macOS use path checks plus open-handle metadata and do not have the same descriptor-relative traversal. Only Linux was exercised at runtime. The Windows directory module cross-compiled with stubs and the macOS branch received a syntax check only. OHOS checks cover argument construction, without an OHOS runtime.

## Working tree diff

Counts against `82ebaf3e` include new source and test files and exclude this report.

| Package | Files | Added | Removed |
|---|---:|---:|---:|
| cjfmt | 8 | 416 | 55 |
| cjlint | 2 | 29 | 10 |
| cjpm | 18 | 218 | 48 |
| cjprof | 8 | 165 | 39 |
| hle | 2 | 21 | 1 |
| lsp | 7 | 264 | 18 |
| **Total** | **45** | **1,113** | **171** |

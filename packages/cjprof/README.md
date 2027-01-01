# cjprof

`cjprof` analyzes Cangjie heap dumps and records CPU call chains. The command implementation, heap parser, graph analysis, snapshot API, HTTP service, ELF symbols, recorder and report generation are Cangjie source in `src/`. The Java API retains its existing package and model classes.

Use a matching compiler, standard library and runtime for Linux x86-64 or Windows x64.

Linux stack reports decode common Itanium function names, including class members, constructors, destructors and basic template types. Unsupported or malformed names are shown as recorded.

## Build and install

On Windows select the native JDK (including win32 JNI headers), MinGW C compiler and x64 PE reader. The CLI analyzes saved heap files; Linux perf recording and live signal-based heap dumps return an error. Java loads cjprof-jni.dll from the installed lib directory; keep its dependent DLLs on the process DLL search path.

The build uses Node.js, `cjc`, a C compiler, a JDK with JNI headers and Lombok. The C compiler builds the runtime bootstrap in `native/jni-bootstrap.c`. On Linux the linker also needs `libatomic` and `libdl`. Run the following from the repository root.

```console
node packages/cjprof/build/build.mjs build --sdk /absolute/matching-sdk \
  --jni-home /absolute/jdk --runtime-header /absolute/matching-runtime/Cangjie.h \
  --lombok-jar /absolute/lombok.jar --build-dir /absolute/build/product
node packages/cjprof/build/build.mjs install --build-dir /absolute/build/product --prefix /absolute/install
```

An installed directory contains `bin/cjprof`, `lib/libcjprof-cangjie.so`, `lib/libcjprof-jni.so`, `share/java/cjprof.jar`, `config/static/` and `build-facts.json`. Keep these paths together when archiving or moving it. The selected SDK runtime remains an external dependency:

```console
export CANGJIE_HOME=/absolute/matching-sdk
export LD_LIBRARY_PATH="$CANGJIE_HOME/runtime/lib/linux_x86_64_cjnative:$CANGJIE_HOME/tools/lib"
/absolute/install/bin/cjprof --help
```

## Use

```console
cjprof heap -i heap.data
cjprof heap -i heap.data --json
cjprof heap -i heap.data --show-thread
cjprof heap -i heap.data '--show-reference=SomeClass;AnotherClass' --depth 10
cjprof heap -i heap.data --dump-report=8080
cjprof heap --dump PID --output live.data
cjprof record -f 499 -o samples.data -- program arg
cjprof record -p PID -o samples.data
cjprof report -i samples.data
cjprof report -i samples.data -F -o FlameGraph.svg
```

Heap/report input and record/dump output default to `cjprof.data`. HTTP tries the requested port and then up to 99 successors. Its first run writes `<input>.cjprof.db`; a later run consumes the compatible packed version-2 cache. Dump uses the target runtime's SIGUSR1 protocol. On Linux, a cross-device dump stages a complete copy beside the destination before replacing it. Exit 0 means the move finished. A copy or replacement failure exits 1 and leaves the produced source and any previous destination intact. Exit 2 means the destination already contains the published dump, but the source could not be removed; the diagnostic identifies both paths. Use the published file and clean up the source separately. Record uses Linux perf events and ptrace permissions; denial is an error. SIGINT stops recording, detaches an attached target, and terminates the exact target launched by the profiler.

For Java, compile against `share/java/cjprof.jar`, supply `-Djava.library.path=/absolute/install/lib`, and set the selected SDK library environment above. Also preload the selected JDK signal chaining library before starting the JVM: `LD_PRELOAD=/absolute/jdk/lib/libjsig.so /absolute/jdk/bin/java ...`. The JVM and Cangjie runtime both install signal handlers; without this JDK support, `-Xcheck:jni` reports modified JVM handlers. Call `com.cjprof.jni.Cjprof.initialize()` before using its snapshot methods. Neither C++ headers nor a C++ API library are installed by this producer.

## Installed product tests

Run the CLI tests before the HTTP and Java tests so they can reuse the generated heap dump.

```sh
node packages/cjprof/tests/cangjie-functional.mjs /absolute/install/bin/cjprof "$work/cli"
node packages/cjprof/tests/cangjie-http.mjs /absolute/install "$work/cli/diamond-2-8.data" "$work/http"
node packages/cjprof/tests/cangjie-jni.mjs /absolute/install "$JAVA_HOME" "$work/cli" "$work/jni"
```

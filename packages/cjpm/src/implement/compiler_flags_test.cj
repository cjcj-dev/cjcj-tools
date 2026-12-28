package cjpm.implement

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*
import cjpm.config.*

@Test
class CompilerFlagsTest {
    // The token after a value option is its value, even if it looks like another option.
    @TestCase
    func valueOptionsConsumeNextToken(): Unit {
        for (option in ["--wasm-wit", "--wasm-world", "--wasm-adapter", "--runtime-abi", "--target-features", "--pgo-use",
            "--plugin", "--plugin-option",
            "--target", "--output-type", "--compile-target", "--int-overflow", "--sanitize", "--jobs", "-j", "-Woff", "-Won",
            "--error-count-limit", "--backend", "--mock", "--obf-level", "--stack-trace-format"]) {
            @Expect(hasLtoCompileOption("${option} --lto=full"), false)
            @Expect(hasLtoCompileOption("${option} value --lto=full"), true)
        }
    }

    // cjc reads these values only in the joined form.
    @TestCase
    func joinedOptionsKeepNextToken(): Unit {
        for (option in ["--pgo-gen", "--pgo-instr-gen", "--time-trace", "--emit-chir", "--freestanding", "--diff-opt", "--wasm-async"]) {
            @Expect(hasLtoCompileOption("${option} --lto=full"), true)
        }
    }

    @TestCase
    func componentTargets(): Unit {
        for ((alias, canonical, layout) in [("wasm32-wasip2", "wasm32-unknown-wasip2", "wasm32_wasip2_cjnative"),
            ("wasm32-wasip3", "wasm32-unknown-wasip3", "wasm32_wasip3_cjnative")]) {
            for (target in [alias, canonical]) {
                @Expect(canonicalWasmTarget(target), Some(canonical))
                @Expect(wasmSdkLayout(target), layout)
                @Expect(makeTargetExeName("demo", target), "demo.wasm")
                @Expect(isWasmWasiTarget(target), false)
            }
        }
        @Expect(wasmSdkLayout("wasm32-wasip1"), "wasm32_wasi_cjnative")
        @Expect(wasmSdkLayout("wasm32-js"), "wasm32_js_cjnative")
        @Expect(canonicalWasmTarget("wasm32-wasip1"), Some("wasm32-unknown-wasi"))
        @Expect(canonicalWasmTarget("wasm32-wasip4"), None<String>)
    }
}

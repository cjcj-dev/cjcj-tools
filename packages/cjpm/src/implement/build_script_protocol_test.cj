// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.env.*
import std.fs.*
@When[os != "Windows"]
import std.process.execute
import std.unittest.*
import std.unittest.testmacro.*
import cjpm.toml.*
import stdx.serialization.serialization.DataModel
import cjpm.config.*

private func parseManifest(text: String): TomlInfo {
    TomlInfo.deserialize(DataModel.fromToml(Decoder(text.toArray()).decode()))
}

private func envOf(env: ArrayList<(String, String)>): HashMap<String, String> {
    HashMap<String, String>(env)
}

private func pairsOf(items: ArrayList<(String, String)>): Array<String> {
    items.iterator().map { item => "${item[0]}|${item[1]}" } |> collectArray
}

private func withScratch(action: (Path) -> Unit): Unit {
    let scratch = Directory.createTemp(getTempDirectory())
    try {
        action(Path(getCanonicalPath(scratch.toString())))
    } finally {
        remove(scratch, recursive: true)
    }
}

private func write(path: Path, text: String): Unit {
    if (!exists(path.parent)) {
        Directory.create(path.parent, recursive: true)
    }
    File.writeTo(path, text.toArray())
}

// A package directory with a counting stand-in for the compiled script.
private class ScriptFixture {
    let root: Path
    let output: String
    var runs = 0
    var links = "demo"
    var succeeds = true
    let env = ArrayList<(String, String)>([("TARGET", "x86_64-unknown-linux-gnu"), ("NUM_JOBS", "4")])

    init(root: Path, output: String) {
        this.root = root
        this.output = output
        if (!exists(root.join("cjpm.toml"))) {
            write(root.join("cjpm.toml"), "[package]\n")
            write(root.join("build.cj"), "main() {}\n")
            write(root.join("script.exe"), "exe")
            write(root.join("src").join("lib.cj"), "package demo\n")
            write(root.join("input.txt"), "one")
        }
    }

    func context(): BuildScriptContext {
        BuildScriptContext(moduleName: "demo", manifestDir: root.toString(),
            scriptPath: root.join("build.cj").toString(), scriptExe: root.join("script.exe").toString(),
            links: links, outDir: root.join("target").join("out").toString(), env: env)
    }

    func execute(): ?BuildScriptOutput {
        executeBuildScript(context()) { _ =>
            runs++
            (succeeds, output, "")
        }
    }
}

@Test
func buildScriptDirectivesAreParsed(): Unit {
    let output = parseBuildScriptOutput("""
plain log line
 cjpm::cjc-arg=--indented-is-not-a-directive
cjpm::rerun-if-changed=native/a.c
cjpm:rerun-if-env-changed=FOO_DIR
cjpm::link-lib=plain
cjpm::link-lib=static=foo
cjpm::link-lib=dylib=bar
cjpm::rustc-link-lib=framework=Security
cjpm::link-search=native=/opt/lib
cjpm::link-search=rel=dir
cjpm::link-arg=-Wl,-z,now
cjpm::cjc-arg=-Woff=all
cjpm::cjc-cfg=feature_x
cjpm::cjc-cfg=backend="llvm"
cjpm::cjc-env=GIT_HASH=a=b
cjpm::metadata=include=/usr/include
cjpm::warning=careful
cjpm:future-key=1
""")
    @Assert(output.rerunPaths.toArray(), ["native/a.c"])
    @Assert(output.rerunEnvs.toArray(), ["FOO_DIR"])
    @Assert(pairsOf(output.linkLibs), ["|plain", "static|foo", "dylib|bar", "framework|Security"])
    @Assert(pairsOf(output.linkSearches), ["native|/opt/lib", "all|rel=dir"])
    @Assert(output.linkArgs.toArray(), ["-Wl,-z,now"])
    @Assert(output.cjcArgs.toArray(), ["-Woff=all"])
    @Assert(pairsOf(output.cjcCfgs), ["feature_x|true", "backend|llvm"])
    @Assert(pairsOf(output.cjcEnvs), ["GIT_HASH|a=b"])
    @Assert(pairsOf(output.metadata), ["include|/usr/include"])
    @Assert(output.warnings.size, 2)
    @Assert(output.warnings[0], "careful")
    @Assert(output.errors.isEmpty())
    @Assert(output.invalid.isEmpty())
}

@Test
func malformedBuildScriptDirectivesAreRejected(): Unit {
    for (line in ["cjpm::link-lib", "cjpm::link-lib=", "cjpm::link-lib=shared=x", "cjpm::cjc-env=NOVALUE",
        "cjpm::metadata==x", "cjpm::cjc-cfg==x"]) {
        let output = parseBuildScriptOutput(line)
        @Assert(output.invalid.size, 1)
        @Assert(!reportBuildScriptErrors("demo", output))
    }
    @Assert(parseBuildScriptOutput("cjpm\nhello cjpm::error=x\r\n").isEmpty())
    @Assert(parseBuildScriptOutput("cjpm::link-lib=z\r\n").linkLibs[0][1], "z")
}

@Test
func buildScriptTargetsAreClassified(): Unit {
    let expected = [
        ("x86_64-unknown-linux-gnu", "linux", "x86_64", "gnu", "unix", "64"),
        ("aarch64-linux-musl", "linux", "aarch64", "musl", "unix", "64"),
        ("aarch64-linux-android31", "android", "aarch64", "", "unix", "64"),
        ("aarch64-linux-ohos", "ohos", "aarch64", "", "unix", "64"),
        ("arm-linux-ohos", "ohos", "arm", "", "unix", "32"),
        ("arm64-apple-darwin", "macos", "aarch64", "", "unix", "64"),
        ("aarch64-apple-ios17-simulator", "ios", "aarch64", "sim", "unix", "64"),
        ("x86_64-w64-mingw32", "windows", "x86_64", "mingw", "windows", "64"),
        ("x86_64-pc-windows-msvc", "windows", "x86_64", "msvc", "windows", "64"),
        ("wasm32-unknown-wasi", "wasi", "wasm32", "", "wasm", "32"),
        ("wasm32-unknown-js", "none", "wasm32", "", "wasm", "32")
    ]
    for ((triple, os, arch, env, family, width) in expected) {
        let target = BuildScriptTarget(triple)
        @Assert(target.os, os)
        @Assert(target.arch, arch)
        @Assert(target.env, env)
        @Assert(target.family, family)
        @Assert(target.pointerWidth, width)
    }
}

@Test
func buildScriptInputsBecomeEnvironment(): Unit {
    let inputs = BuildScriptInputs()
    inputs.outDir = "/t/out"
    inputs.target = "aarch64-linux-ohos"
    inputs.host = "x86_64-unknown-linux-gnu"
    inputs.numJobs = "8"
    inputs.optLevel = "s"
    inputs.manifestDir = "/p"
    inputs.targetDir = "/t"
    inputs.links = "z"
    inputs.pkgName = "zlib"
    inputs.pkgVersion = "1.2.3"
    inputs.cjc = "/sdk/bin/cjc"
    inputs.ar = "/usr/bin/ar"
    inputs.sdkRoot = "/sdk"
    inputs.depMetadata.add(("my-lib", "include.dir", "/inc"))
    let env = envOf(inputs.toEnv())
    for ((name, value) in [("OUT_DIR", "/t/out"), ("CJPM_TARGET_DIR", "/t"), ("TARGET", "aarch64-linux-ohos"),
        ("HOST", "x86_64-unknown-linux-gnu"), ("NUM_JOBS", "8"), ("OPT_LEVEL", "s"), ("DEBUG", "false"),
        ("PROFILE", "release"), ("CJPM_MANIFEST_DIR", "/p"), ("CJPM_MANIFEST_LINKS", "z"),
        ("CJPM_PKG_NAME", "zlib"), ("CJPM_PKG_VERSION", "1.2.3"), ("CJPM_CJC", "/sdk/bin/cjc"),
        ("CJPM_AR", "/usr/bin/ar"), ("CJPM_SDK_ROOT", "/sdk"), ("CJPM_CFG_TARGET_OS", "ohos"),
        ("CJPM_CFG_TARGET_ARCH", "aarch64"), ("CJPM_CFG_TARGET_ENV", ""), ("CJPM_CFG_TARGET_FAMILY", "unix"),
        ("CJPM_CFG_TARGET_POINTER_WIDTH", "64"), ("CJPM_CFG_UNIX", "1"), ("DEP_MY_LIB_INCLUDE_DIR", "/inc")]) {
        @Assert(env.get(name), Some(value))
    }
    @Assert(!env.contains("CJPM_CFG_WINDOWS"))

    let windows = BuildScriptInputs()
    windows.target = "x86_64-w64-mingw32"
    windows.isDebug = true
    let windowsEnv = envOf(windows.toEnv())
    @Assert(windowsEnv.get("CJPM_CFG_WINDOWS"), Some("1"))
    @Assert(windowsEnv.get("PROFILE"), Some("debug"))
    @Assert(windowsEnv.get("DEBUG"), Some("true"))
    @Assert(!windowsEnv.contains("CJPM_CFG_UNIX"))
    @Assert(!windowsEnv.contains("CJPM_MANIFEST_LINKS"))
}

@Test
func buildScriptOptLevelFollowsOptions(): Unit {
    @Assert(buildScriptOptLevel(None, "", true), "0")
    @Assert(buildScriptOptLevel(None, "", false), "2")
    @Assert(buildScriptOptLevel(None, "-Woff all -O3", false), "3")
    @Assert(buildScriptOptLevel(Some("z"), "-O3", false), "z")
    @Assert(buildScriptOptLevel(None, #"-Os --cfg="value=before -O3 after""#, false), "s")
    @Assert(buildScriptOptLevel(None, #"--link-option "-O3""#, true), "0")
    @Assert(buildScriptOptLevel(None, #"--cfg "value= -O3 " -O -Oz"#, false), "z")
}

@Test
func buildScriptRerunsWhenWatchedFileChanges(): Unit {
    withScratch { root =>
        let fixture = ScriptFixture(root, "cjpm::rerun-if-changed=input.txt\ncjpm::cjc-cfg=a=b\n")
        @Assert(fixture.execute().isSome())
        let cached = fixture.execute().getOrThrow()
        @Assert(fixture.runs, 1)
        @Assert(pairsOf(cached.cjcCfgs), ["a|b"])
        // Files which were not named do not matter once a directive was printed.
        write(root.join("src").join("lib.cj"), "package demo\n// changed\n")
        fixture.execute()
        @Assert(fixture.runs, 1)
        // The same size within the same second still counts as a change.
        write(root.join("input.txt"), "two")
        fixture.execute()
        fixture.execute()
        @Assert(fixture.runs, 2)
        remove(root.join("input.txt"))
        fixture.execute()
        // A missing file is never up to date.
        fixture.execute()
        @Assert(fixture.runs, 4)
    }
}

@When[os != "Windows"]
@Test
func buildScriptDetectsLargeSameSecondRewrite(): Unit {
    withScratch { root =>
        let fixture = ScriptFixture(root, "cjpm::rerun-if-changed=watched.dat\n")
        let path = root.join("watched.dat")
        let bytes = Array<Byte>(1048577, repeat: b'A')
        func rewrite(): Unit {
            File.writeTo(path, bytes)
            // Pin both writes to the same second even if the test spans a clock tick.
            let env = HashMap<String, String>([("TZ", "UTC0")])
            @Assert(execute("/usr/bin/touch", ["-t", "202311142213.20", path.toString()], environment: env), 0)
            @Assert(FileInfo(path).lastModificationTime.toUnixTimeStamp().toSeconds(), 1700000000)
        }
        rewrite()
        @Assert(fixture.execute().isSome())
        @Assert(fixture.execute().isSome())
        @Assert(fixture.runs, 1)
        bytes.fill(b'B')
        rewrite()
        @Assert(fixture.execute().isSome())
        @Assert(fixture.runs, 2)
        // A change in just the short final chunk must also invalidate the record.
        bytes[bytes.size - 1] = b'A'
        rewrite()
        @Assert(fixture.execute().isSome())
        @Assert(fixture.execute().isSome())
        @Assert(fixture.runs, 3)
    }
}

@Test
func buildScriptWatchesDirectoriesRecursively(): Unit {
    withScratch { root =>
        write(root.join("native").join("deep").join("a.c"), "int a;")
        let fixture = ScriptFixture(root, "cjpm::rerun-if-changed=native\n")
        fixture.execute()
        fixture.execute()
        @Assert(fixture.runs, 1)
        write(root.join("native").join("deep").join("b.c"), "int b;")
        fixture.execute()
        @Assert(fixture.runs, 2)
    }
}

@Test
func buildScriptRerunsWhenEnvironmentChanges(): Unit {
    let name = "CJPM_BUILD_SCRIPT_TEST_VARIABLE"
    removeVariable(name)
    withScratch { root =>
        let fixture = ScriptFixture(root, "cjpm::rerun-if-env-changed=${name}\n")
        fixture.execute()
        fixture.execute()
        @Assert(fixture.runs, 1)
        // Unset and empty are different states.
        setVariable(name, "")
        fixture.execute()
        @Assert(fixture.runs, 2)
        setVariable(name, "value")
        fixture.execute()
        fixture.execute()
        @Assert(fixture.runs, 3)
        // Inputs set by cjpm count too, except for the number of jobs.
        fixture.env[1] = ("NUM_JOBS", "16")
        fixture.execute()
        @Assert(fixture.runs, 3)
        fixture.env[0] = ("TARGET", "aarch64-linux-ohos")
        fixture.execute()
        @Assert(fixture.runs, 4)
        fixture.env.add(("DEP_Z_ROOT", "/z"))
        fixture.execute()
        @Assert(fixture.runs, 5)
        write(root.join("script.exe"), "rebuilt exe")
        fixture.execute()
        @Assert(fixture.runs, 6)
    }
    removeVariable(name)
}

@Test
func buildScriptWatchesPackageByDefault(): Unit {
    withScratch { root =>
        let fixture = ScriptFixture(root, "cjpm::link-lib=z\n")
        fixture.execute()
        // Output directories, the lock file and nested packages are not part of the package.
        write(root.join("target").join("x.o"), "object")
        write(root.join("build-script-cache").join("log"), "log")
        write(root.join("cjpm.lock"), "lock")
        write(root.join("nested").join("cjpm.toml"), "[package]\n")
        // cjpm renames the script while it compiles the package.
        rename(root.join("build.cj"), to: root.join("build.cj.bak"))
        fixture.execute()
        @Assert(fixture.runs, 1)
        rename(root.join("build.cj.bak"), to: root.join("build.cj"))
        write(root.join("src").join("new.cj"), "package demo\n")
        fixture.execute()
        @Assert(fixture.runs, 2)
    }
}

@Test
func buildScriptErrorAbortsAndIsNotCached(): Unit {
    withScratch { root =>
        let fixture = ScriptFixture(root, "cjpm::rerun-if-changed=input.txt\ncjpm::error=libfoo not found\n")
        @Assert(fixture.execute().isNone())
        @Assert(fixture.execute().isNone())
        @Assert(fixture.runs, 2)

        let failing = ScriptFixture(root, "cjpm::rerun-if-changed=input.txt\n")
        failing.succeeds = false
        @Assert(failing.execute().isNone())
        failing.succeeds = true
        @Assert(failing.execute().isSome())
        @Assert(failing.runs, 2)
        // Damaged records are ignored.
        write(root.join("target").join("out").join(".cjpm-build-out.json"), "{broken")
        @Assert(failing.execute().isSome())
        @Assert(failing.runs, 3)
    }
}

@Test
func buildScriptMetadataReachesDirectDependentsOnly(): Unit {
    let registry = BuildScriptRegistry()
    let native = parseBuildScriptOutput("cjpm::metadata=include-dir=/inc\ncjpm::link-lib=static=z\ncjpm::link-search=/z\n")
    native.links = "z-ng"
    let middle = parseBuildScriptOutput("cjpm::link-arg=-pthread\ncjpm::cjc-cfg=has_z=1\ncjpm::cjc-arg=-Woff=all\n")
    registry.outputs["/native"] = native
    registry.outputs["/middle"] = middle
    registry.addModule("/native", ArrayList<String>())
    registry.addModule("/middle", ArrayList<String>(["/native"]))
    registry.addModule("/app", ArrayList<String>(["/middle"]))

    let metadata = registry.depMetadata("/middle")
    @Assert(metadata.size, 1)
    @Assert(depMetadataName(metadata[0][0], metadata[0][1]), "DEP_Z_NG_INCLUDE_DIR")
    @Assert(metadata[0][2], "/inc")
    @Assert(registry.depMetadata("/app").isEmpty())

    // Link directives are transitive, compile directives are not.
    let linux = "x86_64-unknown-linux-gnu"
    @Assert(registry.linkArgs("/app", linux).toArray(), ["--link-option", "-pthread", "-L", "/z", "-l", ":libz.a"])
    @Assert(registry.linkArgs("/native", "arm64-apple-darwin").toArray(), ["-L", "/z", "-l", "z"])
    @Assert(registry.compileArgs("/middle").toArray(), ["--cfg", "has_z=1", "-Woff=all"])
    @Assert(registry.compileArgs("/app").isEmpty())
}

@Test
func buildScriptsRunProducersFirst(): Unit {
    let graph = HashMap<String, ArrayList<String>>([("app", ArrayList<String>(["b", "a"])),
        ("b", ArrayList<String>(["a"])), ("a", ArrayList<String>(["app"]))])
    @Assert(producersFirst(ArrayList<String>(["app", "a", "b"])) { name => graph[name] }.toArray(), ["a", "b", "app"])
}

@Test
func buildScriptManifestFieldsAreParsed(): Unit {
    let manifest = parseManifest("""
[package]
name = "demo"
links = "z"
build = "scripts/gen.cj"
[script-dependencies]
old = { path = "old" }
both = { path = "script" }
[build-dependencies]
both = { path = "build" }
""")
    @Assert(manifest.pkg.links, "z")
    @Assert(findBuildScript(manifest, "/p"), getPath("/p", "scripts/gen.cj"))
    @Assert(manifest.pkg.hasBuildDependencies)
    let dependencies = manifest.getBuildDependencies("/p", "x86_64-unknown-linux-gnu", false).getOrThrow()
    @Assert(dependencies.size, 2)
    @Assert(dependencies["both"].path, Some("build"))

    @Assert(findBuildScript(parseManifest("[package]\nname = \"demo\"\n"), "/p"), Path("/p").join("build.cj").toString())
    @Assert(findBuildScript(parseManifest("[package]\nname = \"demo\"\nbuild = false\n"), "/p"), "")
}

@Test
func legacyBuildScriptsKeepTheirHooks(): Unit {
    withScratch { root =>
        let manifest = parseManifest("[package]\nname = \"demo\"\nversion = \"1.0.0\"\n")
        func configFor(source: String): ScriptConfig {
            write(root.join("build.cj"), source)
            makeScriptConfigByToml(root.toString(), root.toString(), manifest, false, false, false).getOrThrow()
        }
        let legacy = configFor("main() { println(\"pre-build\") }")
        @Assert(!legacy.usesDirectives)
        @Assert(!skipsHook(legacy, "pre-build"))
        @Assert(!skipsHook(legacy, "post-test"))

        let directive = configFor("main() { println(\"cjpm::link-lib=z\") /* post-build */ }")
        @Assert(directive.usesDirectives)
        @Assert(skipsHook(directive, "pre-build"))
        @Assert(skipsHook(directive, "pre-test"))
        @Assert(!skipsHook(directive, "post-build"))

        // Dependency metadata exists only once the scripts of the dependencies ran.
        @Assert(configFor("main() { println(getVariable(\"DEP_Z_ROOT\")) }").usesDirectives)
    }
}

@Test
func sourcesNextToTheScriptAreNotScanned(): Unit {
    withScratch { root =>
        write(root.join("build.cj"), "not valid source")
        write(root.join("prepare.cj"), "main(): Int64 { 0 }\n")
        @Assert(getScriptDepLink(root.join("prepare.cj").toString(), BuildConfig()).isSome())
    }
}

@Test
func compilerOptionIsExtracted(): Unit {
    withScratch { root =>
        let compiler = root.join("cjc").toString()
        write(Path(compiler), "")
        let args = extractCompilerOption(["build", "--cjc", compiler, "-V"]).getOrThrow()
        @Assert(args, ["build", "-V"])
        @Assert(compileTool(), compiler)
        @Assert(extractCompilerOption(["--cjc=${compiler}", "run", "--run-args", "--cjc", "--", "--cjc"]).getOrThrow(),
            ["run", "--run-args", "--cjc", "--", "--cjc"])
        @Assert(extractCompilerOption(["build", "--cjc"]).isNone())
        @Assert(extractCompilerOption(["build", "--cjc", compiler + "-missing"]).isNone())
        setVariable("CJPM_CJC", compiler)
        compilerOverride = None
        extractCompilerOption(["build"])
        @Assert(compileTool(), compiler)
        removeVariable("CJPM_CJC")
    }
    compilerOverride = None
}

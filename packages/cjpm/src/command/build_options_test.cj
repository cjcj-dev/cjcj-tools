// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.command

import std.collection.*
import std.env.{getVariable, removeVariable, setVariable}
import std.unittest.*
import std.unittest.testmacro.*
import cjpm.config.*

@Test
func optLevelValidationAcceptsValidAndRejectsInvalid(): Unit {
    for (level in ["0", "1", "2", "3", "s", "z"]) {
        let cfg = BuildConfig()
        let (argMap, unparsed) = getParseOption(["--opt-level", level], BUILD_SHORT_OPTION, BUILD_LONG_OPTION)
        @Assert(unparsed.isEmpty())
        @Assert(handleOptLevelOption(argMap, cfg))
        @Assert(cfg.cliOptLevel, Some(level))
    }
    for (bad in ["", "-O1", "O2", "4", "fast"]) {
        let cfg = BuildConfig()
        let (argMap, _) = getParseOption(["--opt-level=${bad}"], BUILD_SHORT_OPTION, BUILD_LONG_OPTION)
        @Assert(!handleOptLevelOption(argMap, cfg))
        @Assert(cfg.cliOptLevel.isNone())
    }
}

@Test
func cliLinkAndCompileOptionsExpandEnvVarsAndAllowOrigin(): Unit {
    let key = "CJPM_CLI_OVERRIDE_TEST_DIR"
    let previous = getVariable(key)
    try {
        setVariable(key, "/opt/test-sdk")
        let cfg = BuildConfig()
        let args = [
            "--override-compile-option", "--trimpath \"${"$"}{${key}}/src\"",
            "--override-link-option", "${"$"}{${key}}/lib/libLLVM.so --disable-new-dtags -rpath ${"$"}{ORIGIN}/../lib",
            "--link-option", "-rpath $ORIGIN/../runtime"
        ]
        let (argMap, unparsed) = getParseOption(args, BUILD_SHORT_OPTION, BUILD_LONG_OPTION)
        @Assert(unparsed.isEmpty())
        @Assert(handleOverrideCompileOption(argMap, cfg))
        @Assert(handleOverrideLinkOption(argMap, cfg))
        @Assert(handleLinkOption(argMap, cfg))
        @Assert(cfg.cliOverrideCompileOption, "--trimpath \"/opt/test-sdk/src\"")
        @Assert(cfg.cliOverrideLinkOption, Some("/opt/test-sdk/lib/libLLVM.so --disable-new-dtags -rpath $ORIGIN/../lib"))
        @Assert(cfg.cliLinkOption, "-rpath $ORIGIN/../runtime")

        // Reject shell injection metacharacters and invalid env var names.
        let badCfg = BuildConfig()
        let (badLinkMap, _) = getParseOption(["--link-option", "a.o; rm -rf /"], BUILD_SHORT_OPTION, BUILD_LONG_OPTION)
        @Assert(!handleLinkOption(badLinkMap, badCfg))
        let (badEnvMap, _) = getParseOption(["--override-link-option", "${"$"}{123}"], BUILD_SHORT_OPTION, BUILD_LONG_OPTION)
        @Assert(!handleOverrideLinkOption(badEnvMap, badCfg))
    } finally {
        if (let Some(v) <- previous) {
            setVariable(key, v)
        } else {
            removeVariable(key)
        }
    }
}

@Test
func pluginTargetOverrides(): Unit {
    for (target in ["native", "wasm", "wasm32-wasi", ""]) {
        let config = BuildConfig()
        let (options, rest) = getParseOption(["--plugin-target=${target}"], BUILD_SHORT_OPTION, BUILD_LONG_OPTION)
        @Assert(rest.isEmpty())
        let valid = handlePluginTarget(options, config)
        @Assert(valid, target == "native" || target == "wasm")
        if (valid) { @Assert(config.pluginTarget, Some(target)) }
    }
}

@Test
func repeatedPluginFlagsPreserveValues(): Unit {
    let values = ArrayList<(String, String)>()
    let args = ["--plugin-option", "one:key=a b", "--plugin-option=two:key=1=2"]
    let (_, rest) = getParseOption(args, BUILD_SHORT_OPTION, BUILD_LONG_OPTION, values: values)
    let config = BuildConfig()
    @Assert(rest.isEmpty())
    @Assert(handlePluginFlags(values, config))
    @Assert(config.cliPluginFlags.toArray(), ["--plugin-option", "one:key=a b", "--plugin-option", "two:key=1=2"])
}

@Test
func installAndUninstallRejectInvalidBinaryNames(): Unit {
    for (name in ["", ".", "..", "a/b", "a\\b", "a:b", "a：b", "a b", "a\u{00A0}b", "程序"]) {
        @Assert(!isInstallBinaryName(name))
        @Assert(!UninstallCommand(["uninstall"]).handleUnparseArgs([name]))
    }
    @Assert(isInstallBinaryName("my-tool.1"))
    @Assert(!isInstallBinaryName("org::../app"))
    @Assert(!isInstallBinaryName("org::app::bin"))
    @Assert(isInstallBinaryName("org::app.sub") == (PATH_SPLIT_CHAR == "/"))
}

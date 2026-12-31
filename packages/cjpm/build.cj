// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

import std.env.getCommandLine
import std.fs.{Path, exists}
import std.process.executeWithOutput

@When[target != "x86_64-w64-mingw32" || os == "Windows"]
let BUILD_ARGS = ["build", "-t", "release", "--native-only"]

@When[target == "x86_64-w64-mingw32" && os != "Windows"]
let BUILD_ARGS = ["build", "-t", "release", "--target", "windows-x86_64", "--native-only"]

func stagePreBuild(): Int64 {
    let dir = Path("./build")
    let (command, script) = if (exists(dir.join("build.mjs"))) {
        ("node", "build.mjs")
    } else {
        ("python3", "build.py")
    }
    let (returnCode, stdOut, stdError) = executeWithOutput(command, [script].concat(BUILD_ARGS), workingDirectory: dir)
    println(returnCode.toString())
    println(String.fromUtf8(stdOut))
    println(String.fromUtf8(stdError))
    returnCode
}

func stagePreClean(): Int64 {
    executeWithOutput("python3", ["build.py", "clean"], workingDirectory: Path("./build"))
    0
}

main(): Int64 {
    match (getCommandLine()[1]) {
        case "pre-build" => stagePreBuild()
        case "pre-clean" => stagePreClean()
        case _ => 0
    }
}

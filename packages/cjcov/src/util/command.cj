// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjcov.util

import std.process.*
import std.fs.*
import std.collection.*
import std.argopt.*
import std.io.*

public class Command {
    public var version: Bool = false
    public var help: Bool = false
    public var keep: Bool
    public var htmldetail: Bool
    public var branches: Bool
    public var verbose: Bool
    public var xml: Bool
    public var json: Bool
    public var output: String
    public var rootArr: ArrayList<String>
    public var sourceArr: ArrayList<String>
    public var excludeArr: ArrayList<String>
    public var includeArr: ArrayList<String>

    public init(args: Array<String>) {
        let roots = ArrayList<String>()
        let sources = ArrayList<String>()
        let excludes = ArrayList<String>()
        let includes = ArrayList<String>()
        let parsed = parseArguments(args, [
            Full("root", r'r', RequiredValue, { value => roots.add(value) }),
            Full("source", r's', RequiredValue, { value => sources.add(value) }),
            Full("exclude", r'e', RequiredValue, { value => excludes.add(value) }),
            Full("include", r'i', RequiredValue, { value => includes.add(value) }),
            Full("output", r'o', RequiredValue), Full("version", r'v', NoValue),
            Full("help", r'h', NoValue), Full("keep", r'k', NoValue),
            Full("branches", r'b', NoValue), Full("xml", r'x', NoValue), Full("json", r'j', NoValue),
            Long("html", NoValue), Long("html-details", NoValue), Long("verbose", NoValue)
        ])
        if (!parsed.nonOptions.isEmpty()) { throw ArgumentParseException("Unexpected positional argument") }
        let options = parsed.options
        version = options.contains("version")
        help = options.contains("help")
        keep = options.contains("keep")
        branches = options.contains("branches")
        xml = options.contains("xml")
        json = options.contains("json")
        htmldetail = options.contains("html-details")
        verbose = options.contains("verbose")
        output = options.get("output") ?? ""
        rootArr = roots
        sourceArr = sources
        excludeArr = excludes
        includeArr = includes
    }
}

// Execute the command and store the output.
public func subprocessCallWithOutput(exeTool: String, arguments: ArrayList<String>, workingDirectory!: ?Path = None): (Bool, 
    String, String) {
    var returnCode: Int64
    var outInfo: String = ""
    var errInfo: String = ""
    try {
        let subProcess = launch(exeTool, arguments.toArray(), workingDirectory: workingDirectory, stdOut: ProcessRedirect.Pipe,
            stdErr: ProcessRedirect.Pipe)
        // Drain both pipes concurrently so the child cannot block on a full stderr pipe.
        let errInfoFuture = spawn {StringReader(subProcess.stdErrPipe).readToEnd()}
        outInfo = StringReader(subProcess.stdOutPipe).readToEnd()
        errInfo = errInfoFuture.get()
        returnCode = subProcess.wait()
        return (returnCode == 0, outInfo, errInfo)
    } catch (e: Exception) {
        eprintln(e.toString())
        return (false, outInfo, errInfo)
    }
}

public func existSpecificSymbol(path: String): Bool {
    let specialSymobls = ["|", ";", "&", ">", "<", "`", "!"]
    for (s in specialSymobls) {
        if (path.contains(s)) {
            return true
        }
    }
    return false;
}

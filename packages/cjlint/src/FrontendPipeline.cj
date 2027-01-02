package cjlint

import cjcj::frontend.{CompilerInvocation, CompilerInstance, DiagnosticEngine}
import cjcj::basic.{getLocale, setLocale, tr}
import cjcj::utils.FileUtil
import std.collection.*
import std.fs.File as SourceFile
import std.fs.{FileInfo, Directory, exists, remove}
import std.env.{getVariable, getTempDirectory}
import std.process.execute

func requireFrontendStage(ok: Bool, name: String, diagnostics: DiagnosticEngine): Unit {
    if (!ok || diagnostics.GetErrorCount() != 0) {
        diagnostics.EmitCategoryGroup()
        diagnostics.ReportErrorAndWarningCount()
        fail(tr("Frontend ${name} failed", "前端阶段 ${name} 失败"))
    }
}

// The SDK launcher sets CANGJIE_HOME to its own root. A standalone install
// without an active SDK uses the compiler SDK selected by its installer.
// -m supplies analysis modules; it does not select an executable.
private func macroCompiler(applicationRoot: String): String {
    let sdk = getVariable("CANGJIE_HOME") ??
        String.fromUtf8(SourceFile.readFrom(FileUtil.JoinPath(applicationRoot, "macro-sdk")))
    if (!FileUtil.IsAbsolutePath(sdk)) {
        fail(tr("Macro compiler SDK must be an absolute directory: " + sdk, "宏编译器 SDK 必须是绝对目录：" + sdk))
    }
    @When[os == "Windows"]
    let binary = "cjc.exe"
    @When[os != "Windows"]
    let binary = "cjc"
    let driver = FileUtil.JoinPath(FileUtil.JoinPath(sdk, "bin"), binary)
    if (!exists(driver)) { fail(tr("Missing SDK macro compiler: " + driver, "缺少 SDK 宏编译器：" + driver)) }
    return driver
}

private func compileMacroPackages(compiler: CompilerInstance, applicationRoot: String, output: String,
    userImports: ArrayList<String>): Unit {
    let opts = compiler.invocation.globalOptions
    let driver = macroCompiler(applicationRoot)
    // Runtime binding is relative to the public compiler path (keep bin/cjc
    // even if it is a symlink), independently of cjlint's own loader/config.
    opts.executablePath = driver
    opts.importPaths.add(output, at: 0)
    var i: Int64 = 0
    while (i < compiler.srcPkgs.size) {
        let pkg = compiler.srcPkgs[i]
        if (!pkg.isMacroPackage) { i++; continue }
        let args = ArrayList<String>()
        args.add("--compile-macro")
        args.add("-o")
        args.add(output)
        args.add("--import-path")
        args.add(output)
        // Standard modules for an executable macro belong to its host compiler.
        for (path in userImports) {
            args.add("--import-path")
            args.add(path)
        }
        // ParseModule has already applied the input selection. Passing -p
        // here would rediscover and compile files excluded from lint.
        for (file in pkg.files) { args.add(file.filePath) }
        let rc = execute(driver, args.toArray())
        if (rc != 0) {
            fail(tr("Macro package " + pkg.fullPackageName + ": " + driver + " exited with " + rc.toString(),
                "宏包 " + pkg.fullPackageName + "：" + driver + " 退出，返回码为 " + rc.toString()))
        }
        compiler.srcPkgs.remove(at: i)
    }
}

private func resolveAnalysisRoot(options: Options): String {
    if (!options.modules.isEmpty()) { return options.modules }
    if (let Some(home) <- getVariable("CANGJIE_HOME")) {
        if (!home.isEmpty() && exists(FileUtil.JoinPath(home, "modules"))) { return home }
    }
    // Standalone installs contain modules directly. SDKs place cjlint under tools/bin.
    if (exists(FileUtil.JoinPath(options.applicationRoot, "modules"))) { return options.applicationRoot }
    return FileUtil.GetDirPath(options.applicationRoot)
}

func analyzeWithFrontend(options: Options, selected: HashSet<String>, paths: ArrayList<String>,
    findings: ArrayList<Finding>, controls: DiagnosticControls): Bool {
    let invocation = CompilerInvocation()
    let arguments = ArrayList<String>()
    let executable = options.executable
    arguments.add(executable)
    arguments.add("--output-type=staticlib")
    for (option in options.frontendOptions) { arguments.add(option) }
    for (path in paths) { arguments.add(path) }
    if (!invocation.ParseArgs(arguments)) {
        fail(tr("Frontend rejected compiler arguments", "前端拒绝了编译器参数"))
    }
    let configuration = invocation.globalOptions
    // Keep the frontend's standard and third-party modules on the same SDK.
    let analysisRoot = resolveAnalysisRoot(options)
    configuration.cangjieHome = analysisRoot
    @When[os == "Windows"]
    let sdkCompiler = FileUtil.JoinPath(FileUtil.JoinPath(analysisRoot, "bin"), "cjc.exe")
    @When[os != "Windows"]
    let sdkCompiler = FileUtil.JoinPath(FileUtil.JoinPath(analysisRoot, "bin"), "cjc")
    configuration.executablePath = if (exists(sdkCompiler)) { sdkCompiler } else { executable }
    configuration.compilePackage = true
    configuration.moduleSrcPath = options.source
    configuration.implicitPrelude = !options.freestanding
    configuration.parseTest = true
    configuration.enableAddCommentToAst = true
    let directories = HashSet<String>()
    for (path in paths) {
        let directory = FileUtil.GetDirPath(path)
        if (!directories.contains(directory)) { configuration.packagePaths.add(directory); directories.add(directory) }
    }
    let modules = FileUtil.JoinPath(FileUtil.JoinPath(analysisRoot, "modules"), configuration.GetCangjieLibTargetPathName())
    if (!exists(modules) || !FileInfo(modules).isDirectory()) {
        fail(tr("Compiler modules directory is missing: " + modules, "缺少编译器模块目录：" + modules))
    }
    configuration.importPaths.add(modules)
    let userImports = ArrayList<String>()
    for (directory in options.importPaths) {
        if (!exists(directory) || !FileInfo(directory).isDirectory()) {
            fail(tr("Import directory is missing: " + directory, "缺少导入目录：" + directory))
        }
        let absolute = FileUtil.GetAbsPath(directory) ?? directory
        configuration.importPaths.add(absolute)
        userImports.add(absolute)
    }
    // Keep compiler diagnostics on the same locale as cjlint's own output.
    setLocale(getLocale())
    let diagnostics = DiagnosticEngine()
    let compiler = CompilerInstance(invocation, diagnostics)
    compiler.cangjieHome = analysisRoot
    compiler.cangjieModules = modules
    compiler.isCJLint = true
    compiler.buildTrie = false
    let collected = ArrayList<Finding>()
    // Conditional compilation can add virtual plugin entry files. Keep them
    // in the compiler pipeline, but only lint files selected by the caller.
    let inputs = HashSet<String>(paths)
    var macroOutput = ""
    var frontendSucceeded = true
    try {
        // Public frontend stage APIs, in CompilerInstance.Compile's actual order.
        // Each stage runs once; parse-rule source information is consumed before
        // semantic desugaring, and resolved-type rules run only after real SEMA.
        requireFrontendStage(compiler.InitCompilerInstance(), "initialization", diagnostics)
        requireFrontendStage(compiler.PerformPluginLoad(), "plugin loading", diagnostics)
        requireFrontendStage(compiler.PerformParse(), "parse", diagnostics)
        for (pkg in compiler.GetSourcePackages()) {
            for (file in pkg.files) { RuleEngine(selected, collected, file.filePath, compiler.sm, configRoot: options.config, fileID: file.begin.fileID).runParse(file) }
            checkTestQualityPackage(selected, collected, pkg)
        }
        var semantic = false
        for (id in selected) {
            if (id != "G.DCL.02" && id != "G.FMT.01" && id != "G.TST.01" && id != "G.TST.02" && id != "G.TST.03") {
                semantic = true
            }
        }
        if (semantic) {
            requireFrontendStage(compiler.PerformConditionCompile(), "conditional compilation", diagnostics)
            for (pkg in compiler.GetSourcePackages()) {
                if (pkg.isMacroPackage) {
                    macroOutput = Directory.createTemp(getTempDirectory()).toString()
                    compileMacroPackages(compiler, options.applicationRoot, macroOutput, userImports)
                    break
                }
            }
            requireFrontendStage(compiler.PerformImportPackage(), "package import", diagnostics)
            requireFrontendStage(compiler.PerformMacroExpand(), "macro expansion", diagnostics)
            requireFrontendStage(compiler.PerformIncrementalScopeAnalysis(), "AST diff", diagnostics)
            // SEMA diagnostics are also inputs to lint rules (notably G.ITF.01).
            // Keep the real frontend result through report generation. Earlier
            // stages still fail immediately, before typed AST consumption.
            let semaSucceeded = compiler.PerformSema()
            frontendSucceeded = semaSucceeded && diagnostics.GetErrorCount() == 0
            if (!frontendSucceeded) {
                diagnostics.EmitCategoryGroup()
                diagnostics.ReportErrorAndWarningCount()
            }
            // This accessor requires RunRealSema to have created the actual
            // checker. A failed stage without a typed AST must not be treated
            // as an empty successful analysis.
            compiler.GetTypeChecker()
            let manager = compiler.typeManager ?? throw IllegalStateException("Missing frontend type manager")
            let lockOrder = LockOrderCheck()
            let flowSource = FlowSourceInfo()
            for (pkg in compiler.GetSourcePackages()) {
                for (file in pkg.files) {
                    if (!inputs.contains(file.filePath)) { continue }
                    let engine = RuleEngine(selected, collected, file.filePath, compiler.sm, configRoot: options.config, fileID: file.begin.fileID)
                    engine.run(file)
                    if (selected.contains("G.VAR.01")) { flowSource.collect(file, file.filePath) }
                    if (selected.contains("P.01")) { lockOrder.collect(engine, file) }
                    runResolvedTypeRules(engine, file, manager.AsFaithfulSemaTypeManager())
                }
            }
            if (selected.contains("P.01")) { lockOrder.finish() }
            var needsCHIR = false
            for (id in dataflowRuleIds) { if (selected.contains(id)) { needsCHIR = true } }
            if (needsCHIR && frontendSucceeded && diagnostics.GetErrorCount() == 0) {
                // Preserve the formal frontend stage order and consume actual
                // CHIR packages, never the frontend's declaration summaries.
                var chirSucceeded = compiler.PerformDesugarAfterSema()
                chirSucceeded = chirSucceeded && diagnostics.GetErrorCount() == 0 && compiler.PerformGenericInstantiation()
                chirSucceeded = chirSucceeded && diagnostics.GetErrorCount() == 0 && compiler.PerformOverflowStrategy()
                chirSucceeded = chirSucceeded && diagnostics.GetErrorCount() == 0 && compiler.PerformMangling()
                if (chirSucceeded && diagnostics.GetErrorCount() == 0) {
                    for (pkg in compiler.GetSourcePackages()) {
                        for (file in pkg.files) { flowSource.collectDeclarations(file, file.filePath) }
                    }
                }
                chirSucceeded = chirSucceeded && diagnostics.GetErrorCount() == 0 && compiler.PerformCHIRCompilation()
                frontendSucceeded = chirSucceeded && diagnostics.GetErrorCount() == 0
                if (frontendSucceeded) {
                    let data = compiler.chirData ?? throw IllegalStateException("CHIR compilation produced no data")
                    let previous = data.GetCurrentArenaPackage()
                    try {
                        for (arena in data.GetAllArenaPackages()) {
                            data.SetCurrentArenaPackage(Some(arena))
                            runDataflowRules(selected, collected, arena, options.config, flowSource)
                        }
                    } finally {
                        data.SetCurrentArenaPackage(previous)
                    }
                    frontendSucceeded = diagnostics.GetErrorCount() == 0
                } else {
                    diagnostics.EmitCategoryGroup()
                    diagnostics.ReportErrorAndWarningCount()
                }
            }
        }
        // Findings from different rules can interleave. Parse each file's
        // suppression directives once without regrouping the diagnostics.
        let directives = HashMap<String, ArrayList<IgnoreDirective>>()
        for (finding in collected) {
            if (!inputs.contains(finding.file)) { continue }
            if (!directives.contains(finding.file)) {
                let source = String.fromUtf8(SourceFile.readFrom(finding.file))
                directives[finding.file] = controls.directives(source)
            }
            if (controls.retain(finding, directives[finding.file])) { findings.add(finding) }
        }
        return frontendSucceeded
    } finally {
        try { compiler.FreeCHIRData() }
        finally {
            try { compiler.JoinDestroyASTResources() }
            finally {
                try { diagnostics.close() }
                finally { if (!macroOutput.isEmpty()) { remove(macroOutput, recursive: true) } }
            }
        }
    }
}

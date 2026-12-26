// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.fs.*
import std.regex.*
import cjpm.toml.Encoder as EncoderToml
import cjpm.util.tr
import cjpm.config.*

// Command init implement.
public func doInit(name: String, path: String, outputType: OutputType, initExperimental: Bool, initWorkspace: Bool, typeFlag: Bool): Bool {
    var rootPkgName: String = ""
    var modPath: String = ""

    if (initWorkspace) {
        if (initExperimental) {
            eprintln(tr("Error: cannot use flag '--workspace' together with '--experimental'",
                "错误：标志 '--workspace' 不能与 '--experimental' 同时使用"))
            return false
        }
        addIgnoreInfo(name, path, typeFlag)
        modPath = DIR_CURRENT
        rootPkgName = WORKSPACE_NAME
    } else {
        try {
            (rootPkgName, modPath) = initModule(name, path).getOrThrow()
        } catch (_: NoneValueException) {
            return false
        }
    }

    if (initWorkspace) {
        if (!createWorkspace()) {
            return false
        }
    } else {
        if (!createModule(rootPkgName, modPath, outputType, initExperimental)) {
            return false
        }
    }

    return true
}

func addIgnoreInfo(name: String, path: String, typeFlag: Bool): Unit {
    if (!name.isEmpty()) {
        eprintln(tr("Warning: initialize a workspace, the '--name' option is ignored",
            "警告：正在初始化工作空间，选项 '--name' 将被忽略"))
    }
    if (!path.isEmpty()) {
        eprintln(tr("Warning: initialize a workspace, the '--path' option is ignored",
            "警告：正在初始化工作空间，选项 '--path' 将被忽略"))
    }
    if (typeFlag) {
        eprintln(tr("Warning: initialize a workspace, the '--type' option is ignored",
            "警告：正在初始化工作空间，选项 '--type' 将被忽略"))
    }
}

// Init root package name and module path
func initModule(name: String, path: String): Option<(String, String)> {
    if (!name.isEmpty() && !nameCheck(name)) {
        return Option.None
    }

    var rootPkgName: String = name
    var modPath: String = ""

    if (!path.isEmpty()) {
        if (rootPkgName.isEmpty()) {
            var clearPath: String = path
            while (clearPath.endsWith(PATH_SPLIT_CHAR)) {
                clearPath = clearPath.removeSuffix(PATH_SPLIT_CHAR)
            }
            let dirIndex = clearPath.lastIndexOf(PATH_SPLIT_CHAR) ?? -1
            rootPkgName = clearPath[dirIndex + 1..clearPath.size]
            if (!nameCheck(rootPkgName)) {
                eprintln(tr("Error: root package name '${rootPkgName}' set by --path is wrong, " +
                    "please change --path input or set a valid name by option --name",
                    "错误：由 --path 得到的根包名 '${rootPkgName}' 不正确，请修改 --path，或用选项 --name 设置有效的名称"))
                return Option.None
            }
        }
        try {
            createDirectory(path)
            modPath = getCanonicalPath(path)
        } catch (_: Exception) {
            eprintln(tr("Error: failed to create directory ${path}", "错误：创建目录 ${path} 失败"))
            return Option.None
        }
    } else if (rootPkgName.isEmpty()) {
        try {
            var curDir = getCanonicalPath(DIR_CURRENT).split(PATH_SPLIT_CHAR)
            rootPkgName = curDir[curDir.size - 1]
        } catch (_: Exception) {
            eprintln(tr("Error: failed to read current directory", "错误：读取当前目录失败"))
            return Option.None
        }
        if (!nameCheck(rootPkgName)) {
            eprintln(tr("Error: root package name '${rootPkgName}' set by current directory is wrong, " +
                "please change directory name or set a valid name by option --name",
                "错误：由当前目录得到的根包名 '${rootPkgName}' 不正确，请修改目录名，或用选项 --name 设置有效的名称"))
            return Option.None
        }
    }

    if (modPath.isEmpty()) {
        modPath = getCanonicalPath(DIR_CURRENT)
    }

    if (!safeCheck(modPath, "")) {
        return None
    }

    return (rootPkgName, modPath)
}

// Create module files
func createModule(rootPkgName: String, modPath: String, outputType: OutputType, initExperimental: Bool): Bool {
    let configFileName: String = getPath(modPath, CONFIG_FILE_NAME)
    let srcDir: String = getPath(modPath, DIR_SRC)

    if (fileExists(configFileName)) {
        eprintln(tr("Warning: the '${CONFIG_FILE_NAME}' file already exists",
            "警告：文件 '${CONFIG_FILE_NAME}' 已存在"))
    } else if (!initTomlFile(rootPkgName, configFileName, outputType, initExperimental)) {
        return false
    }

    if (directoryExists(srcDir)) {
        return true
    }

    if (!createDirectory(srcDir)) {
        return false
    }

    if (let Exe <- outputType) {
        let mainString = "package ${rootPkgName}\n\nmain(): Int64 {\n    println(\"hello world\")\n    return 0\n}"
        if (!createAndWriteFile(Path(srcDir).join("main.cj").toString(), mainString)) {
            return false
        }
    }

    return true
}

// Create the workspace 'cjpm.toml' file
func createWorkspace(): Bool {
    let configFileName: String = getPath(DIR_CURRENT, CONFIG_FILE_NAME)
    if (fileExists(configFileName)) {
        eprintln(tr("Warning: the '${CONFIG_FILE_NAME}' file already exists",
            "警告：文件 '${CONFIG_FILE_NAME}' 已存在"))
        return true
    }

    let tomlInfo = TomlInfo(false, true)
    var dirList = ArrayList<Path>()
    for (dirInfo in getDirectoryList(DIR_CURRENT)) {
        dirList.add(dirInfo.path)
    }
    let allDirectories = ArrayList<Path>()
    do {
        var temp = ArrayList<Path>()
        for (dir in dirList) {
            allDirectories.add(dir)
            for (dirInfo in getDirectoryList(dir.toString())) {
                temp.add(dirInfo.path)
            }
        }
        dirList = temp
    } while (dirList.size != 0)

    for (dir in allDirectories) {
        let srcPath = dir.join(DIR_SRC).toString()
        let configPath = dir.join(CONFIG_FILE_NAME).toString()
        if (!directoryExists(srcPath) || !fileExists(configPath)) {
            continue
        }
        tomlInfo.workspace.members.add(getCanonicalPath(dir.toString()))
    }

    return createTomlFile(configFileName, tomlInfo)
}

// Init default cjpm.toml file.
func initTomlFile(rootPkgName: String, configFileName: String, outputType: OutputType, initExperimental: Bool): Bool {
    let (execRes, outInfo, errInfo) = execWithOutput(COMPILE_TOOL, ArrayList<String>(["-v"]))
    if (!execRes) {
        eprintln(errInfo)
        return false
    }
    let cjcVersion: String = getCjcVersion(outInfo)
    let tomlInfo: TomlInfo = TomlInfo(rootPkgName, outputType, cjcVersion)
    tomlInfo.profile.isExperimental = initExperimental
    return createTomlFile(configFileName, tomlInfo)
}

func createTomlFile(configFileName: String, tomlInfo: TomlInfo): Bool {
    try {
        var f = File(configFileName, Write)
        let enc = EncoderToml(f)
        enc.encode(tomlInfo.serialize())
        f.close()
    } catch (e: Exception) {
        eprintln(tr("Error: generate the '${CONFIG_FILE_NAME}' file failed",
            "错误：生成文件 '${CONFIG_FILE_NAME}' 失败"))
        return false
    }
    return modifyFilePermission(configFileName)
}

// Create and open a file named filePath, then write content to fileName.
public func createAndWriteFile(filePath: String, content: String, mode!: OpenMode = Write): Bool {
    if (directoryExists(filePath)) {
        eprintln(tr("Error: failed to create '${filePath}', because a directory with the same name already exists",
            "错误：无法创建 '${filePath}'，已存在同名目录"))
        return false
    }

    if (!writeFile(filePath, content, mode)) {
        return false
    }

    return modifyFilePermission(filePath)
}

public func writeFile(filePath: String, content: String, mode: OpenMode): Bool {
    let f: File = try {
        File(filePath, mode)
    } catch (e: Exception) {
        let errMsg = tr("Error: create '${filePath}' failed", "错误：创建 '${filePath}' 失败")
        match (e) {
            case fse: FSException => eprintln(errMsg + ". ${fse.message}")
            case _ => eprintln(errMsg)
        }
        return false
    }
    f.write(unsafe { content.rawData() })
    f.close()
    true
}

// Get cangjie compiler version
func getCjcVersion(input: String): String {
    let r = Regex("\\d+\\.\\d+\\.\\d+")
    match (r.find(input)) {
        case Some(op) => return (op.matchString())
        case None => return ""
    }
}
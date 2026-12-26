// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.config

@When[os == "Linux" || os == "macOS"]
import cjpm.util.tr
import std.fs.*

@When[os == "Linux" || os == "macOS"]
// change file permissions to read、write and not executable
public func modifyFilePermission(filePath: String): Bool {
    try {
        let fileInfo: FileInfo = FileInfo(filePath)
        if (!fileInfo.setReadable(true) || !fileInfo.setWritable(true) || !fileInfo.setExecutable(false)) {
            eprintln(tr("Error: failed to change permission of file '${filePath}'",
                "错误：修改文件 '${filePath}' 的权限失败"))
            return false
        }
        return true
    } catch (e: Exception) {
        eprintln(e.message)
        eprintln(tr("Error: failed to change permission of file '${filePath}'",
            "错误：修改文件 '${filePath}' 的权限失败"))
        return false
    }
}

@When[os == "Windows"]
public func modifyFilePermission(_: String): Bool {
    return true
}

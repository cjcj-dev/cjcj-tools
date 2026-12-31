// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.fs.*
import cjpm.util.tr
import cjpm.config.*

// Command uninstall implement.
public func doUninstall(root: String, uninstallList: ArrayList<String>): Bool {
    if (let Some(val) <- loadInstallList(root)) {
        installedBinList = val
    } else {
        eprintln(tr("Error: The uninstall root path `${root}` does not exist or nothing is installed here",
            "错误：卸载根路径 `${root}` 不存在，或该路径下没有已安装的内容"))
        return false
    }
    return uninstallBinaries(root, uninstallList)
}

func uninstallBinaries(root: String, uninstallList: ArrayList<String>): Bool {
    var removed = 0
    for (binName in uninstallList) {
        if (uninstallBinary(root, binName)) {
            removed++
        } else {
            eprintln(tr("Error: failed to uninstall ${binName}", "错误：卸载 ${binName} 失败"))
        }
    }
    // Persist successful removals even when another requested binary failed.
    if (removed == 0 || !saveInstallList(root)) {
        return false
    }
    return removed == uninstallList.size
}

func uninstallBinary(root: String, binName: String): Bool {
    if (!installedBinList.contains(binName)) {
        eprintln(tr("Error: ${binName} is not installed", "错误：${binName} 未安装"))
        return false
    }
    let binPath = Path(root).join(BIN).toString()
    let libPath = Path(root).join("libs").toString()
    if (!deleteFile(Path(binPath).join(makeExeName(binName)).toString()) ||
        !deleteDirectory(Path(libPath).join(binName).toString())) {
        return false
    }
    installedBinList.remove(binName)
    println(tr("successfully uninstalled ${binName}", "已成功卸载 ${binName}"))
    return true
}

// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.binary.*
import std.collection.*
import std.fs.*
import stdx.serialization.serialization.*
import stdx.encoding.json.*
import cjpm.util.tr
import cjpm.config.*
import stdx.crypto.common.CryptoException
import stdx.net.tls.common.TlsException

public func doPublish(isVerbose: Bool): Bool {
    let tomlInfo = loadModuleFile(DIR_CURRENT) ?? return false
    if (tomlInfo.isWorkSpaceConfig) {
        eprintln(tr("Error: cannot publish a workspace to central repository",
            "错误：无法将工作空间发布到中心仓"))
        return false
    }
    if (!verifyModuleConfigPre(tomlInfo, DIR_CURRENT, DIR_CURRENT, true)) {
        return false
    }

    // chech tarball and meta-data.json
    var needBundle = false

    let targetDir = getOriginTargetDirectory(TARGET, DIR_CURRENT, "", tomlInfo.pkg.targetDir, true) ?? return false
    let metaDataPath = Path(targetDir).join(META_DATA_FILE)
    let tarballPath = Path(targetDir).join("${tomlInfo.pkg.name}-${tomlInfo.pkg.version}.cjp")

    if (!fileExists(metaDataPath) || !fileExists(tarballPath)) {
        println(tr("Warning: cannot find meta-data.json or ${tomlInfo.pkg.name}-${tomlInfo.pkg.version}.cjp " +
            "in target directory '${targetDir}', run 'cjpm bundle' before publish",
            "警告：在目标目录 '${targetDir}' 中找不到 meta-data.json 或 ${tomlInfo.pkg.name}-${tomlInfo.pkg.version}.cjp，将在发布前运行 'cjpm bundle'"))
        needBundle = true
    } else {
        try {
            let metaData: MetaData = MetaData.deserialize(DataModel.fromJson(
                JsonValue.fromStr(String.fromUtf8(File.readFrom(metaDataPath)))))
            let expectSha256 = metaData.index.sha256sum
            if (!metaData.index.genFileCheckSum(tarballPath.toString()) || (metaData.index.sha256sum != expectSha256)) {
                println(tr("Warning: ${tomlInfo.pkg.name}-${tomlInfo.pkg.version}.cjp " +
                    "in target directory '${targetDir}' is broken, run 'cjpm bundle' before publish",
                    "警告：目标目录 '${targetDir}' 中的 ${tomlInfo.pkg.name}-${tomlInfo.pkg.version}.cjp 已损坏，将在发布前运行 'cjpm bundle'"))
                needBundle = true
            }
        } catch (e: CryptoException) {
            eprintln(tr("Error: ${e.message}", "错误：${e.message}"))
            eprintln(tr("Error: please ensure that openssl has been correctly installed and configured according to the \"Usage Instruction\" section of the documentation",
                "错误：请确认已按照文档中“使用说明”一节正确安装并配置 openssl"))
            return false 
        } catch (e: Exception) {
            eprintln(tr("Error: ${e.message}", "错误：${e.message}"))
            println(tr("Warning: meta-data.json in target directory '${targetDir}' is broken, " +
                "run 'cjpm bundle' before publish",
                "警告：目标目录 '${targetDir}' 中的 meta-data.json 已损坏，将在发布前运行 'cjpm bundle'"))
            needBundle = true
        }
    }

    // rebundle
    if (needBundle && !doBundle(BundleConfig(isVerbose))) {
        return false
    }

    // prepare data
    let cjpArray: ArrayList<Byte> = ArrayList<Byte>()
    if (!addDataToCjp(cjpArray, metaDataPath, "meta data") || !addDataToCjp(cjpArray, tarballPath, "tarball")) {
        return false
    }

    // publish cjp data
    try {
        if (let Some(depot) <- Depot.new()) {
            let (res, output) = depot.publish(tomlInfo, cjpArray.toArray())
            if (res) {
                return true
            }
            if (!output.isEmpty()) {
                eprintln(tr("Error: ${output}", "错误：${output}"))
            }
        }
        return false
    } catch (e: CryptoException | TlsException) {
        eprintln(tr("Error: ${e.message}", "错误：${e.message}"))
        eprintln(tr("Error: please ensure that openssl has been correctly installed and configured according to the \"Usage Instruction\" section of the documentation",
            "错误：请确认已按照文档中“使用说明”一节正确安装并配置 openssl"))
        return false
    } catch (e: Exception) {
        eprintln(tr("Error: ${e.message}", "错误：${e.message}"))
        if (e.message.contains("HttpEngine1#connect")) {
            eprintln(tr("Error: unable to connect to https server.", "错误：无法连接到 https 服务器。"))
        }
        return false
    }
}

func addDataToCjp(cjpArray: ArrayList<Byte>, dataPath: Path, dataType: String): Bool {
    try {
        let dataArray: Array<Byte> = File.readFrom(dataPath)
        if (dataType == "tarball") {
            cjpArray.add(TARBALL_VERSION_BYTE)
        } else {
            cjpArray.add(META_DATA_VERSION_BYTE)
        }
        cjpArray.add(all: size2Bytes(dataArray.size, dataType) ?? return false)
        cjpArray.add(all: dataArray)
        return true
    } catch (e: Exception) {
        eprintln(e.message)
        eprintln(tr("Error: failed to make final data while processing ${dataType}",
            "错误：处理 ${dataType} 时生成最终数据失败"))
        return false
    }
}

func size2Bytes(size: Int64, dataType: String, reportError!: (String) -> Unit = eprintln): ?Array<Byte> {
    let limit = Int64(Int32.Max)
    if (size > limit) {
        reportError(tr("Error: size of ${dataType} cannot exceed ${limit} bytes",
            "错误：${dataType} 的大小不能超过 ${limit} 字节"))
        return None
    }

    let buffer = Array<Byte>(4, repeat: 0)
    let _ = Int32(size).writeBigEndian(buffer)
    buffer.reverse()
    return buffer
}

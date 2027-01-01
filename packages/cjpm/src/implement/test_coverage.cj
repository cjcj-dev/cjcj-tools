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
import cjpm.util.PackageFqName

@When[os == "Windows"]
const TEST_GCNO_FILE: String = "$test"
@When[os != "Windows"]
const TEST_GCNO_FILE: String = "\\$test"

func collectCovData(isCov: Bool, pkgName: String): Bool {
    if (!isCov) {
        return true
    }

    var covOutput = Path(DIR_COV_OUTPUT).join(pkgName).toString()
    if (!createDirectory(covOutput)) {
        return false
    }

    if (directoryExists(BUILD_GCNO_OUTPUT) && !getFileList(BUILD_GCNO_OUTPUT).isEmpty()) {
        exec("${COPY_COMMAND} ${BUILD_GCNO_OUTPUT}${PATH_SPLIT_CHAR}* ${covOutput} ${REMOVE_OUTPUT}")
    }

    for (subFile in getFileList(TEST_GCNO_OUTPUT)) {
        let filePath = subFile.path.toString()
        if (filePath.endsWith("-${pkgName}$test.gcno")) {
            exec("${COPY_COMMAND} ${TEST_GCNO_OUTPUT}${PATH_SPLIT_CHAR}*-${pkgName}${TEST_GCNO_FILE}.gcno ${covOutput} ${REMOVE_OUTPUT}")
            break
        }
    }

    for (subFile in getFileList(DIR_CURRENT)) {
        let filePath = subFile.path.toString()
        if (filePath.endsWith(".gcda")) {
            exec("${MOVE_COMMAND} ${DIR_CURRENT}${PATH_SPLIT_CHAR}*-${pkgName}.gcda ${covOutput} ${REMOVE_OUTPUT}")
            exec("${MOVE_COMMAND} ${DIR_CURRENT}${PATH_SPLIT_CHAR}*-${pkgName}${TEST_GCNO_FILE}.gcda ${covOutput} ${REMOVE_OUTPUT}")
            break
        }
    }

    return true
}

func validateOutputAndReport(targetDir: String, pkgFullName: String, isCross: Bool): Bool {
    let output = getOutput(targetDir, pkgFullName, isCross)
    if (!fileExists(output)) {
        eprintln(tr("Error: failed to show unittest result, " +
            "please generate the '${output}' file with '--no-run' option first",
            "错误：无法显示单元测试结果，请先使用 '--no-run' 选项生成文件 '${output}'"))
        false
    } else {
        true
    }
}

func collectAllCovData(testConfig: TestConfig, pkgFullNames: Collection<PkgDescTest>): Bool {
    var successFlag = true
    for (pkgDesc in pkgFullNames) {
        if (!collectCovData(testConfig.isCov, pkgDesc.fqname.value)) {
            successFlag = false
        }
    }
    successFlag
}

func backupGcnoData(isCov: Bool, outputDir: String): Bool {
    if (!isCov) {
        return true
    }

    if (!createDirectory(outputDir)) {
        return false
    }

    for (subFile in getFileList(DIR_CURRENT)) {
        let filePath = subFile.path.toString()
        if (filePath.endsWith(".gcno")) {
            exec("${MOVE_COMMAND} *.gcno ${outputDir} ${REMOVE_OUTPUT}")
            break
        }
    }

    return true
}

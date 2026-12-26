// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.config

import cjpm.util.tr
import std.fs.*

// LTO/combine validation at cjpm.toml load time (called from verifyModuleConfigPre).

public func isLtoConfiguredInToml(tomlInfo: TomlInfo): Bool {
    !tomlInfo.profile.build.ltoValue.isEmpty() || !tomlInfo.profile.build.lto.level.isEmpty()
}

public func reportIosCombinedRequiresLto(): Unit {
    eprintln(tr("Error: on iOS, 'profile.build.combined' requires 'profile.build.lto' to be enabled; " +
        "module-level combine without LTO is not supported",
        "错误：在 iOS 上，'profile.build.combined' 要求启用 'profile.build.lto'；不支持未启用 LTO 的模块级合并"))
}

// Validate profile.build.combined field shape and emit experimental warning.
public func verifyCombinedField(cfg: TomlInfo, path: String): Bool {
    var flag = true
    let configFilePath = Path(path).join(CONFIG_FILE_NAME).toString()
    let compileTarget = getCompileTarget()
    for ((pkgName, outputType) in cfg.profile.build.combined) {
        if (pkgName != cfg.pkg.name) {
            eprintln(tr("Error: field 'profile.build.combined' in ${configFilePath} " +
                "can only be used for root package '${cfg.pkg.name}', current value is '${pkgName}'",
                "错误：${configFilePath} 中的 'profile.build.combined' 字段只能用于根包 '${cfg.pkg.name}'，当前值为 '${pkgName}'"))
            flag = false
            continue
        }
        if (isIosTarget(compileTarget)) {
            // iOS only supports module lto-combine (static root). LTO may live on the build root toml.
            if (outputType != Static) {
                eprintln(tr("Error: field 'profile.build.combined.${cfg.pkg.name}' in " +
                    "${configFilePath} must be configured as 'static' on iOS",
                    "错误：在 iOS 上，${configFilePath} 中的 'profile.build.combined.${cfg.pkg.name}' 字段必须配置为 'static'"))
                flag = false
                continue
            }
        } else if (outputType != Dynamic) {
            // Non-iOS combined modules must produce a dynamic root library.
            eprintln(tr("Error: field 'profile.build.combined.${cfg.pkg.name}' in " +
                "${configFilePath} can only be configured as 'dynamic'",
                "错误：${configFilePath} 中的 'profile.build.combined.${cfg.pkg.name}' 字段只能配置为 'dynamic'"))
            flag = false
            continue
        }
        eprintln(tr("Warning: field 'profile.build.combined' in '${configFilePath}' " +
            "is experimental, it is unstable and has some limitations, " +
            "please refer to related documentation for more details",
            "警告：'${configFilePath}' 中的 'profile.build.combined' 字段是实验性功能，尚不稳定且存在一些限制，详情请参阅相关文档"))
    }
    return flag
}

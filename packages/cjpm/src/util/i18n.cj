// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.util

import std.collection.ArrayList
import std.env.{getVariable, setVariable}

// The locale contract below is shared with cjc and the other tools: keep the precedence and normalization in step.
public enum Locale {
    | EN
    | ZH
}

public const LANG_ENV: String = "CJCJ_LANG"
const LANG_OPTION: String = "--lang"

private var activeLocale: ?Locale = None

private func normalizeLocale(raw: String): String {
    return raw.trimAscii().toAsciiLower().replace("-", "_").replace(".", "_")
}

public func parseLocaleSpec(raw: String): ?Locale {
    let value = normalizeLocale(raw)
    if (value == "zh" || value.startsWith("zh_") || value == "chinese") {
        return Some(ZH)
    }
    if (value.isEmpty() || value == "en" || value.startsWith("en_") || value == "c" || value.startsWith("c_") ||
        value == "posix") {
        return Some(EN)
    }
    return None
}

public func detectLocaleFromEnv(): Locale {
    for (name in [LANG_ENV, "LC_ALL", "LC_MESSAGES", "LANG"]) {
        let value = getVariable(name) ?? ""
        if (!value.trimAscii().isEmpty()) {
            return parseLocaleSpec(value) ?? EN
        }
    }
    return EN
}

public func isZh(): Bool {
    let locale = activeLocale ?? detectLocaleFromEnv()
    activeLocale = locale
    return match (locale) {
        case ZH => true
        case EN => false
    }
}

public func tr(en: String, zh: String): String {
    return if (isZh()) { zh } else { en }
}

/**
 * Apply the value of '--lang'. An explicit language is exported as CJCJ_LANG, so that cjc and every
 * other child process report in the same language; 'auto' leaves the environment in charge.
 */
public func applyLocaleOption(raw: String): Bool {
    if (raw.trimAscii().toAsciiLower() == "auto") {
        activeLocale = detectLocaleFromEnv()
        return true
    }
    let locale = parseLocaleSpec(raw) ?? return false
    activeLocale = locale
    setVariable(LANG_ENV, tr("en", "zh"))
    return true
}

/**
 * Consume every '--lang' before the command line is interpreted, both before and after the subcommand.
 * Arguments after '--' belong to the executed program, and the values of '--run-args', '--build-args'
 * and the compiler/linker pass-through options are not options of cjpm.
 * Returns None after reporting an invalid or missing value.
 */
public func extractLocaleOption(args: Array<String>): ?Array<String> {
    let rest = ArrayList<String>()
    let options = args.iterator()
    while (let Some(arg) <- options.next()) {
        if (arg == "--") {
            rest.add(arg)
            for (remaining in options) { rest.add(remaining) }
            break
        }
        if (arg == LANG_OPTION || arg.startsWith("${LANG_OPTION}=")) {
            var value = arg.removePrefix(LANG_OPTION).removePrefix("=")
            if (arg == LANG_OPTION) {
                if (let Some(nextArg) <- options.next()) {
                    value = nextArg
                } else {
                    eprintln(tr("Error: the '--lang' option needs a value, expected auto, zh or en",
                        "错误：选项 '--lang' 需要一个值，可选值为 auto、zh 或 en"))
                    return None
                }
            }
            if (!applyLocaleOption(value)) {
                eprintln(tr("Error: invalid value '${value}' for option '--lang', expected auto, zh or en",
                    "错误：选项 '--lang' 的值 '${value}' 无效，可选值为 auto、zh 或 en"))
                return None
            }
            continue
        }
        rest.add(arg)
        if (takesRawValue(arg) && (let Some(raw) <- options.next())) {
            rest.add(raw)
        }
    }
    return Some(rest.toArray())
}

public func takesRawValue(arg: String): Bool {
    return match (arg) {
        case "--run-args" | "--build-args" | "--link-option" | "--override-link-option" |
            "--override-compile-option" => true
        case _ => false
    }
}

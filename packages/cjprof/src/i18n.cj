// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// Licensed under Apache-2.0 with Runtime Library Exception.
package cjprof

import std.collection.ArrayList
import std.env.getVariable

// Self-contained on purpose: this tool must build against any SDK or frontend revision.
// The locale contract is shared with cjc and cjpm: keep the precedence and normalization in step.
enum Locale {
    | EN
    | ZH
}

private var activeLocale: ?Locale = None

private func parseLocaleSpec(raw: String): ?Locale {
    let value = raw.trimAscii().toAsciiLower().replace("-", "_").replace(".", "_")
    if (value == "zh" || value.startsWith("zh_") || value == "chinese") {
        return Some(ZH)
    }
    if (value.isEmpty() || value == "en" || value.startsWith("en_") || value == "c" || value.startsWith("c_") ||
        value == "posix") {
        return Some(EN)
    }
    return None
}

private func detectLocaleFromEnv(): Locale {
    for (name in ["CJCJ_LANG", "LC_ALL", "LC_MESSAGES", "LANG"]) {
        let value = getVariable(name) ?? ""
        if (!value.trimAscii().isEmpty()) {
            return parseLocaleSpec(value) ?? EN
        }
    }
    return EN
}

func tr(en: String, zh: String): String {
    let locale = activeLocale ?? detectLocaleFromEnv()
    activeLocale = locale
    return match (locale) {
        case ZH => zh
        case EN => en
    }
}

private func applyLocaleOption(raw: String): Bool {
    if (raw.trimAscii().toAsciiLower() == "auto") {
        activeLocale = detectLocaleFromEnv()
        return true
    }
    let locale = parseLocaleSpec(raw) ?? return false
    activeLocale = locale
    return true
}

/**
 * Consume every '--lang' before the command line is interpreted. Arguments after '--' are left alone.
 * For 'cjprof record' everything from the profiled command on belongs to that command.
 * Returns None after reporting an invalid or missing value.
 */
func extractLocaleOption(args: Array<String>): ?Array<String> {
    let rest = ArrayList<String>()
    let options = args.iterator().enumerate()
    while (let Some((index, arg)) <- options.next()) {
        if (arg == "--" || (!arg.startsWith("-") && operand(args, index))) {
            rest.add(all: args[index..])
            break
        }
        if (arg != "--lang" && !arg.startsWith("--lang=")) {
            rest.add(arg)
            continue
        }
        var value = arg.removePrefix("--lang").removePrefix("=")
        if (arg == "--lang") {
            if (let Some((_, nextArg)) <- options.next()) {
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
    }
    return Some(rest.toArray())
}

// True when args[at] is the command started by 'cjprof record', which ends the options of cjprof.
private func operand(args: Array<String>, at: Int64): Bool {
    let first = args.iterator().enumerate().filter { item => item[1] == "record" }.next() ?? return false
    if (at <= first[0]) {
        return false
    }
    return !["-f", "--freq", "-p", "--pid", "-o", "--output"].contains(args[at - 1])
}

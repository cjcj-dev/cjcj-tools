// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.toml

import cjpm.util.tr
import std.collection.*

enum LEXSTATE <: Hashable & Equatable<LEXSTATE> {
    | LEXNIL
    | LEXTOP
    | LEXTOPEND
    | LEXTABLESTART
    | LEXTABLEEND
    | LEXARRAYTABLEEND
    | LEXTABLENAMESTART
    | LEXTABLENAMEEND
    | LEXBARENAME
    | LEXQUOTEDNAME
    | LEXKEYSTART
    | LEXKEYEND
    | LEXKEYNAMESTART
    | LEXVALUE
    | LEXARRAYVALUE
    | LEXARRAYVALUEEND
    | LEXARRAYEND
    | LEXINLINETABLEVALUE
    | LEXINLINETABLEVALUEEND
    | LEXINLINETABLEEND
    | LEXSTRING
    | LEXMULTILINESTRING
    | LEXRAWSTRING
    | LEXMULTILINERAWSTRING
    | LEXMULTILINESTRINGESCAPE
    | LEXSTRINGESCAPE
    | LEXHEXESCAPE
    | LEXSHORTUNICODEESCAPE
    | LEXLONGUNICODEESCAPE
    | LEXNUMBERORDATESTART
    | LEXNUMBERORDATE
    | LEXDATETIME
    | LEXPARTIALTIME
    | LEXHEXINTEGER
    | LEXOCTALINTEGER
    | LEXBINARYINTEGER
    | LEXDECIMALNUMBER
    | LEXDECIMALNUMBERSTART
    | LEXBASENUMBERORDATE
    | LEXFLOAT
    | LEXBOOL
    | LEXCOMMENTSTART
    | LEXCOMMENT

    public func value(): Int64 {
        match (this) {
            case LEXNIL => 0
            case LEXTOP => 1
            case LEXTOPEND => 2
            case LEXTABLESTART => 3
            case LEXTABLEEND => 4
            case LEXARRAYTABLEEND => 5
            case LEXTABLENAMESTART => 6
            case LEXTABLENAMEEND => 7
            case LEXBARENAME => 8
            case LEXQUOTEDNAME => 9
            case LEXKEYSTART => 10
            case LEXKEYEND => 11
            case LEXKEYNAMESTART => 12
            case LEXVALUE => 13
            case LEXARRAYVALUE => 14
            case LEXARRAYVALUEEND => 15
            case LEXARRAYEND => 16
            case LEXINLINETABLEVALUE => 17
            case LEXINLINETABLEVALUEEND => 18
            case LEXINLINETABLEEND => 19
            case LEXSTRING => 20
            case LEXMULTILINESTRING => 21
            case LEXRAWSTRING => 22
            case LEXMULTILINERAWSTRING => 23
            case LEXMULTILINESTRINGESCAPE => 24
            case LEXSTRINGESCAPE => 25
            case LEXHEXESCAPE => 26
            case LEXSHORTUNICODEESCAPE => 27
            case LEXLONGUNICODEESCAPE => 28
            case LEXNUMBERORDATESTART => 29
            case LEXNUMBERORDATE => 30
            case LEXDATETIME => 31
            case LEXHEXINTEGER => 32
            case LEXOCTALINTEGER => 33
            case LEXBINARYINTEGER => 34
            case LEXDECIMALNUMBER => 35
            case LEXDECIMALNUMBERSTART => 36
            case LEXBASENUMBERORDATE => 37
            case LEXFLOAT => 38
            case LEXBOOL => 39
            case LEXCOMMENTSTART => 40
            case LEXCOMMENT => 41
            case LEXPARTIALTIME => 42
        }
    }

    public func hashCode(): Int64 {
        return this.value().hashCode()
    }

    public operator func ==(rhs: LEXSTATE): Bool {
        return this.value() == rhs.value()
    }

    public operator func !=(rhs: LEXSTATE): Bool {
        return this.value() != rhs.value()
    }
}

type StateFn = (Lexer) -> LEXSTATE

let TRANSITIONS = HashMap<LEXSTATE, StateFn>(
    [
        (LEXTOP, LexStateMachine.lexTop),
        (LEXTOPEND, LexStateMachine.lexTopEnd),
        (LEXTABLESTART, LexStateMachine.lexTableStart),
        (LEXTABLEEND, LexStateMachine.lexTableEnd),
        (LEXARRAYTABLEEND, LexStateMachine.lexArrayTableEnd),
        (LEXTABLENAMESTART, LexStateMachine.lexTableNameStart),
        (LEXTABLENAMEEND, LexStateMachine.lexTableNameEnd),
        (LEXBARENAME, LexStateMachine.lexBareName),
        (LEXQUOTEDNAME, LexStateMachine.lexQuotedName),
        (LEXKEYSTART, LexStateMachine.lexKeyStart),
        (LEXKEYEND, LexStateMachine.lexKeyEnd),
        (LEXKEYNAMESTART, LexStateMachine.lexKeyNameStart),
        (LEXVALUE, LexStateMachine.lexValue),
        (LEXARRAYVALUE, LexStateMachine.lexArrayValue),
        (LEXARRAYVALUEEND, LexStateMachine.lexArrayValueEnd),
        (LEXARRAYEND, LexStateMachine.lexArrayEnd),
        (LEXINLINETABLEVALUE, LexStateMachine.lexInlineTableValue),
        (LEXINLINETABLEVALUEEND, LexStateMachine.lexInlineTableValueEnd),
        (LEXINLINETABLEEND, LexStateMachine.lexInlineTableEnd),
        (LEXSTRING, LexStateMachine.lexString),
        (LEXMULTILINESTRING, LexStateMachine.lexMultilineString),
        (LEXRAWSTRING, LexStateMachine.lexRawString),
        (LEXMULTILINERAWSTRING, LexStateMachine.lexMultilineRawString),
        (LEXMULTILINESTRINGESCAPE, LexStateMachine.lexMultilineStringEscape),
        (LEXSTRINGESCAPE, LexStateMachine.lexStringEscape),
        (LEXHEXESCAPE, LexStateMachine.lexHexEscape),
        (LEXSHORTUNICODEESCAPE, LexStateMachine.lexShortUnicodeEscape),
        (LEXLONGUNICODEESCAPE, LexStateMachine.lexLongUnicodeEscape),
        (LEXNUMBERORDATESTART, LexStateMachine.lexNumberOrDateStart),
        (LEXNUMBERORDATE, LexStateMachine.lexNumberOrDate),
        (LEXDATETIME, LexStateMachine.lexDatetime),
        (LEXHEXINTEGER, LexStateMachine.lexHexInteger),
        (LEXOCTALINTEGER, LexStateMachine.lexOctalInteger),
        (LEXBINARYINTEGER, LexStateMachine.lexBinaryInteger),
        (LEXDECIMALNUMBER, LexStateMachine.lexDecimalNumber),
        (LEXDECIMALNUMBERSTART, LexStateMachine.lexDecimalNumberStart),
        (LEXBASENUMBERORDATE, LexStateMachine.lexBaseNumberOrDate),
        (LEXFLOAT, LexStateMachine.lexFloat),
        (LEXBOOL, LexStateMachine.lexBool),
        (LEXCOMMENTSTART, LexStateMachine.lexCommentStart),
        (LEXCOMMENT, LexStateMachine.lexComment),
        (LEXNIL, nil)
    ]
)

func nil(_: Lexer) {
    return LEXNIL
}

class LexStateMachine {
    static func process(lex: Lexer, state: LEXSTATE): LEXSTATE {
        let sa = TRANSITIONS.get(state)
        match (sa) {
            case Some(a) => return a(lex)
            case _ => ()
        }
        return LEXNIL
    }

    static func lexTop(lex: Lexer): LEXSTATE {
        let c = lex.next()
        if (isWhitespace(c) || isNL(c)) {
            return lexSkip(lex, LEXTOP)
        }
        match (c) {
            case r'#' =>
                lex.push(LEXSTATE.LEXTOP)
                return LEXSTATE.LEXCOMMENTSTART
            case r'[' => return LEXSTATE.LEXTABLESTART
            case r'\u{00}' =>
                if (lex.pos > lex.start) {
                    return lex.errorf(tr("unexpected EOF", "意外的文件末尾"))
                }
                lex.emit(ITEMTYPE.EOF)
                return LEXNIL
            case _ => ()
        }
        lex.backup()
        lex.push(LEXTOPEND)
        return LEXKEYSTART
    }

    static func lexTopEnd(lex: Lexer): LEXSTATE {
        let c = lex.next()
        match {
            case c == r'#' =>
                lex.push(LEXSTATE.LEXTOP)
                return LEXSTATE.LEXCOMMENTSTART
            case isWhitespace(c) => return LEXSTATE.LEXTOPEND
            case isNL(c) =>
                lex.ignore()
                return LEXSTATE.LEXTOP
            case c == TOML_EOF =>
                lex.emit(ITEMTYPE.EOF)
                return LEXNIL
            case _ => ()
        }
        return lex.errorf(tr("expected a top-level item to end with a newline, comment, or EOF, but got ${c} instead",
            "顶层条目应以换行、注释或文件末尾结束，实际为 ${c}"))
    }

    static func lexTableStart(lex: Lexer): LEXSTATE {
        if (lex.peek() == r'[') {
            lex.next()
            lex.emit(ITEMTYPE.ARRAYTABLESTART)
            lex.push(LEXARRAYTABLEEND)
        } else {
            lex.emit(ITEMTYPE.TABLESTART)
            lex.push(LEXTABLEEND)
        }
        return LEXTABLENAMESTART
    }

    static func lexTableEnd(lex: Lexer): LEXSTATE {
        lex.emit(ITEMTYPE.TABLEEND)
        return LEXTOPEND
    }

    static func lexArrayTableEnd(lex: Lexer): LEXSTATE {
        let c = lex.next()
        if (c != r']') {
            return lex.errorf(tr("expected end of table array name delimiter ']', but got ${c} instead",
                "表数组名应以 ']' 结束，实际为 ${c}"))
        }
        lex.emit(ITEMTYPE.ARRAYTABLEEND)
        return LEXTOPEND
    }

    static func lexTableNameStart(lex: Lexer): LEXSTATE {
        lex.skip(isWhitespace)
        let c = lex.peek()
        match {
            case c == r']' || c == TOML_EOF => return lex.errorf(
                tr("unexpected end of table name (table names cannot be empty)", "表名意外结束（表名不能为空）"))
            case c == r'.' => return lex.errorf(tr("unexpected table separator (table names cannot be empty)",
                "意外的表分隔符（表名不能为空）"))
            case c == r'"' || c == r'\'' =>
                lex.ignore()
                lex.push(LEXTABLENAMEEND)
                return LEXQUOTEDNAME
            case _ =>
                lex.push(LEXTABLENAMEEND)
                return LEXBARENAME
        }
    }

    static func lexTableNameEnd(lex: Lexer): LEXSTATE {
        lex.skip(isWhitespace)
        let c = lex.next()
        match {
            case isWhitespace(c) => return LEXTABLENAMEEND
            case c == r'.' =>
                lex.ignore()
                return LEXTABLENAMESTART
            case c == r']' => return lex.pop()
            case _ => return lex.errorf(tr("expected '.' or ']' to end table name, but got ${c} instead",
                "表名后应为 '.' 或 ']'，实际为 ${c}"))
        }
    }

    static func lexBareName(lex: Lexer): LEXSTATE {
        let c = lex.next()
        if (isBareKeyChar(c)) {
            return LEXBARENAME
        }
        lex.backup()
        lex.emit(ITEMTYPE.TEXT)
        return lex.pop()
    }

    static func lexQuotedName(lex: Lexer): LEXSTATE {
        let c = lex.next()
        match {
            case isWhitespace(c) => return lexSkip(lex, LEXVALUE)
            case c == r'"' =>
                lex.ignore()
                return LEXSTRING
            case c == r'\'' =>
                lex.ignore()
                return LEXRAWSTRING
            case c == TOML_EOF => return lex.errorf(tr("unexpected EOF; expected value",
                "意外的文件末尾，应为值"))
            case _ => return lex.errorf(tr("expected value but found ${c} instead", "应为值，实际为 ${c}"))
        }
    }

    static func lexKeyStart(lex: Lexer): LEXSTATE {
        lex.skip(isWhitespace)
        let c = lex.peek()
        match {
            case c == r'=' || c == TOML_EOF => return lex.errorf(tr("unexpected '=': key name appears blank",
                "意外的 '='：键名为空"))
            case c == r'.' => return lex.errorf(tr("unexpected '.': keys cannot start with a '.'",
                "意外的 '.'：键不能以 '.' 开头"))
            case c == r'"' || c == r'\'' => lex.ignore()
            case _ => ()
        }
        lex.emit(ITEMTYPE.KEYSTART)
        return LEXKEYNAMESTART
    }

    static func lexKeyNameStart(lex: Lexer): LEXSTATE {
        lex.skip(isWhitespace)
        let c = lex.peek()
        match {
            case c == r'=' || c == TOML_EOF => return lex.errorf(tr("unexpected '='",
                "意外的 '='"))
            case c == r'.' => return lex.errorf(tr("unexpected '.'", "意外的 '.'"))
            case c == r'"' || c == r'\'' =>
                lex.ignore()
                lex.push(LEXKEYEND)
                return LEXQUOTEDNAME
            case _ =>
                lex.push(LEXKEYEND)
                return LEXBARENAME
        }
    }

    static func lexKeyEnd(lex: Lexer): LEXSTATE {
        lex.skip(isWhitespace)
        let c = lex.next()
        match {
            case isWhitespace(c) => return lexSkip(lex, LEXKEYEND)
            case c == TOML_EOF => return lex.errorf(tr("unexpected EOF; expected key separator '='",
                "意外的文件末尾，应为键分隔符 '='"))
            case c == r'.' =>
                lex.ignore()
                return LEXKEYNAMESTART
            case c == r'=' =>
                lex.emit(ITEMTYPE.KEYEND)
                return lexSkip(lex, LEXVALUE)
            case _ => return lex.errorf(tr("expected '.' or '=', but got ${c} instead",
                "应为 '.' 或 '='，实际为 ${c}"))
        }
    }

    static func lexValue(lex: Lexer): LEXSTATE {
        let c = lex.next()
        match {
            case isWhitespace(c) => return lexSkip(lex, LEXVALUE)
            case isDigit(c) =>
                lex.backup()
                return LEXNUMBERORDATESTART
            case c == r'[' =>
                lex.ignore()
                lex.emit(ITEMTYPE.ARRAY)
                return LEXARRAYVALUE
            case c == r'{' =>
                lex.ignore()
                lex.emit(ITEMTYPE.INLINETABLESTART)
                return LEXINLINETABLEVALUE
            case c == r'"' =>
                if (lex.accept(r'"')) {
                    if (lex.accept(r'"')) {
                        lex.ignore()
                        return LEXMULTILINESTRING
                    }
                    lex.backup()
                }
                lex.ignore()
                return LEXSTRING
            case c == r'\'' =>
                if (lex.accept(r'\'')) {
                    if (lex.accept(r'\'')) {
                        lex.ignore()
                        return LEXMULTILINERAWSTRING
                    }
                    lex.backup()
                }
                lex.ignore()
                return LEXRAWSTRING
            case c == r'.' => return lex.errorf(tr("floats must start with a digit, not '.'",
                "浮点数必须以数字开头，不能以 '.' 开头"))
            case c == r'i' || c == r'n' =>
                if ((c == r'i' && lex.accept(r'n') && lex.accept(r'f')) ||
                    (c == r'n' && lex.accept(r'a') && lex.accept(r'n'))) {
                    lex.emit(ITEMTYPE.FLOAT)
                    return lex.pop()
                }
            case c == r'-' || c == r'+' => return LEXDECIMALNUMBERSTART
            case isLetter(c) =>
                lex.backup()
                return LEXBOOL
            case c == TOML_EOF => return lex.errorf(tr("unexpected EOF; expected value",
                "意外的文件末尾，应为值"))
            case _ => return lex.errorf(tr("expected '.' or '=', but got ${c} instead",
                "应为 '.' 或 '='，实际为 ${c}"))
        }
        return lex.errorf(tr("expected value, but got ${c} instead", "应为值，实际为 ${c}"))
    }

    static func lexArrayValue(lex: Lexer): LEXSTATE {
        let c = lex.next()
        match {
            case isWhitespace(c) || isNL(c) => return lexSkip(lex, LEXARRAYVALUE)
            case c == r'#' =>
                lex.push(LEXARRAYVALUE)
                return LEXCOMMENTSTART
            case c == r',' => return lex.errorf(tr("unexpected comma", "意外的逗号"))
            case c == r']' => return LEXARRAYEND
            case _ => ()
        }
        lex.backup()
        lex.push(LEXARRAYVALUEEND)
        return LEXVALUE
    }

    static func lexArrayValueEnd(lex: Lexer): LEXSTATE {
        let c = lex.next()
        match {
            case isWhitespace(c) || isNL(c) => return lexSkip(lex, LEXARRAYVALUEEND)
            case c == r'#' =>
                lex.push(LEXARRAYVALUEEND)
                return LEXCOMMENTSTART
            case c == r',' =>
                lex.ignore()
                return LEXARRAYVALUE
            case c == r']' => return LEXARRAYEND
            case _ => return lex.errorf(tr("expected a comma (',') or array terminator (']'), but got ${charOrEOF(c)}",
                "应为逗号（','）或数组结束符（']'），实际为 ${charOrEOF(c)}"))
        }
    }

    static func lexArrayEnd(lex: Lexer): LEXSTATE {
        lex.ignore()
        lex.emit(ITEMTYPE.ARRAYEND)
        return lex.pop()
    }

    static func lexInlineTableValue(lex: Lexer): LEXSTATE {
        let c = lex.next()
        match {
            case isWhitespace(c) => return lexSkip(lex, LEXINLINETABLEVALUE)
            case isNL(c) => return lex.errorPrevLine(LexException("errLexInlineTableNL"))
            case c == r'#' =>
                lex.push(LEXINLINETABLEVALUE)
                return LEXCOMMENTSTART
            case c == r',' => return lex.errorf(tr("unexpected comma", "意外的逗号"))
            case c == r'}' => return LEXINLINETABLEEND
            case _ => ()
        }
        lex.backup()
        lex.push(LEXINLINETABLEVALUEEND)
        return LEXKEYSTART
    }

    static func lexInlineTableValueEnd(lex: Lexer): LEXSTATE {
        let c = lex.next()
        match {
            case isWhitespace(c) => return lexSkip(lex, LEXINLINETABLEVALUEEND)
            case isNL(c) => return lex.errorPrevLine(LexException("errLexInlineTableNL"))
            case c == r'#' =>
                lex.push(LEXINLINETABLEVALUEEND)
                return LEXCOMMENTSTART
            case c == r',' =>
                lex.ignore()
                lex.skip(isWhitespace)
                if (lex.peek() == r'}') {
                    return lex.errorf(tr("trailing comma not allowed in inline tables",
                        "内联表不允许末尾逗号"))
                }
                return LEXINLINETABLEVALUE
            case c == r'}' => return LEXINLINETABLEEND
            case _ => lex.errorf(tr("expected a comma or an inline table terminator '}', but got ${charOrEOF(c)} instead",
                "应为逗号或内联表结束符 '}'，实际为 ${charOrEOF(c)}"))
        }
    }

    static func lexInlineTableEnd(lex: Lexer): LEXSTATE {
        lex.ignore()
        lex.emit(ITEMTYPE.INLINETABLEEND)
        return lex.pop()
    }

    static func lexString(lex: Lexer): LEXSTATE {
        let c = lex.next()
        match {
            case c == TOML_EOF => return lex.errorf(tr("unexpected EOF; expected '\"'",
                "意外的文件末尾，应为 '\"'"))
            case isNL(c) => return lex.errorPrevLine(LexException("errLexStringNL"))
            case c == r'\\' =>
                lex.push(LEXSTRING)
                return LEXSTRINGESCAPE
            case c == r'"' =>
                lex.backup()
                lex.emit(ITEMTYPE.STRING)
                lex.next()
                lex.ignore()
                return lex.pop()
            case _ => ()
        }
        return LEXSTRING
    }

    static func lexMultilineString(lex: Lexer): LEXSTATE {
        let c = lex.next()
        match {
            case c == TOML_EOF => return lex.errorf(###"unexpected EOF; expected '"""'"###)
            case c == r'\\' => return LEXMULTILINESTRINGESCAPE
            case c == r'"' =>
                if (lex.accept(r'"')) {
                    if (lex.accept(r'"')) {
                        if (lex.peek() == r'"') {
                            if (lex.current().endsWith(###"""""""###) && lex.current().endsWith(###"\""""""###)) {
                                return lex.errorf(###"unexpected EOF; expected '"""""""###)
                            }
                            lex.backup()
                            lex.backup()
                            return LEXMULTILINESTRING
                        }
                        lex.backup()
                        lex.backup()
                        lex.backup()
                        lex.emit(ITEMTYPE.MULTILINESTRING)
                        lex.next()
                        lex.next()
                        lex.next()
                        lex.ignore()
                        return lex.pop()
                    }
                    lex.backup()
                }
                return LEXMULTILINESTRING
            case _ => return LEXMULTILINESTRING
        }
    }

    static func lexRawString(lex: Lexer): LEXSTATE {
        let c = lex.next()
        match {
            case c == TOML_EOF => return lex.errorf(###"unexpected EOF; expected "'""###)
            case isNL(c) => return lex.errorPrevLine(LexException("errLexStringNL"))
            case c == r'\'' =>
                lex.backup()
                lex.emit(ITEMTYPE.RAWSTRING)
                lex.next()
                lex.ignore()
                return lex.pop()
            case _ => return LEXRAWSTRING
        }
    }

    static func lexMultilineRawString(lex: Lexer): LEXSTATE {
        let c = lex.next()
        match {
            case c == TOML_EOF => return lex.errorf(###"unexpected EOF; expected "'''""###)
            case c == r'\'' =>
                if (lex.accept(r'\'')) {
                    if (lex.accept(r'\'')) {
                        if (lex.peek() == r'\'') {
                            if (lex.current().endsWith("'''''")) {
                                return lex.errorf(###"unexpected "''''''""###)
                            }
                            lex.backup()
                            lex.backup()
                            return LEXMULTILINERAWSTRING
                        }
                        lex.backup()
                        lex.backup()
                        lex.backup()
                        lex.emit(ITEMTYPE.RAWMULTILINESTRING)
                        lex.next()
                        lex.next()
                        lex.next()
                        lex.ignore()
                        return lex.pop()
                    }
                    lex.backup()
                }
                return LEXMULTILINERAWSTRING
            case _ => return LEXMULTILINERAWSTRING
        }
    }

    static func lexMultilineStringEscape(lex: Lexer): LEXSTATE {
        if (isNL(lex.next())) {
            return LEXMULTILINESTRING
        }
        lex.backup()
        lex.push(LEXMULTILINESTRING)
        return LEXSTRINGESCAPE
    }

    static func lexStringEscape(lex: Lexer): LEXSTATE {
        let c = lex.next()
        match (c) {
            case r'e' | r'b' | r't' | r'n' | r'f' | r'r' | r'"' | r' ' | r'\t' | r'\\' => return lex.pop()
            case r'x' => return LEXHEXESCAPE
            case r'u' => return LEXSHORTUNICODEESCAPE
            case r'U' => return LEXLONGUNICODEESCAPE
            case _ => return lex.error(LexException("errLexEscape ${c}"))
        }
    }

    static func lexHexEscape(lex: Lexer): LEXSTATE {
        var c: Rune
        for (_ in 0..2) {
            c = lex.next()
            if (!isHexadecimal(c)) {
                return lex.errorf(tr("expected two hexadecimal digits after '\\x', but got ${lex.current()} instead",
                    "'\\x' 后应为两位十六进制数字，实际为 ${lex.current()}"))
            }
        }
        return lex.pop()
    }

    static func lexShortUnicodeEscape(lex: Lexer): LEXSTATE {
        var c: Rune
        for (_ in 0..4) {
            c = lex.next()
            if (!isHexadecimal(c)) {
                return lex.errorf(tr("expected four hexadecimal digits after '\\u', but got ${lex.current()} instead",
                    "'\\u' 后应为四位十六进制数字，实际为 ${lex.current()}"))
            }
        }
        return lex.pop()
    }

    static func lexLongUnicodeEscape(lex: Lexer): LEXSTATE {
        var c: Rune
        for (_ in 0..8) {
            c = lex.next()
            if (!isHexadecimal(c)) {
                return lex.errorf(tr("expected four hexadecimal digits after '\\U', but got ${lex.current()} instead",
                    "'\\U' 后应为八位十六进制数字，实际为 ${lex.current()}"))
            }
        }
        return lex.pop()
    }

    static func lexNumberOrDateStart(lex: Lexer): LEXSTATE {
        let c = lex.next()
        if (c == r'0') {
            return LEXBASENUMBERORDATE
        }
        if (!isDigit(c)) {
            return lex.errorf(tr("expected a digit but got ${c} instead", "应为数字，实际为 ${c}"))
        }
        return LEXNUMBERORDATE
    }

    static func lexNumberOrDate(lex: Lexer): LEXSTATE {
        let c = lex.next()
        if (isDigit(c)) {
            return LEXNUMBERORDATE
        }
        match (c) {
            case r'-' | r':' => return LEXDATETIME
            case r'_' => return LEXDECIMALNUMBER
            case r'.' | r'e' | r'E' => return LEXFLOAT
            case _ => ()
        }
        lex.backup()
        lex.emit(ITEMTYPE.INTEGER)
        return lex.pop()
    }

    static func lexDatetime(lex: Lexer): LEXSTATE {
        let c = lex.next()
        if (isDigit(c)) {
            return LEXDATETIME
        }
        match (c) {
            case r'-' | r':' | r'T' | r't' | r' ' | r'.' | r'Z' | r'z' | r'+' => return LEXDATETIME
            case _ => ()
        }
        lex.backup()
        lex.emit(ITEMTYPE.DATETIME)
        return lex.pop()
    }

    static func lexHexInteger(lex: Lexer): LEXSTATE {
        let c = lex.next()
        if (isHexadecimal(c)) {
            return LEXHEXINTEGER
        }
        if (c == r'_') {
            return LEXHEXINTEGER
        }
        lex.backup()
        lex.emit(ITEMTYPE.INTEGER)
        return lex.pop()
    }

    static func lexOctalInteger(lex: Lexer): LEXSTATE {
        let c = lex.next()
        if (isOctal(c)) {
            return LEXOCTALINTEGER
        }
        if (c == r'_') {
            return LEXOCTALINTEGER
        }
        lex.backup()
        lex.emit(ITEMTYPE.INTEGER)
        return lex.pop()
    }

    static func lexBinaryInteger(lex: Lexer): LEXSTATE {
        let c = lex.next()
        if (isBinary(c)) {
            return LEXBINARYINTEGER
        }
        if (c == r'_') {
            return LEXBINARYINTEGER
        }
        lex.backup()
        lex.emit(ITEMTYPE.INTEGER)
        return lex.pop()
    }

    static func lexDecimalNumber(lex: Lexer): LEXSTATE {
        let c = lex.next()
        if (isDigit(c)) {
            return LEXDECIMALNUMBER
        }
        match (c) {
            case r'.' | r'e' | r'E' => return LEXFLOAT
            case r'_' => return LEXDECIMALNUMBER
            case _ => ()
        }
        lex.backup()
        lex.emit(ITEMTYPE.INTEGER)
        return lex.pop()
    }

    static func lexDecimalNumberStart(lex: Lexer): LEXSTATE {
        let c = lex.next()
        match (c) {
            case r'i' =>
                if (!lex.accept(r'n') || !lex.accept(r'f')) {
                    return lex.errorf(tr("invalid float: '${lex.current()}'", "无效的浮点数：'${lex.current()}'"))
                }
                lex.emit(ITEMTYPE.FLOAT)
                return lex.pop()
            case r'n' =>
                if (!lex.accept(r'a') || !lex.accept(r'n')) {
                    return lex.errorf(tr("invalid float: '${lex.current()}'", "无效的浮点数：'${lex.current()}'"))
                }
                lex.emit(ITEMTYPE.FLOAT)
                return lex.pop()
            case r'0' =>
                let p = lex.peek()
                match (p) {
                    case r'b' | r'o' | r'x' => return lex.errorf(
                        tr("cannot use sign with non-decimal numbers: '${lex.current()}${p}'",
                            "非十进制数不能带符号：'${lex.current()}${p}'"))
                    case _ => ()
                }
            case r'.' => return lex.errorf(tr("floats must start with a digit, not '.'",
                "浮点数必须以数字开头，不能以 '.' 开头"))
            case _ => ()
        }
        if (isDigit(c)) {
            return LEXDECIMALNUMBER
        }
        return lex.errorf(tr("expected a digit but got ${c}", "应为数字，实际为 ${c}"))
    }

    static func lexBaseNumberOrDate(lex: Lexer): LEXSTATE {
        var c = lex.next()
        if (isDigit(c)) {
            return LEXNUMBERORDATE
        }
        match (c) {
            case r'_' => return LEXDECIMALNUMBER
            case r'.' | r'e' | r'E' => return LEXFLOAT
            case r'b' =>
                c = lex.peek()
                if (!isBinary(c)) {
                    return lex.errorf(tr("not an binary number: '${lex.current()}${c}'",
                        "不是二进制数：'${lex.current()}${c}'"))
                }
                return LEXBINARYINTEGER
            case r'o' =>
                c = lex.peek()
                if (!isOctal(c)) {
                    return lex.errorf(tr("not an octal number: '${lex.current()}${c}'",
                        "不是八进制数：'${lex.current()}${c}'"))
                }
                return LEXOCTALINTEGER
            case r'x' =>
                c = lex.peek()
                if (!isHexadecimal(c)) {
                    return lex.errorf(tr("not an hexidecimal number: '${lex.current()}${c}'",
                        "不是十六进制数：'${lex.current()}${c}'"))
                }
                return LEXHEXINTEGER
            case _ => ()
        }
        lex.backup()
        lex.emit(ITEMTYPE.INTEGER)
        return lex.pop()
    }

    static func lexFloat(lex: Lexer): LEXSTATE {
        let c = lex.next()
        if (isDigit(c)) {
            return LEXFLOAT
        }
        match (c) {
            case r'_' | r'.' | r'-' | r'+' | r'e' | r'E' => return LEXFLOAT
            case _ => ()
        }
        lex.backup()
        lex.emit(ITEMTYPE.FLOAT)
        return lex.pop()
    }

    static func lexBool(lex: Lexer): LEXSTATE {
        let cs = StringBuilder()
        var c = lex.next()
        while (isLetter(c)) {
            cs.append(c)
            c = lex.next()
        }
        lex.backup()
        let s = cs.toString()
        if (s == "true" || s == "false") {
            lex.emit(ITEMTYPE.BOOL)
            return lex.pop()
        }
        return lex.errorf(tr("expected bool value but found ${s} instead", "应为布尔值，实际为 ${s}"))
    }

    static func lexCommentStart(lex: Lexer): LEXSTATE {
        lex.ignore()
        lex.emit(ITEMTYPE.COMMENTSTART)
        return LEXCOMMENT
    }

    static func lexComment(lex: Lexer): LEXSTATE {
        let c = lex.next()
        match {
            case isNL(c) || c == TOML_EOF =>
                lex.backup()
                lex.emit(ITEMTYPE.TEXT)
                return lex.pop()
            case _ => return LEXCOMMENT
        }
    }

    static func lexSkip(lex: Lexer, nextState: LEXSTATE): LEXSTATE {
        lex.ignore()
        return nextState
    }
}

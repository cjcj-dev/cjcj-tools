// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// Licensed under Apache-2.0 with Runtime Library Exception.
package cjfmt

import cjcj::ast.{Node, Decl, ASTKind}
import cjcj::basic.Position

public func FormattingBegin(node: Node): Position {
    var begin = node.begin
    if (let Some(decl) <- (node as Decl)) {
        for (annotation in decl.annotations) {
            if (annotation.begin < begin) { begin = annotation.begin }
        }
        for (modifier in decl.modifiers) {
            if (modifier.begin < begin) { begin = modifier.begin }
        }
    }
    return begin
}

// Port of T271 RegionFormattingTracker. Positions and node kinds are the
// compiler's Cangjie types, not an independently decoded AST representation.
public class RegionFormattingTracker {
    public var shouldFormatBegin: Position
    public var shouldFormatEnd: Position
    public init(startLine: Int64, endLine: Int64) {
        if (startLine < 1 || endLine < startLine) { throw IllegalArgumentException(tr("Invalid format region",
            "无效的格式化区域")) }
        shouldFormatBegin = Position(startLine, 1)
        shouldFormatEnd = Position(endLine, 2147483647)
    }

    public func ExpandToInclude(node: Node): Unit {
        let begin = FormattingBegin(node)
        let selected = !(shouldFormatBegin > node.end || shouldFormatEnd < begin)
        if (selected && (node.astKind == ASTKind.BINARY_EXPR || node.astKind == ASTKind.MACRO_EXPAND_DECL ||
            node.astKind == ASTKind.INLINE_ASM_EXPR || node.astKind == ASTKind.GLOBAL_ASM_DECL)) {
            if (begin < shouldFormatBegin) { shouldFormatBegin = begin }
            if (node.end > shouldFormatEnd) { shouldFormatEnd = node.end }
        }
    }
}

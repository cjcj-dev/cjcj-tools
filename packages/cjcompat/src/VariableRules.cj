package cjcompat

import std.collection.*
import cjcj::ast.*
import cjcj::parse.ASTHasher

func VarMode(v: VarDecl): String { if (v.isConst) { "CONST" } else if (v.isVar) { "VAR" } else { "LET" } }

private func SameOptExpr(a: Option<Expr>, b: Option<Expr>): Bool {
    match ((a, b)) {
        case (None, None) => true
        case (Some(x), Some(y)) => SameExpr(x, y)
        case _ => false
    }
}

private func ExprHash(expr: Expr): UInt64 {
    let holder = VarDecl()
    holder.initializer = (ASTCloner.Clone(expr) as Expr)
    return ASTHasher.BodyHash(holder, srcInfo: (false, false), hashAnnos: false)
}

private func SameExpr(leftExpr: Expr, rightExpr: Expr): Bool {
    if (leftExpr.astKind != rightExpr.astKind) { return false }
    if (let Some(x) <- (leftExpr as LitConstExpr)) {
        let y = (rightExpr as LitConstExpr).getOrThrow()
        return x.kind == y.kind && x.stringValue == y.stringValue
    }
    if (let Some(x) <- (leftExpr as RefExpr)) {
        let y = (rightExpr as RefExpr).getOrThrow()
        return x.ref.identifier == y.ref.identifier
    }
    if (let Some(x) <- (leftExpr as CallExpr)) {
        let y = (rightExpr as CallExpr).getOrThrow()
        if (!SameOptExpr(x.baseFunc, y.baseFunc) || x.args.size != y.args.size) { return false }
        for (i in 0..x.args.size) {
            if (x.args[i].name != y.args[i].name || x.args[i].withInout != y.args[i].withInout) { return false }
            if (!SameOptExpr(x.args[i].expr, y.args[i].expr)) { return false }
        }
        return true
    }
    if (let Some(x) <- (leftExpr as UnaryExpr)) {
        let y = (rightExpr as UnaryExpr).getOrThrow()
        return x.op == y.op && SameOptExpr(x.expr, y.expr)
    }
    if (let Some(x) <- (leftExpr as BinaryExpr)) {
        let y = (rightExpr as BinaryExpr).getOrThrow()
        return x.op == y.op && SameOptExpr(x.leftExpr, y.leftExpr) && SameOptExpr(x.rightExpr, y.rightExpr)
    }
    if (let Some(x) <- (leftExpr as MemberAccess)) {
        let y = (rightExpr as MemberAccess).getOrThrow()
        return x.field == y.field && SameOptExpr(x.baseExpr, y.baseExpr)
    }
    if (let Some(x) <- (leftExpr as ParenExpr)) {
        let y = (rightExpr as ParenExpr).getOrThrow()
        return SameOptExpr(x.expr, y.expr)
    }
    return ExprHash(leftExpr) == ExprHash(rightExpr)
}

func SameValue(a: VarDecl, b: VarDecl): Bool {
    if (a.initializer.isNone() || b.initializer.isNone()) { return true }
    return SameExpr(a.initializer.getOrThrow(), b.initializer.getOrThrow())
}


func OrderRelevant(d: Decl, owner: Decl, kind: String): Bool {
    if (kind == "VAR") { return IsInstanceVar(d) &&
        (owner.astKind == ASTKind.STRUCT_DECL || owner.astKind == ASTKind.CLASS_DECL) }
    if (kind == "ENUM") { return d.TestAttr(Attribute.ENUM_CONSTRUCTOR) }
    if (kind == "CALLABLE") { return d.astKind == ASTKind.FUNC_DECL || d.astKind == ASTKind.PROP_DECL }
    if (kind == "FUNC" && d.astKind != ASTKind.FUNC_DECL || kind == "PROP" && d.astKind != ASTKind.PROP_DECL) { return false }
    if (d.TestAnyAttr(Attribute.CONSTRUCTOR, Attribute.STATIC)) { return false }
    return owner.astKind == ASTKind.INTERFACE_DECL || owner.astKind == ASTKind.CLASS_DECL && d.TestAnyAttr(Attribute.OPEN, Attribute.ABSTRACT)
}

func SameNamelessDecls(old: ArrayList<Decl>, now: ArrayList<Decl>, owner: Option<Decl>): Bool {
    if (owner.isNone() || old.size != now.size) { return false }
    let parent = owner.getOrThrow()
    if (!(parent.astKind == ASTKind.CLASS_DECL || parent.astKind == ASTKind.STRUCT_DECL)) { return false }
    for (i in 0..old.size) {
        let a = old[i]; let b = now[i]
        if (a.astKind != b.astKind) { return false }
        if (a.TestAttr(Attribute.PUBLIC) && b.TestAttr(Attribute.PUBLIC) ||
            parent.astKind == ASTKind.CLASS_DECL && a.TestAttr(Attribute.PROTECTED) && b.TestAttr(Attribute.PROTECTED)) {
            if (Identity(a) != Identity(b)) { return false }
        } else {
            if (!SameType(a.GetTy(), b.GetTy())) { return false }
            if (let Some(x) <- (a as VarDecl)) {
                if (let Some(y) <- (b as VarDecl)) {
                    if (x.TestAttr(Attribute.INITIALIZED) && y.TestAttr(Attribute.INITIALIZED) && !SameValue(x, y)) { return false }
                }
            }
        }
    }
    return true
}

package cjcompat

import std.collection.*
import cjcj::ast.*

extend Comparison {
    public func CompareVariable(a: Decl, b: Decl, owner: Option<Decl>): Unit {
        let x = (a as VarDecl).getOrThrow()
        let y = (b as VarDecl).getOrThrow()
        let mode1 = VarMode(x)
        let mode2 = VarMode(y)
        if (let Some(p) <- owner) {
            let prefix = Prefix(p)
            let isStatic = a.TestAttr(Attribute.STATIC)
            if (prefix != "CLASS" && prefix != "STRUCT") { return }
            if (isStatic) {
                let base = prefix + "_STATIC_VAR_"
                Check(if (prefix == "STRUCT") { "STRUCT_STATIC_VAR_PUBLIC_DEL" } else { "CLASS_STATIC_VAR_ACCESS_MODIFIER_MODIFIED" },
                    a.TestAttr(Attribute.PUBLIC) && !b.TestAttr(Attribute.PUBLIC), a, b)
                Check(if (prefix == "STRUCT") { "STRUCT_VAR_MODIFIER_STATIC_DELETED" } else { "CLASS_STATIC_VAR_DELETED_STATIC" },
                    !b.TestAttr(Attribute.STATIC), a, b)
                if (!visibleOld.contains(a) || !visibleNew.contains(b)) { return }
                Check(if (prefix == "STRUCT") { "STRUCT_STATIC_VAR_INIT_MODIFIED" } else { "CLASS_STATIC_CONST_VAR_INIT_MODIFIED" },
                    x.isConst && y.isConst && !SameValue(x, y), a, b)
                if (prefix == "STRUCT" && mode1 != mode2 && mode1 != "LET" || prefix == "STRUCT" && mode1 == "LET" && mode2 == "CONST") {
                    let rule = "STRUCT_STATIC_MEMBER_" + mode1 + "_TO_" + mode2
                    Check(rule, true, a, b)
                } else if (prefix == "CLASS") {
                    Check(base + "NON_ACCESS_MODIFIER_MODIFIED", mode1 != "LET" && mode1 != mode2, a, b)
                    Check(base + "NON_ACCESS_MODIFIER_MODIFIED_LET_CONST", mode1 == "LET" && mode2 == "CONST", a, b)
                }
                if (!SameType(a.GetTy(), b.GetTy())) {
                    let subtype = IsSubtype(b.GetTy(), a.GetTy())
                    Check(base + "TYPE_MODIFIED", !subtype, a, b)
                    Check(base + "TYPE_MODIFIED_CLASS_LIKE", subtype && !(ClassLike(a.GetTy()) && ClassLike(b.GetTy())), a, b)
                }
            } else {
                let publicVar = Visible(a)
                Check(prefix + "_MEMBER_VAR_NON_ACCESS_MODIFIER_MODIFIED", publicVar &&
                    !(mode1 == "LET" && (mode2 == "LET" || mode2 == "VAR") || mode1 == "VAR" && mode2 == "VAR" || mode1 == "CONST" && mode2 == "CONST"), a, b)
                Check(if (prefix == "STRUCT") { "STRUCT_INSTANCE_VAR_ACCESS_MODIFIED" } else { "CLASS_MEMBER_VAR_ACCESS_MODIFIER_MODIFIED" },
                    publicVar && !Visible(b) || a.TestAttr(Attribute.PUBLIC) && b.TestAttr(Attribute.PROTECTED), a, b)
                let typeRule = if (prefix == "STRUCT") {
                    if (publicVar && Visible(b)) { "STRUCT_MEMBER_VAR_TYPE_MODIFIED" } else { "STRUCT_NONPUBLIC_MEMBER_VAR_TYPE_MODIFIED" }
                } else {
                    if (publicVar && Visible(b)) { "CLASS_PUBLIC_PROTECTED_MEMBER_VAR_TYPE_MODIFIED" } else { "CLASS_PRIVATE_INTERNAL_MEMBER_VAR_TYPE_MODIFIED" }
                }
                Check(typeRule, !SameType(a.GetTy(), b.GetTy()), a, b)
                Check("STRUCT_CLASS_MEMBER_VAR_INIT_MODIFIED", !SameValue(x, y) && ConstOrFrozenInit(p) &&
                    ConstOrFrozenInit(AfterOwner(p)) && !IsNamedParam(x) && !x.isMemberParam, a, b)
            }
        } else {
            if (!visibleOld.contains(a)) { return }
            Check("VAR_ACCESS_MODIFIER_MODIFIED", !visibleNew.contains(b), a, b)
            Check("VAR_NON_ACCESS_MODIFIER_MODIFIED", mode1 != "LET" && mode1 != mode2, a, b)
            Check("VAR_NON_ACCESS_MODIFIER_MODIFIED_LET_CONST", mode1 == "LET" && mode2 == "CONST", a, b)
            Check("VAR_GLOBAL_INIT", x.isConst && y.isConst && !SameValue(x, y), a, b)
            if (!SameType(a.GetTy(), b.GetTy())) {
                let subtype = IsSubtype(b.GetTy(), a.GetTy())
                Check("VAR_GLOBAL_TYPE_MOD", !subtype, a, b)
                Check("VAR_GLOBAL_TYPE_MOD_CLASS_LIKE", subtype && !(ClassLike(a.GetTy()) && ClassLike(b.GetTy())), a, b)
            }
        }
    }

    public func CompareOrder(old: ArrayList<Decl>, now: ArrayList<Decl>, owner: Decl): Unit {
        for (kind in ["VAR", "FUNC", "PROP", "ENUM", "CALLABLE"]) {
            let isInterface = owner.astKind == ASTKind.INTERFACE_DECL
            if (kind == "CALLABLE" && !isInterface || isInterface && (kind == "FUNC" || kind == "PROP")) { continue }
            let left = ArrayList<Decl>()
            let right = ArrayList<Decl>()
            for (d in old) {
                if (!OrderRelevant(d, owner, kind)) { continue }
                var exists = false
                for (peer in now) { exists = exists || Identity(peer) == Identity(d) }
                if (exists) { left.add(d) }
            }
            for (d in now) {
                if (!OrderRelevant(d, owner, kind)) { continue }
                var exists = false
                for (peer in old) { exists = exists || Identity(peer) == Identity(d) }
                if (exists) { right.add(d) }
            }
            let sharedCount = min(left.size, right.size)
            for (i in 0..sharedCount) {
                if (Identity(left[i]) == Identity(right[i])) { continue }
                var stillExists = false
                for (d in right) { if (Identity(d) == Identity(left[i])) { stillExists = true } }
                if (!stillExists) { continue }
                var rule = ""
                if (kind == "VAR") { rule = Prefix(owner) + "_MEMBER_VAR_ORDER_MODIFIED" }
                if (kind == "ENUM") { rule = "ENUM_MEMBER_VAR_ORDER_MODIFIED" }
                if (kind == "FUNC" || kind == "PROP" || kind == "CALLABLE") {
                    if (owner.astKind == ASTKind.CLASS_DECL) {
                        rule = "CLASS_OPEN_INSTANCE_MEMBER_" + if (kind == "FUNC") { "FUNCS" } else { "PROPS" } + "_ORDER_CHANGED"
                    } else if (owner.astKind == ASTKind.INTERFACE_DECL) {
                        rule = "INTERFACE_INSTANCE_MEMBER_FUNCS_ORDER_CHANGED"
                    }
                }
                if (!rule.isEmpty()) { Check(rule, true, left[i], right[i]) }
            }
        }
    }
}

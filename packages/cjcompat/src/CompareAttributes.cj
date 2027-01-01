package cjcompat

import std.collection.*
import cjcj::ast.*

extend Comparison {
    public func CompareModifiers(a: Decl, b: Decl, owner: Option<Decl>): Unit {
        let unsafeAdded = AddedAttr(a, b, Attribute.UNSAFE)
        let staticAdded = AddedAttr(a, b, Attribute.STATIC)
        let staticRemoved = RemovedAttr(a, b, Attribute.STATIC)
        let mutAdded = AddedAttr(a, b, Attribute.MUT)
        let mutRemoved = RemovedAttr(a, b, Attribute.MUT)
        let constAdded = !a.IsConst() && b.IsConst()
        let constRemoved = a.IsConst() && !b.IsConst()
        if (let Some(p) <- owner) {
            if (a.astKind != ASTKind.FUNC_DECL && a.astKind != ASTKind.PROP_DECL) { return }
            let prefix = Prefix(p)
            let isProperty = a.astKind == ASTKind.PROP_DECL
            let kind = if (isProperty) { "PROP" } else { "FUNC" }
            let ctor = a.TestAttr(Attribute.CONSTRUCTOR)
            if (prefix == "STRUCT" || prefix == "ENUM") {
                let base = prefix + if (ctor) { "_INIT_FUNC" } else { "_MEMBER_" + kind }
                Check(base + "_MODIFIER_CHANGED", ReducedAccess(a, b) || staticAdded || staticRemoved ||
                    (!isProperty && (unsafeAdded || mutAdded || constRemoved)), a, b)
                if (prefix == "STRUCT" && !isProperty) { Check(base + "_MODIFIER_CHANGED2", mutRemoved, a, b) }
            } else if (prefix == "CLASS") {
                let base = if (ctor) { "CLASS_CONSTRUCTOR" } else { "CLASS_INSTANCE_MEMBER_" + kind }
                Check(base + "_VISIBILITY_CHANGED", ReducedAccess(a, b), a, b)
                if (!isProperty) {
                    Check("CLASS_INSTANCE_MEMBER_FUNC_UNSAFE_ATTR_ADDED", !ctor && unsafeAdded, a, b)
                    Check("CLASS_INSTANCE_MEMBER_FUNC_CONST_ATTR_ADDED", !ctor && !a.TestAttr(Attribute.STATIC) && constAdded, a, b)
                    Check(base + "_CONST_ATTR_DELETED", constRemoved, a, b)
                    Check("CLASS_INSTANCE_MEMBER_FUNC_OPEN_ATTR_ADDED", AddedAttr(a, b, Attribute.OPEN), a, b)
                    Check("CLASS_INSTANCE_MEMBER_FUNC_OPEN_ATTR_DELETED", RemovedAttr(a, b, Attribute.OPEN), a, b)
                } else { Check("CLASS_MEMBER_PROP_MUT_ATTR_DELETED", mutRemoved, a, b) }
                Check("CLASS_INSTANCE_MEMBER_" + kind + "_STATIC_ATTR_ADDED", staticAdded, a, b)
                Check("CLASS_INSTANCE_MEMBER_" + kind + "_STATIC_ATTR_DELETED", staticRemoved, a, b)
            } else if (prefix == "INTERFACE") {
                Check("INTERFACE_MEMBER_FUNC_PROP_MODIFIER_STATIC_ADDED", staticAdded, a, b)
                Check("INTERFACE_MEMBER_FUNC_PROP_MODIFIER_STATIC_DELETED", staticRemoved, a, b)
                Check("INTERFACE_MEMBER_FUNC_PROP_MODIFIER_MUT_DELETED", mutRemoved, a, b)
                Check("INTERFACE_MEMBER_" + kind + "_MODIFIER_MUT_ADDED", mutAdded, a, b)
                if (!isProperty) {
                    Check("INTERFACE_MEMBER_FUNC_MODIFIER_CONST_ADDED", constAdded, a, b)
                    Check("INTERFACE_MEMBER_FUNC_MODIFIER_CONST_DELETED", constRemoved, a, b)
                    Check("INTERFACE_MEMBER_FUNC_MODIFIER_UNSAFE_ADDED", unsafeAdded, a, b)
                }
            } else if (prefix == "EXTEND") {
                let base = "EXTEND_MEMBER_" + kind
                Check(base + "_VISIBILITY_CHANGED", ReducedAccess(a, b), a, b)
                Check(base + "_MODIFIER_PUBLIC_DELETED", RemovedAttr(a, b, Attribute.PUBLIC), a, b)
                Check(base + "_MODIFIER_STATIC_ADDED", staticAdded, a, b)
                Check(base + "_MODIFIER_STATIC_DELETED", staticRemoved, a, b)
                if (isProperty) {
                    Check(base + "_MUT_ADDED", mutAdded, a, b)
                    Check(base + "_MUT_DELETED", mutRemoved, a, b)
                } else {
                    Check(base + "_MODIFIER_CONST_ADDED", constAdded, a, b)
                    Check(base + "_MODIFIER_CONST_DELETED", constRemoved, a, b)
                    Check(base + "_MODIFIER_MUT_ADDED", mutAdded, a, b)
                    Check(base + "_MODIFIER_MUT_DELETED", mutRemoved, a, b)
                    Check(base + "_MODIFIER_UNSAFE_ADDED", unsafeAdded, a, b)
                }
            }
            return
        }
        let prefix = Prefix(a)
        if (prefix == "FUNC") {
            Check("FUNC_ACCESS_MODIFIER_MODIFIED", !visibleNew.contains(b), a, b)
            Check("FUNC_NON_ACCESS_MODIFIER_UNSAFE_ADDED", unsafeAdded, a, b)
            Check("FUNC_NON_ACCESS_MODIFIER_CONST_REMOVED", constRemoved, a, b)
        } else if (prefix == "STRUCT" || prefix == "ENUM" || prefix == "CLASS" || prefix == "INTERFACE") {
            Check(prefix + "_ACCESS_MODIFIER_MODIFIED", !visibleNew.contains(b), a, b)
        } else if (prefix == "TYPE_ALIAS") {
            Check("DEL_TYPE_ALIAS", !visibleNew.contains(b), a, b)
        }
        if (prefix == "CLASS") {
            Check("CLASS_MODIFIER_PUBLIC_DELETED", RemovedAttr(a, b, Attribute.PUBLIC) && !a.TestAttr(Attribute.SEALED), a, b)
            Check("CLASS_MODIFIER_SEALED_DELETED", RemovedAttr(a, b, Attribute.SEALED) && !b.TestAttr(Attribute.PUBLIC), a, b)
            Check("CLASS_NON_ACCESS_MODIFIER_ABSTRACT_ADDED", AddedAttr(a, b, Attribute.ABSTRACT), a, b)
            Check("CLASS_NON_ACCESS_MODIFIER_ABSTRACT_DELETED", RemovedAttr(a, b, Attribute.ABSTRACT), a, b)
            Check("CLASS_NON_ACCESS_MODIFIER_SEALED_ADDED", AddedAttr(a, b, Attribute.SEALED) &&
                !a.TestAttr(Attribute.OPEN) && b.TestAttr(Attribute.OPEN), a, b)
            Check("CLASS_NON_ACCESS_MODIFIER_OPEN_REMOVED", RemovedAttr(a, b, Attribute.OPEN) && !a.TestAttr(Attribute.SEALED), a, b)
        }
        if (prefix == "INTERFACE") {
            Check("INTERFACE_MODIFIER_PUBLIC_DELETED", RemovedAttr(a, b, Attribute.PUBLIC) && !a.TestAttr(Attribute.SEALED), a, b)
            Check("INTERFACE_MODIFIER_SEALED_ADDED", AddedAttr(a, b, Attribute.SEALED), a, b)
            Check("INTERFACE_MODIFIER_SEALED_DELETED", RemovedAttr(a, b, Attribute.SEALED) && !b.TestAttr(Attribute.PUBLIC), a, b)
        }
    }

    public func CompareAnnotations(a: Decl, b: Decl, owner: Option<Decl>): Unit {
        let (had, wasStrict) = Deprecation(a); let (has, strict) = Deprecation(b)
        let added = !had && has && strict
        let changed = had && has && !wasStrict && strict
        let lostFrozen = Frozen(a) && !Frozen(b)
        if (let Some(p) <- owner) {
            let prefix = Prefix(p)
            let isProperty = a.astKind == ASTKind.PROP_DECL
            let ctor = a.TestAttr(Attribute.CONSTRUCTOR)
            if (IsVar(a)) {
                let base = if (prefix == "STRUCT") { "STRUCT_VAR" } else { "CLASS_MEMBER_VAR" }
                Check(base + "_DEPRE_ANNO_ADD", added, a, b)
                Check(base + "_DEPRE_ANNO_MOD", changed, a, b)
            } else if (a.astKind == ASTKind.FUNC_DECL || isProperty) {
                let kind = if (isProperty) { "PROP" } else { "FUNC" }
                if (prefix == "STRUCT" || prefix == "ENUM") {
                    let base = prefix + if (ctor) { "_INIT_FUNC" } else { "_MEMBER_" + kind }
                    Check(base + "_ANNO_CHANGED", added || changed, a, b)
                    Check(base + "_ANNO_CHANGED2", lostFrozen, a, b)
                } else if (prefix == "CLASS") {
                    let base = if (ctor) { "CLASS_CONSTRUCTOR" } else { "CLASS_INSTANCE_MEMBER_" + kind }
                    Check(base + "_FROZEN_ANNO_DELETED", lostFrozen, a, b)
                    Check(base + "_DEPRE_ANNO_ADDED", added, a, b)
                    Check(base + "_DEPRE_ANNO_CHANGED", changed, a, b)
                } else {
                    let base = prefix + "_MEMBER_" + kind
                    Check(base + "_DEPRECATED_CHANGED", added || changed, a, b)
                    Check(base + "_FROZEN_DELETED", lostFrozen, a, b)
                }
            }
        } else {
            let prefix = Prefix(a)
            if (prefix == "VAR" || prefix == "FUNC" || prefix == "STRUCT" || prefix == "ENUM" || prefix == "CLASS" || prefix == "INTERFACE") {
                Check(prefix + "_DEPRE_ANNO_ADD", added, a, b)
                Check(prefix + "_DEPRE_ANNO_MOD", changed, a, b)
            }
            if (prefix == "FUNC" || prefix == "STRUCT") {
                Check(prefix + "_C_ANNO_ADD", AddedAttr(a, b, Attribute.C) && (prefix == "STRUCT" || !b.TestAttr(Attribute.UNSAFE)), a, b)
                Check(prefix + "_C_ANNO_DEL", RemovedAttr(a, b, Attribute.C), a, b)
            }
            if (prefix == "FUNC") {
                Check("FUNC_FROZEN_ANNO", lostFrozen, a, b)
                Check("FUNC_CALLINGCONV_ANNO", a.TestAttr(Attribute.C) != b.TestAttr(Attribute.C) ||
                    a.TestAttr(Attribute.STD_CALL) != b.TestAttr(Attribute.STD_CALL), a, b)
            }
        }
    }
}

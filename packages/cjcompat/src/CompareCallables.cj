package cjcompat

import std.collection.*
import cjcj::ast.*

extend Comparison {
    public func CompareFunction(a: Decl, b: Decl, owner: Option<Decl>): Unit {
        let ap = Params(a)
        let bp = Params(b)
        let ctor = a.TestAttr(Attribute.CONSTRUCTOR)
        var appendedDefault = ctor && bp.size == ap.size + 1
        if (appendedDefault) {
            for (i in 0..ap.size) {
                if (!SameType(ap[i].GetTy(), bp[i].GetTy()) || ap[i].identifier != bp[i].identifier) { appendedDefault = false }
            }
            appendedDefault = appendedDefault && bp[bp.size - 1].isNamedParam && HasDefault(bp[bp.size - 1])
        }
        Check("FUNC_PARAM_ADDED_ABI", appendedDefault, a, b)
        if (!appendedDefault) { Check("FUNC_NUM_PARAMS", ap.size != bp.size, a, b) }
        let constBody = a.IsConst() && b.IsConst() || Frozen(a) && Frozen(b)
        if (appendedDefault) {
            for (i in 0..ap.size) {
                let x = ap[i]
                let y = bp[i]
                Check("FUNC_PARAMETER_NAMED_TO_UNNAMED", x.isNamedParam && !y.isNamedParam, x, y)
                Check("FUNC_PARAMETER_UNNAMED_TO_NAMED", !x.isNamedParam && y.isNamedParam, x, y)
                Check("FUNC_DROP_DEFAUT_VALUE_OF_NAMED_PARAMETER", x.isNamedParam && HasDefault(x) && !HasDefault(y), x, y)
                Check("FUNC_PARAMETER_VALUE_CHANGE_OF_CONST_OR_FROZEN", constBody && HasDefault(x) && HasDefault(y) && BodyHash(x) != BodyHash(y), x, y)
                if (let Some(p) <- owner) {
                    Check("FUNC_MEMBER_PARAMETER_VALUE_ADD_OF_CONST_OR_FROZEN", x.isMemberParam && y.isMemberParam &&
                        !HasDefault(x) && HasDefault(y) && ConstOrFrozenInit(p), x, y)
                }
            }
        }
        if (ap.size == bp.size) {
            var sameNamedSet = true
            var sameUnnamedSet = true
            var movedNamed = false
            var movedUnnamed = false
            for (i in 0..ap.size) {
                if (ap[i].isNamedParam != bp[i].isNamedParam) { sameNamedSet = false; sameUnnamedSet = false; break }
                var found = false
                for (q in bp) {
                    if (q.identifier == ap[i].identifier && q.isNamedParam == ap[i].isNamedParam && SameType(q.GetTy(), ap[i].GetTy())) { found = true }
                }
                if (ap[i].isNamedParam) {
                    sameNamedSet = sameNamedSet && found
                    movedNamed = movedNamed || ap[i].identifier != bp[i].identifier
                } else {
                    sameUnnamedSet = sameUnnamedSet && found
                    movedUnnamed = movedUnnamed || ap[i].identifier != bp[i].identifier
                }
            }
            let reordered = movedNamed && sameNamedSet || movedUnnamed && sameUnnamedSet
            Check("FUNC_CHANGE_ORDER_OF_NAMED_PARAMETER", movedNamed && sameNamedSet, a, b)
            Check("FUNC_CHANGE_ORDER_OF_UNNAMED_PARAMETER", movedUnnamed && sameUnnamedSet, a, b)
            if (reordered) {
                if (movedNamed && sameNamedSet) {
                    for (x in ap where x.isNamedParam) {
                        for (y in bp where y.isNamedParam && y.identifier == x.identifier) {
                            Check("FUNC_DROP_DEFAUT_VALUE_OF_NAMED_PARAMETER", HasDefault(x) && !HasDefault(y), x, y)
                            Check("FUNC_PARAMETER_VALUE_CHANGE_OF_CONST_OR_FROZEN", constBody && HasDefault(x) && HasDefault(y) && BodyHash(x) != BodyHash(y), x, y)
                            if (let Some(p) <- owner) {
                                Check("FUNC_MEMBER_PARAMETER_VALUE_ADD_OF_CONST_OR_FROZEN", x.isMemberParam && y.isMemberParam &&
                                    !HasDefault(x) && HasDefault(y) && ConstOrFrozenInit(p), x, y)
                            }
                            break
                        }
                    }
                }
            } else {
                for (i in 0..ap.size) {
                    let x = ap[i]
                    let y = bp[i]
                    Check("FUNC_PARAMETER_NAMED_TO_UNNAMED", x.isNamedParam && !y.isNamedParam, x, y)
                    Check("FUNC_PARAMETER_UNNAMED_TO_NAMED", !x.isNamedParam && y.isNamedParam, x, y)
                    Check("FUNC_CHANGE_NAME_OF_NAMED_PARAMETER", x.isNamedParam && x.identifier != y.identifier, x, y)
                    Check("FUNC_DROP_DEFAUT_VALUE_OF_NAMED_PARAMETER", x.isNamedParam && HasDefault(x) && !HasDefault(y), x, y)
                    let sameTy = SameType(x.GetTy(), y.GetTy())
                    if (x.identifier == y.identifier && sameTy) {
                        Check("FUNC_PARAMETER_VALUE_CHANGE_OF_CONST_OR_FROZEN", constBody && HasDefault(x) && HasDefault(y) && BodyHash(x) != BodyHash(y), x, y)
                        if (let Some(p) <- owner) {
                            Check("FUNC_MEMBER_PARAMETER_VALUE_ADD_OF_CONST_OR_FROZEN", x.isMemberParam && y.isMemberParam &&
                                !HasDefault(x) && HasDefault(y) && ConstOrFrozenInit(p), x, y)
                        }
                    }
                    if (!sameTy && x.isMemberParam && y.isMemberParam) {
                        Check("FUNC_CHANGE_TYPE_OF_MEMBER_PARAMETER", x.identifier == y.identifier, x, y)
                    } else if (!sameTy && x.isNamedParam == y.isNamedParam) {
                        let openMember = if (let Some(p) <- owner) {
                            p.astKind == ASTKind.CLASS_DECL && a.TestAttr(Attribute.OPEN) && !a.TestAttr(Attribute.STATIC) && !ctor
                        } else { false }
                        if (openMember) { Check("FUNC_CHANGE_TYPE_OF_PARAMETER_OPEN", true, x, y) }
                        else if (IsSubtype(x.GetTy(), y.GetTy())) { Check("FUNC_CHANGE_TYPE_OF_PARAMETER", true, x, y) }
                        else { Check("FUNC_CHANGE_TYPE_OF_PARAMETER_NOT_PARENT_TYPE", true, x, y) }
                    }
                }
            }
        }
        if (!ctor && !a.TestAttr(Attribute.ENUM_CONSTRUCTOR)) {
            let t1 = ReturnType(a)
            let t2 = ReturnType(b)
            if (!SameType(t1, t2)) {
                if (let Some(p) <- owner) {
                    if (p.astKind == ASTKind.INTERFACE_DECL) { Check("INTERFACE_MEMBER_FUNC_RETURN_TYPE", true, a, b) }
                    else if (p.astKind == ASTKind.CLASS_DECL && a.TestAttr(Attribute.OPEN) && !a.TestAttr(Attribute.STATIC)) {
                        Check("FUNC_RETURN_TYPE_OPEN", true, a, b)
                    } else { CheckReturn(a, b, t1, t2) }
                } else { CheckReturn(a, b, t1, t2) }
            }
        }
        Check("CONST_OR_FROZEN_BODY_CHANGE", constBody && BodyHash(a) != BodyHash(b), a, b)
    }

    public func CheckReturn(a: Decl, b: Decl, old: Option<Ty>, now: Option<Ty>): Unit {
        let subtype = IsSubtype(now, old)
        Check("FUNC_RETURN_TYPE_SUBTYPE", !subtype, a, b)
        Check("FUNC_RETURN_TYPE_CLASS_LIKE", subtype && !(ClassLike(old) && ClassLike(now)), a, b)
    }

    public func CompareProperty(a: Decl, b: Decl, owner: Decl): Unit {
        let prefix = Prefix(owner)
        let rule = if (prefix == "CLASS") { "CLASS_INSTANCE_MEMBER_PROP_RETURN_TYPE_CHANGED" }
            else { prefix + "_MEMBER_PROP_RETURN_TYPE_CHANGED" }
        Check(rule, !SameType(a.GetTy(), b.GetTy()), a, b)
        let x = (a as PropDecl).getOrThrow()
        let y = (b as PropDecl).getOrThrow()
        if (Frozen(a) && Frozen(b)) {
            if (!x.getters.isEmpty() && !y.getters.isEmpty()) {
                Check("CONST_OR_FROZEN_BODY_CHANGE", BodyHash(x.getters[0]) != BodyHash(y.getters[0]), x.getters[0], y.getters[0])
            }
            if (!x.setters.isEmpty() && !y.setters.isEmpty()) {
                Check("CONST_OR_FROZEN_BODY_CHANGE", BodyHash(x.setters[0]) != BodyHash(y.setters[0]), x.setters[0], y.setters[0])
            }
        }
    }

    public func Overrides(d: Decl, owner: Decl): Bool {
        if (d.TestAttr(Attribute.OVERRIDE)) { return true }
        if (let Some(p) <- (owner as InheritableDecl)) {
            for (base in p.inheritedTypes) {
                if (let Some(inherited) <- Ty.GetInheritableDeclPtrOfTy(base.GetTy())) {
                    for (member in Members(inherited)) {
                        if (SameCallable(member, d) && !member.TestAttr(Attribute.ABSTRACT)) { return true }
                    }
                    if (Overrides(d, inherited)) { return true }
                }
            }
        }
        return false
    }

    public func AddedCallable(b: Decl, owner: Decl, old: ArrayList<Decl>, now: ArrayList<Decl>): Unit {
        let prefix = Prefix(owner)
        let isProperty = b.astKind == ASTKind.PROP_DECL
        let kind = if (isProperty) { "PROP" } else { "FUNC" }
        let isStatic = b.TestAttr(Attribute.STATIC)
        if (prefix == "CLASS" && b.TestAttr(Attribute.CONSTRUCTOR)) {
            var hasMember = false
            for (p in Params(b)) { hasMember = hasMember || p.isMemberParam }
            Emit("PRIMARY_CONSTRUCTOR_ADDED", hasMember, newNode: Some(b))
            return
        }
        if (prefix == "INTERFACE") {
            let hasBody = b.TestAttr(Attribute.DEFAULT)
            let atEnd = AtCallableEnd(b, old, now, false)
            let base = "INTERFACE_MEMBER_" + kind
            if (!atEnd && !hasBody) {
                Emit(base + "_WITHOUT_DEFAULT_IMP_ADDED", true, newNode: Some(b))
            } else {
                Emit("INTERFACE_" + if (isStatic) { "STATIC" } else { "INSTANCE" } + "_MEMBER_" + kind + "_ADDED",
                    Overrides(b, owner), newNode: Some(b))
                Emit(base + "_ADDED", !atEnd && !HasUnimplemented(b, owner), newNode: Some(b))
                Emit(base + "_WITHOUT_DEFAULT_IMP_ADDED2", !hasBody || HasUnimplemented(b, owner), newNode: Some(b))
            }
            return
        }
        if (prefix == "CLASS" && !isStatic) {
            Emit("CLASS_INSTANCE_MEMBER_" + kind + "_ADDED", HasUnimplemented(b, AfterOwner(owner)), newNode: Some(b))
            Emit("CLASS_INSTANCE_MEMBER_" + kind + "_ADDED2", Overrides(b, AfterOwner(owner)), newNode: Some(b))
            Emit("CLASS_OPEN_INSTANCE_MEMBER_" + if (isProperty) { "PROPS" } else { "FUNCS" } + "_ADDED",
                b.TestAnyAttr(Attribute.OPEN, Attribute.ABSTRACT) && !AtCallableEnd(b, old, now, true), newNode: Some(b))
        } else {
            Emit(prefix + "_" + if (isStatic) { "STATIC" } else { "INSTANCE" } + "_MEMBER_" + kind + "_ADDED",
                Overrides(b, if (prefix == "CLASS") { AfterOwner(owner) } else { owner }), newNode: Some(b))
        }
    }

    public func AtCallableEnd(b: Decl, old: ArrayList<Decl>, now: ArrayList<Decl>, openOnly: Bool): Bool {
        var reached = false
        for (d in now) {
            if (d == b) { reached = true; continue }
            if (!reached || !(d.astKind == ASTKind.FUNC_DECL || d.astKind == ASTKind.PROP_DECL)) { continue }
            if (openOnly && !d.TestAnyAttr(Attribute.OPEN, Attribute.ABSTRACT)) { continue }
            for (a in old) { if (Identity(a) == Identity(d)) { return false } }
        }
        return true
    }

    public func HasUnimplemented(d: Decl, owner: Decl): Bool {
        if (let Some(p) <- (owner as InheritableDecl)) {
            for (base in p.inheritedTypes) {
                if (let Some(parent) <- Ty.GetInheritableDeclPtrOfTy(base.GetTy())) {
                    for (member in Members(parent)) {
                        if (SameCallable(member, d) && member.TestAttr(Attribute.ABSTRACT)) { return true }
                    }
                    if (HasUnimplemented(d, parent)) { return true }
                }
            }
        }
        return false
    }
}

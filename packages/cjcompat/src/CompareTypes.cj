package cjcompat

import std.collection.*
import cjcj::ast.*
import cjcj::sema.TypeManager

private func InheritedTypes(decl: InheritableDecl): (HashMap<String, Type>, HashSet<String>) {
    let interfaces = HashMap<String, Type>()
    let classes = HashSet<String>()
    for (base in decl.inheritedTypes) {
        let ty = RequiredType(base.GetTy())
        let name = TypeName(Some(ty))
        if (ty.IsClass()) { classes.add(name) } else { interfaces[name] = base }
    }
    (interfaces, classes)
}

extend Comparison {
    public func CompareGenerics(a: Decl, b: Decl): Unit {
        let prefix = Prefix(a)
        if (!(prefix == "FUNC" || prefix == "STRUCT" || prefix == "ENUM" || prefix == "CLASS" || prefix == "INTERFACE" || prefix == "EXTEND")) { return }
        let x = GenericParams(a)
        let y = GenericParams(b)
        Check(prefix + "_GENERIC_PARAM_ADDED", x.size < y.size, a, b)
        Check(prefix + "_GENERIC_PARAM_DELETED", x.size > y.size, a, b)
        if (x.size == y.size) {
            var reordered = false; var sameSet = true
            for (i in 0..x.size) {
                reordered = reordered || x[i].identifier != y[i].identifier
                sameSet = sameSet && y.any { p => p.identifier == x[i].identifier }
            }
            Check(prefix + "_GENERIC_PARAM_CHANGED", reordered && sameSet, a, b)
        }
        let old = Constraints(a)
        let now = Constraints(b)
        for ((name, _) in now) {
            if (!old.contains(name)) { Check(prefix + "_GENERIC_CONSTRAINT_ADDED", true, a, b) }
        }
        for ((name, bounds) in old) {
            let newBounds = match (now.get(name)) {
                case Some(values) => values
                case None =>
                    Check(prefix + "_GENERIC_CONSTRAINT_DELETED", true, a, b)
                    continue
            }
            if (bounds.size < newBounds.size) { Check(prefix + "_GENERIC_CONSTRAINT_ADDED", true, a, b) }
            else if (bounds.size > newBounds.size) { Check(prefix + "_GENERIC_CONSTRAINT_DELETED", true, a, b) }
            if (bounds.size == newBounds.size &&
                bounds.all { t => newBounds.any { u => BoundName(t) == BoundName(u) } } &&
                newBounds.all { u => bounds.any { t => BoundName(t) == BoundName(u) } }) {
                continue
            }
            // Relaxing the constraints is compatible if each new bound is implied by an old one.
            let allImplied = newBounds.all { u =>
                bounds.any { t => BoundName(t) == BoundName(u) || IsSubtype(t.GetTy(), u.GetTy()) }
            }
            if (bounds.size == newBounds.size) {
                Check(prefix + if (allImplied) { "_GENERIC_CONSTRAINT_CHANGED" } else { "_GENERIC_CONSTRAINT_CHANGED_NOT_PARENT_TYPE" }, true, a, b)
            } else if (!allImplied) {
                Check(prefix + "_GENERIC_CONSTRAINT_CHANGED_NOT_PARENT_TYPE", true, a, b)
            }
        }
    }

    public func CompareInheritance(a: InheritableDecl, b: InheritableDecl): Unit {
        let prefix = Prefix(a)
        let (old, oldClass) = InheritedTypes(a)
        let (now, newClass) = InheritedTypes(b)
        if (prefix != "EXTEND" || ExportedExtend(a)) {
            Check("INTERFACE_" + prefix + "_IMPL_DELETED", old.size > now.size, a, b)
            if (old.size <= now.size) {
                for ((name, _) in old) { Check("INTERFACE_" + prefix + "_IMPL_CHANGED", !now.contains(name), a, b) }
            }
        }
        if (prefix == "CLASS") {
            Check("SUPERCLASS_CLASS_INHERIT_DELETED", oldClass.size > newClass.size, a, b)
            Check("SUPERCLASS_CLASS_INHERIT_ADDED", oldClass.size < newClass.size, a, b)
            if (oldClass.size <= newClass.size) {
                for (name in oldClass) { Check("SUPERCLASS_CLASS_INHERIT_CHANGED", !newClass.contains(name), a, b) }
            }
        }
        if (prefix == "CLASS" || prefix == "INTERFACE") {
            for ((name, ty) in now) {
                if (old.contains(name)) { continue }
                if (let Some(d) <- Ty.GetInheritableDeclPtrOfTy(ty.GetTy())) {
                    Check("INTERFACE_" + prefix + "_IMPL_ADDED", HasAbstractInterface(d), a, b)
                }
            }
        }
    }

    public func HasAbstractInterface(d: Decl): Bool {
        let members = ArrayList<Decl>()
        for (ty in after.types.GetAllSuperTys(RequiredType(d.GetTy())).values) {
            if (let Some(parent) <- Ty.GetInheritableDeclPtrOfTy(Some(ty))) { members.add(all: Members(parent)) }
        }
        members.add(all: Members(d))
        for (member in members) {
            if (!member.TestAttr(Attribute.ABSTRACT)) { continue }
            let implemented = members.any { other => !other.TestAttr(Attribute.ABSTRACT) && SameCallable(member, other) }
            if (!implemented) { return true }
        }
        return false
    }
}

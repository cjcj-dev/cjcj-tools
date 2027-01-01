package cjcompat

import std.collection.*
import cjcj::ast.*

extend Comparison {
    public func CompareDecls(old: ArrayList<Decl>, now: ArrayList<Decl>, owner: Option<Decl>): Unit {
        let matched = HashSet<Decl>()
        let exact = HashMap<Decl, Decl>()
        let sameLayout = SameNamelessDecls(old, now, owner)
        // Reserve exact identity matches first so a deleted overload cannot
        // steal an unchanged sibling overload as its fallback match.
        for (a in old) {
            for (b in now) {
                if (!matched.contains(b) && a.astKind == b.astKind && Identity(a) == Identity(b)) {
                    exact[a] = b
                    matched.add(b)
                    break
                }
            }
        }
        for (a in old) {
            var found = exact.get(a)
            // Function signature changes need parameter diagnostics rather than
            // hiding behind a mangled-name deletion; prefer the closest overload.
            if (found.isNone()) {
                var distance: Int64 = Int64.Max
                for (b in now) {
                    if (matched.contains(b) || a.astKind != b.astKind || a.identifier != b.identifier) { continue }
                    if (a.astKind == ASTKind.EXTEND_DECL && Identity(a) != Identity(b)) { continue }
                    let ap = Params(a)
                    let bp = Params(b)
                    var score = if (ap.size > bp.size) { ap.size - bp.size } else { bp.size - ap.size }
                    for (i in 0..min(ap.size, bp.size)) {
                        if (!SameType(ap[i].GetTy(), bp[i].GetTy())) { score++ }
                    }
                    if (score < distance) { found = Some(b); distance = score }
                }
            }
            if (found.isNone() && a.TestAttr(Attribute.PRIVATE) && visibleOld.contains(a)) {
                for (b in now) {
                    if (!matched.contains(b) && a.astKind == b.astKind && a.identifier == b.identifier) {
                        Emit(Prefix(a) + "_LOCATION_CHANGED", true, oldNode: Some(a), newNode: Some(b))
                        found = Some(b); break
                    }
                }
            }
            if (let Some(b) <- found) {
                let prefix = Prefix(a)
                if (owner.isNone() && a.TestAttr(Attribute.PRIVATE) && visibleOld.contains(a) && visibleNew.contains(b) &&
                    Identity(a) != Identity(b) && (prefix == "VAR" || prefix == "FUNC" || prefix == "STRUCT" ||
                    prefix == "ENUM" || prefix == "CLASS" || prefix == "INTERFACE")) {
                    Emit(prefix + "_LOCATION_CHANGED", true, oldNode: Some(a), newNode: Some(b))
                }
                matched.add(b)
                CompareDecl(a, b, owner)
            } else if (!(sameLayout && IsVar(a) && !Visible(a))) { Deleted(a, owner) }
        }
        for (b in now) {
            if (!matched.contains(b) && !(sameLayout && IsVar(b) && !Visible(b))) { Added(b, owner, old, now) }
        }
        if (let Some(parent) <- owner) { this.CompareOrder(old, now, parent) }
    }

    public func Deleted(a: Decl, owner: Option<Decl>): Unit {
        if (let Some(p) <- owner) {
            let prefix = Prefix(p)
            if (a.TestAttr(Attribute.ENUM_CONSTRUCTOR)) { Emit("ENUM_CONSTRUCTOR_DELETED", true, oldNode: Some(a)); return }
            if (IsVar(a)) {
                if (prefix == "STRUCT") {
                    let rule = if (a.TestAttr(Attribute.STATIC)) { "STRUCT_STATIC_VAR_DEL" }
                        else if (Visible(a)) { "STRUCT_INSTANCE_VAR_DEL" } else { "STRUCT_INST_NO_PUBLIC_VAR_DEL" }
                    Emit(rule, !a.TestAttr(Attribute.STATIC) || visibleOld.contains(a), oldNode: Some(a))
                } else if (prefix == "CLASS") {
                    let rule = if (a.TestAttr(Attribute.STATIC)) { "CLASS_STATIC_MEMBER_VAR_DELETED" }
                        else if (Visible(a)) { "CLASS_PUBLIC_MEMBER_VAR_DELETED" } else { "CLASS_MEMBER_VAR_DELETED_ABI" }
                    Emit(rule, Visible(a) || !a.TestAttr(Attribute.STATIC), oldNode: Some(a))
                }
            } else if (visibleOld.contains(a)) {
                var rule = prefix + "_MEMBER_FUNC_DELETED"
                if (a.astKind == ASTKind.PROP_DECL) {
                    rule = if (prefix == "CLASS") { "CLASS_INSTANCE_MEMBER_PROPS_DELETED" } else { prefix + "_MEMBER_PROP_DELETED" }
                } else if (a.TestAttr(Attribute.CONSTRUCTOR)) {
                    rule = if (prefix == "CLASS") { "CLASS_CONSTRUCTOR_DELETED" } else { "STRUCT_INIT_FUNC_DELETED" }
                } else if (prefix == "CLASS") { rule = "CLASS_INSTANCE_MEMBER_FUNCS_DELETED" }
                else if (prefix == "EXTEND") {
                    rule = if (a.IsConst() && a.TestAttr(Attribute.PRIVATE)) { "EXTEND_PRIVATE_MEMBER_FUNC_CHANGED" }
                        else if (ExtendedClass(p)) { "EXTEND_MEMBER_FUNC_DELETED1" } else { "EXTEND_MEMBER_FUNC_DELETED2" }
                }
                Emit(rule, true, oldNode: Some(a))
            }
            if ((prefix == "CLASS" || prefix == "STRUCT") && a.TestAttr(Attribute.CONSTRUCTOR) && !Visible(a)) {
                var hasMember = false; var allPrivate = true
                for (param in Params(a)) {
                    if (param.isMemberParam) { hasMember = true; allPrivate = allPrivate && param.TestAttr(Attribute.PRIVATE) }
                }
                Emit(if (allPrivate) { "PRIMARY_CONSTRUCTOR_NON_PUBLIC_DELETED2" } else { "PRIMARY_CONSTRUCTOR_NON_PUBLIC_DELETED" },
                    hasMember, oldNode: Some(a))
            }
        } else if (visibleOld.contains(a)) {
            let rule = if (a.astKind == ASTKind.TYPE_ALIAS_DECL) { "DEL_TYPE_ALIAS" } else { Prefix(a) + "_DELETED" }
            Emit(rule, true, oldNode: Some(a))
        }
    }

    public func Added(b: Decl, owner: Option<Decl>, old: ArrayList<Decl>, now: ArrayList<Decl>): Unit {
        if (let Some(p) <- owner) {
            let prefix = Prefix(p)
            if (b.TestAttr(Attribute.ENUM_CONSTRUCTOR)) {
                let e = (p as EnumDecl) ?? throw Exception("CJO enum constructor has no enum owner")
                var nonExhaustive = e.hasEllipsis
                for (decl in TopDecls(after.root)) {
                    if (let Some(candidate) <- (decl as EnumDecl) && Identity(candidate) == Identity(e)) {
                        nonExhaustive = nonExhaustive && candidate.hasEllipsis
                    }
                }
                var allWithoutValues = true
                var oldCount: Int64 = 0; var newCount: Int64 = 0
                for (d in old) { if (d.TestAttr(Attribute.ENUM_CONSTRUCTOR)) { oldCount++; allWithoutValues = allWithoutValues && d.astKind != ASTKind.FUNC_DECL } }
                for (d in now) { if (d.TestAttr(Attribute.ENUM_CONSTRUCTOR)) { newCount++ } }
                Emit("ENUM_CONSTRUCTOR_ADDED_EXHAUSTIVE", !nonExhaustive, newNode: Some(b))
                Emit("ENUM_CONSTRUCTOR_ADDED_NON_EXHAUSTIVE", nonExhaustive &&
                    (oldCount <= 256 && newCount > 256 || allWithoutValues && b.astKind == ASTKind.FUNC_DECL || !AtEnd(b, old, now)),
                    newNode: Some(b))
            } else if (IsInstanceVar(b)) {
                if (prefix == "STRUCT") { Emit("STRUCT_MEMBER_VAR_ADDED_ABI", true, newNode: Some(b)) }
                if (prefix == "CLASS") {
                    Emit("CLASS_MEMBER_VAR_ADDED_ABI", p.TestAttr(Attribute.OPEN) && !p.TestAttr(Attribute.SEALED) || !AtEnd(b, old, now), newNode: Some(b))
                }
            } else if (b.astKind == ASTKind.FUNC_DECL || b.astKind == ASTKind.PROP_DECL) {
                this.AddedCallable(b, p, old, now)
            }
        }
    }

    public func AtEnd(b: Decl, old: ArrayList<Decl>, now: ArrayList<Decl>): Bool {
        var reached = false
        for (d in now) {
            if (b.TestAttr(Attribute.ENUM_CONSTRUCTOR) && !d.TestAttr(Attribute.ENUM_CONSTRUCTOR) || IsVar(b) && !IsInstanceVar(d)) { continue }
            if (d == b) { reached = true; continue }
            if (reached) {
                for (a in old) {
                    if (IsVar(b) && !IsInstanceVar(a)) { continue }
                    if (Identity(a) == Identity(d)) { return false }
                }
            }
        }
        return true
    }

    public func AfterOwner(owner: Decl): Decl {
        for (decl in TopDecls(after.root)) {
            if (decl.astKind == owner.astKind && (Identity(decl) == Identity(owner) || decl.identifier == owner.identifier)) { return decl }
        }
        throw Exception("CJO owner correspondence missing: " + owner.identifier.Val())
    }

    public func CompareDecl(a: Decl, b: Decl, owner: Option<Decl>): Unit {
        if (!visibleOld.contains(a) && owner.isNone() && !a.TestAttr(Attribute.FOREIGN)) { return }
        if (visibleOld.contains(a)) {
            this.CompareModifiers(a, b, owner)
            this.CompareAnnotations(a, b, owner)
            this.CompareGenerics(a, b)
            if (a.astKind == ASTKind.FUNC_DECL) { this.CompareFunction(a, b, owner) }
            if ((let Some(x) <- (a as PropDecl)) && (let Some(y) <- (b as PropDecl))) {
                this.CompareProperty(x, y, owner ?? throw Exception("CJO property has no owner"))
            }
        } else if (IsVar(a) && a.TestAttr(Attribute.PROTECTED)) {
            // The native class-field annotation rule includes protected fields
            // without adding them to the module-visible declaration closure.
            if (let Some(p) <- owner) {
                if (p.astKind == ASTKind.CLASS_DECL && visibleOld.contains(p) && visibleNew.contains(AfterOwner(p))) {
                    this.CompareAnnotations(a, b, owner)
                }
            }
        }
        if (owner.isNone() && a.astKind == ASTKind.FUNC_DECL && a.TestAttr(Attribute.FOREIGN)) {
            Check("FUNC_CALLINGCONV_ANNO", a.TestAttr(Attribute.C) != b.TestAttr(Attribute.C) ||
                a.TestAttr(Attribute.STD_CALL) != b.TestAttr(Attribute.STD_CALL), a, b)
        }
        if (IsVar(a) && (let Some(x) <- (a as VarDecl)) && (let Some(y) <- (b as VarDecl))) {
            this.CompareVariable(x, y, owner)
        }
        if ((let Some(x) <- (a as InheritableDecl)) && (let Some(y) <- (b as InheritableDecl))) {
            this.CompareInheritance(x, y)
            CompareDecls(Members(a), Members(b), Some(a))
        }
        if ((let Some(x) <- (a as TypeAliasDecl)) && (let Some(y) <- (b as TypeAliasDecl))) {
            Check("MOD_TYPE_ALIAS", !SameType(x.typeNode?.GetTy() ?? None, y.typeNode?.GetTy() ?? None), a, b)
        }
    }

    public func ImportKey(i: ImportSpec): String {
        var name = ""
        for (part in i.content.prefixPaths) { name += part + "/" }
        return name + i.content.identifier.Val()
    }

    public func SameImportPackage(a: ImportSpec, b: ImportSpec): Bool {
        if (!a.content.isDecl || !b.content.isDecl || a.content.prefixPaths.size != b.content.prefixPaths.size) { return false }
        for (i in 0..a.content.prefixPaths.size) { if (a.content.prefixPaths[i] != b.content.prefixPaths[i]) { return false } }
        return true
    }

    public func CompareImports(): Unit {
        let old = HashMap<String, ImportSpec>()
        let now = HashMap<String, ImportSpec>()
        for (f in before.root.files) { for (i in f.imports) { old[ImportKey(i)] = i } }
        for (f in after.root.files) { for (i in f.imports) { now[ImportKey(i)] = i } }
        let checked = HashSet<String>()
        for ((name, i) in old) {
            if (now.contains(name)) {
                let j = now[name]
                Emit("ADD_IMPORT_STATEMENT", !i.TestAttr(Attribute.PUBLIC) && j.TestAttr(Attribute.PUBLIC), newNode: Some(j))
                Emit("DEL_IMPORT_STATEMENT", i.TestAttr(Attribute.PUBLIC) && !j.TestAttr(Attribute.PUBLIC), oldNode: Some(i), newNode: Some(j))
                continue
            }
            var paired = false
            for ((key, j) in now) {
                if (!old.contains(key) && !checked.contains(ImportKey(j)) && SameImportPackage(i, j)) {
                    checked.add(ImportKey(j)); paired = true
                    if (i.TestAttr(Attribute.PUBLIC)) {
                        Emit("DEL_IMPORT_STATEMENT", true, oldNode: Some(i))
                        Emit("ADD_IMPORT_STATEMENT", true, newNode: Some(j))
                    }
                    break
                }
            }
            Emit(if (i.TestAttr(Attribute.PUBLIC)) { "DEL_IMPORT_STATEMENT" } else { "DEL_NONPUBLIC_IMPORT_STATEMENT" },
                !paired, oldNode: Some(i))
        }
        for ((name, j) in now) {
            Emit("ADD_IMPORT_STATEMENT", !old.contains(name) && !checked.contains(ImportKey(j)), newNode: Some(j))
        }
    }
}

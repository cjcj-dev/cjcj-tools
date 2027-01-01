package cjcompat

import std.collection.*
import cjcj::ast.*
import cjcj::sema.TypeManager

class Finding {
    Finding(let id: String, let oldNode: Option<Node>, let newNode: Option<Node>) {}
}

class Comparison {
    let before: Library
    let after: Library
    let options: Options
    let catalog = RuleCatalog()
    let findings = ArrayList<Finding>()
    let usedFindings = HashSet<String>()
    let visibleOld = HashSet<Decl>()
    let visibleNew = HashSet<Decl>()
    init(before: Library, after: Library, options: Options) {
        this.before = before
        this.after = after
        this.options = options
        if (AccessName(before.root.accessible) == "public" || AccessName(before.root.accessible) == "internal") {
            CollectVisible(TopDecls(before.root), visibleOld)
        }
        if (AccessName(after.root.accessible) == "public" || AccessName(after.root.accessible) == "internal") {
            CollectVisible(TopDecls(after.root), visibleNew)
        }
    }

    public func CollectVisible(decls: ArrayList<Decl>, visible: HashSet<Decl>): Unit {
        for (d in decls) {
            if (d.TestAttr(Attribute.PUBLIC) || ExportedExtend(d)) { InsertVisible(d, visible) }
        }
    }

    public func InsertVisible(d: Decl, visible: HashSet<Decl>): Unit {
        if (!visible.add(d)) { return }
        if (let Some(p) <- (d as InheritableDecl)) {
            for (base in p.inheritedTypes) {
                if (let Some(parent) <- Ty.GetInheritableDeclPtrOfTy(base.GetTy())) { InsertVisible(parent, visible) }
            }
        }
        for (member in Members(d)) {
            let protectedMember = member.TestAttr(Attribute.PROTECTED) &&
                (d.astKind == ASTKind.CLASS_DECL || ExtendedClass(d)) &&
                (member.astKind == ASTKind.FUNC_DECL || member.astKind == ASTKind.PROP_DECL)
            if (member.TestAttr(Attribute.PUBLIC) || protectedMember || member.TestAttr(Attribute.ENUM_CONSTRUCTOR)) {
                InsertVisible(member, visible)
            }
            if (let Some(v) <- (member as VarDecl)) { CollectValueReferences(v, visible) }
        }
        if (d.IsConst() || Frozen(d)) {
            for (dep in d.dependencies) {
                if (let Some(value) <- dep) { InsertVisible(value, visible) }
            }
            let _ = Walker(d, visitPre: Some({node: Node =>
                if (let Some(target) <- node.GetTarget()) {
                    if (!target.TestAttr(Attribute.PUBLIC)) { InsertVisible(target, visible) }
                    if (let Some(parent) <- target.outerDecl) {
                        if (target.TestAttr(Attribute.CONSTRUCTOR) || parent.TestAttr(Attribute.GLOBAL) && !parent.TestAttr(Attribute.PUBLIC)) {
                            InsertVisible(parent, visible)
                        }
                    }
                }
                return VisitAction.WALK_CHILDREN
            })).Walk()
            if (let Some(v) <- (d as VarDecl)) { CollectValueReferences(v, visible) }
        }
    }

    public func CollectValueReferences(v: VarDecl, visible: HashSet<Decl>): Unit {
        if (let Some(value) <- v.initializer) {
            let _ = Walker(value, visitPre: Some({node: Node =>
                if (let Some(target) <- node.GetTarget()) {
                    if (!target.TestAttr(Attribute.PUBLIC)) { InsertVisible(target, visible) }
                    if (target.TestAttr(Attribute.CONSTRUCTOR)) {
                        if (let Some(parent) <- target.outerDecl) { InsertVisible(parent, visible) }
                    }
                }
                return VisitAction.WALK_CHILDREN
            })).Walk()
        } else if (let Some(decl) <- Ty.GetDeclPtrOfTy(v.GetTy())) {
            if (decl.astKind == ASTKind.STRUCT_DECL || decl.astKind == ASTKind.ENUM_DECL) { InsertVisible(decl, visible) }
        }
    }

    public func Emit(id: String, bad: Bool, oldNode!: Option<Node> = None, newNode!: Option<Node> = None): Unit {
        if (!bad) { return }
        let rule = catalog[id]
        if (!rule.appliesTo(options)) { return }
        let oldId = oldNode.map { node => node.objectId.toString() } ?? ""
        let newId = newNode.map { node => node.objectId.toString() } ?? ""
        let key = "${id}:${oldId}:${newId}"
        if (usedFindings.add(key)) { findings.add(Finding(id, oldNode, newNode)) }
    }

    public func Check(id: String, bad: Bool, a: Decl, b: Decl): Unit {
        Emit(id, bad, oldNode: Some(a), newNode: Some(b))
    }
    // Compare nominal type identities across the two independently loaded graphs.
    // Subtyping walks the compiler-materialized inheritance edges; it never uses
    // object identity across before/after contexts.
    public func IsSubtype(child: Option<Ty>, parent: Option<Ty>): Bool {
        if (SameType(child, parent)) { return true }
        let target = TypeName(parent)
        let ty = RequiredType(child)
        let supers = before.types.GetAllSuperTys(ty)
        let candidates = if (supers.values.isEmpty()) { after.types.GetAllSuperTys(ty) } else { supers }
        for (candidate in candidates.values) {
            if (TypeName(Some(candidate)) == target) { return true }
        }
        false
    }
}

extend Comparison {
    public func Run(): Unit {
        if (options.debug) { PrintDiff() }
        let packageChanged = before.root.fullPackageName != after.root.fullPackageName ||
            AccessName(before.root.accessible) != AccessName(after.root.accessible)
        Emit("PACKAGE_DECL_CHANGED", packageChanged)
        if (packageChanged) { return }
        CompareDecls(TopDecls(before.root), TopDecls(after.root), None)
        this.CompareImports()
    }

    public func PrintDiff(): Unit {
        let old = TopDecls(before.root)
        let now = TopDecls(after.root)
        for (category in ["Deleted", "Added", "Potentially Modified"]) {
            println("\n" + category + " decls: ")
            var count: Int64 = 0
            let nodes = if (category == "Added") { now } else { old }
            let peers = if (category == "Added") { old } else { now }
            for (d in nodes) {
                let exists = peers.any { p => d.astKind == p.astKind && Identity(d) == Identity(p) }
                if (exists == (category == "Potentially Modified")) { println("  " + d.identifier.Val()); count++ }
            }
            if (count == 0) { println("  --none-- ") }
        }
    }

    public func PrintNode(node: Node, side: String): Unit {
        var label = ""
        let sources = if (side == "BEFORE") { before.sources } else { after.sources }
        var file = sources.GetSource(node.begin.fileID).path
        if (let Some(d) <- (node as Decl)) {
            label = if (d.TestAttr(Attribute.ENUM_CONSTRUCTOR)) { "enum_constructor_decl" }
                else { ASTKindName(d.astKind) }
            label += " " + d.identifier.GetRawText() + ": "
            if (file.isEmpty()) { if (let Some(f) <- d.curFile) { file = f.filePath } }
        }
        println("  " + label + "[" + side + "] " + file + ":" + node.begin.line.toString() + ":" +
            node.begin.column.toString() + "-" + node.end.line.toString() + ":" + node.end.column.toString())
    }

    public func Print(): Unit {
        if (findings.isEmpty()) { println("Compatible!"); return }
        println("Incompatible!\n")
        for (finding in findings) {
            let rule = catalog[finding.id]
            println("[${rule.label(options)}] ${rule.description}")
            if (let Some(a) <- finding.oldNode) { PrintNode(a, "BEFORE") }
            if (let Some(b) <- finding.newNode) { PrintNode(b, "AFTER") }
        }
    }
}

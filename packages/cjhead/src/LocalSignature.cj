package cjhead

import cjcj::ast.*
import std.collection.*

// Inspect only types carried by the exported declaration. In particular,
// don't walk function bodies or follow a nominal type to its member declarations.
func modalTy(ty: Ty, seen: HashSet<Ty>): Bool {
    if (!seen.add(ty)) { return false }
    if (let Some(fn) <- (ty as FuncTy)) {
        if (fn.retMode != ASTMode.NOT) { return true }
        for (i in 0..fn.paramTys.size where fn.ParamMode(i) != ASTMode.NOT) { return true }
    }
    for (arg in ty.typeArgs where modalTy(arg, seen)) { return true }
    return false
}

func modalType(value: Option<Type>): Bool {
    let root = value ?? return false;
    let found = [false]
    Walker(root, visitPre: { node: Node =>
        let t = (node as Type) ?? return VisitAction.SKIP_CHILDREN;
        if ((t.modal.map({ m => m.local }) ?? t.resolvedMode) != ASTMode.NOT) { found[0] = true }
        if (let Some(ty) <- t.GetTy()) { if (modalTy(ty, HashSet<Ty>())) { found[0] = true } }
        return if (found[0]) { VisitAction.STOP_NOW } else { VisitAction.WALK_CHILDREN }
    }).Walk()
    return found[0]
}

func modalConstraints(value: Option<Generic>): Bool {
    if (let Some(g) <- value) {
        for (constraint in g.genericConstraints) {
            for (bound in constraint.upperBounds where modalType(bound)) { return true }
        }
    }
    return false
}

func modalBody(value: Option<FuncBody>): Bool {
    let body = value ?? return false;
    for (list in body.paramLists) {
        if ((list.receiverModal.map({ m => m.local }) ?? ASTMode.NOT) != ASTMode.NOT) { return true }
        for (p in list.params where modalType(p.typeNode)) { return true }
    }
    return modalType(body.retType) || modalConstraints(body.generic)
}

func localSignature(decl: Decl): Bool {
    if (modalConstraints(decl.generic)) { return true }
    if (let Some(fn) <- (decl as FuncDecl)) {
        if (HasLocalModifier(fn, TokenKind.EXCLAVE) || HasModalInputs(fn) || modalBody(fn.funcBody)) { return true }
        if (let Some(ty) <- fn.GetTy()) { return modalTy(ty, HashSet<Ty>()) }
    } else if (let Some(ctor) <- (decl as PrimaryCtorDecl)) { return modalBody(ctor.funcBody) }
    else if (let Some(mac) <- (decl as MacroDecl)) { return modalBody(mac.funcBody) }
    else if (let Some(v) <- (decl as VarDeclAbstract)) {
        if (v.resolvedMode != ASTMode.NOT || modalType(v.typeNode)) { return true }
        if (let Some(ty) <- v.GetTy()) { return modalTy(ty, HashSet<Ty>()) }
    } else if (let Some(alias) <- (decl as TypeAliasDecl)) { return modalType(alias.typeNode) }
    else if (let Some(container) <- (decl as InheritableDecl)) {
        for (t in container.inheritedTypes where modalType(t)) { return true }
        if (let Some(ext) <- (container as ExtendDecl)) { return modalType(ext.extendedType) }
    }
    return false
}

package cjcompat

import std.collection.*
import cjcj::ast.*
import cjcj::ast.AnnotationKind as AstAnnotationKind
import cjcj::mangle.BaseMangler
import cjcj::sema.TypeManager

func NormalizedType(value: Ty, args: Array<Ty>): String {
    let text = Ty.ToString(value)
    if (!text.contains("TypeAlias-") && !text.contains("Generics-")) { return text }
    if (let Some(alias) <- (value as TypeAliasTy)) {
        let decl = alias.declPtr ?? return text
        let node = decl.typeNode ?? return text
        let ty = node.GetTy() ?? return text
        return NormalizedType(ty, value.typeArgs.toArray())
    }
    if (let Some(f) <- (value as FuncTy)) {
        let parameters = f.paramTys.iterator().map { p => NormalizedType(p, args) } |> collectString(delimiter: ", ")
        let result = "(${parameters}) -> " + NormalizedType(f.retTy, args)
        return if (f.isC) { "CFunc<" + result + ">" } else { result }
    }
    if (value.HasGeneric() && value.typeArgs.size == args.size) {
        let manager = TypeManager()
        var instantiated: Option<Ty> = None
        if (let Some(d) <- Ty.GetDeclOfTy(Some(value))) {
            if (let Some(c) <- (d as ClassDecl)) { instantiated = Some(manager.GetClassTy(c, args)) }
            else if (let Some(c) <- (d as InterfaceDecl)) { instantiated = Some(manager.GetInterfaceTy(c, args)) }
            else if (let Some(c) <- (d as StructDecl)) { instantiated = Some(manager.GetStructTy(c, args)) }
            else if (let Some(c) <- (d as EnumDecl)) { instantiated = Some(manager.GetEnumTy(c, typeArgs: args)) }
            else { instantiated = d.GetTy() }
        }
        if (let Some(ty) <- instantiated) { if (!ty.HasGeneric()) { return NormalizedType(ty, Array<Ty>()) } }
    }
    return text
}

func RequiredType(ty: Option<Ty>): Ty {
    ty ?? throw Exception("CJO declaration has no semantic type")
}

func TypeName(ty: Option<Ty>): String {
    NormalizedType(RequiredType(ty), Array<Ty>())
}

func SameType(a: Option<Ty>, b: Option<Ty>): Bool {
    let left = RequiredType(a)
    let right = RequiredType(b)
    if (left.HasGeneric() || right.HasGeneric()) {
        if (left.IsGeneric() && right.IsGeneric()) { return true }
        if (left.IsGeneric() != right.IsGeneric()) { return false }
        if (let Some(lf) <- (left as FuncTy)) {
            let rf = (right as FuncTy) ?? return false
            if (lf.isC != rf.isC || lf.paramTys.size != rf.paramTys.size) { return false }
            for (i in 0..lf.paramTys.size) {
                if (!SameType(Some(lf.paramTys[i]), Some(rf.paramTys[i]))) { return false }
            }
            return SameType(Some(lf.retTy), Some(rf.retTy))
        }
        if (left.typeArgs.size != right.typeArgs.size) { return false }
        if (let Some(ld) <- Ty.GetDeclOfTy(Some(left))) {
            let rd = Ty.GetDeclOfTy(Some(right)) ?? return false
            if (ld.astKind != rd.astKind || ld.fullPackageName != rd.fullPackageName ||
                ld.identifier != rd.identifier) {
                return false
            }
        } else {
            if (left.kind != right.kind) { return false }
            if (let Some(lv) <- (left as VArrayTy) && let Some(rv) <- (right as VArrayTy) && lv.size != rv.size) {
                return false
            }
        }
        for (i in 0..left.typeArgs.size) {
            if (!SameType(Some(left.typeArgs[i]), Some(right.typeArgs[i]))) { return false }
        }
        return true
    }
    return TypeName(a) == TypeName(b)
}

func ClassLike(ty: Option<Ty>): Bool {
    if (let Some(value) <- ty) { return value.IsClass() || value.IsInterface() }
    return false
}

func Prefix(d: Decl): String {
    match (d.astKind) {
        case ASTKind.FUNC_DECL => "FUNC"
        case ASTKind.VAR_DECL => "VAR"
        case ASTKind.STRUCT_DECL => "STRUCT"
        case ASTKind.ENUM_DECL => "ENUM"
        case ASTKind.CLASS_DECL => "CLASS"
        case ASTKind.INTERFACE_DECL => "INTERFACE"
        case ASTKind.EXTEND_DECL => "EXTEND"
        case ASTKind.PROP_DECL => "PROP"
        case ASTKind.TYPE_ALIAS_DECL => "TYPE_ALIAS"
        case _ => "DECL"
    }
}

func IsVar(d: Decl): Bool { d.astKind == ASTKind.VAR_DECL }

func IsInstanceVar(d: Decl): Bool { IsVar(d) && !d.TestAttr(Attribute.STATIC) }

func Visible(d: Decl): Bool { d.TestAnyAttr(Attribute.PUBLIC, Attribute.PROTECTED) }

func Frozen(d: Decl): Bool {
    if (let Some(f) <- (d as FuncDecl)) { return f.isFrozen || f.HasAnno(AstAnnotationKind.FROZEN) }
    return d.HasAnno(AstAnnotationKind.FROZEN)
}

func Params(d: Decl): ArrayList<FuncParam> {
    if (let Some(f) <- (d as FuncDecl)) {
        if (let Some(b) <- f.funcBody) {
            if (!b.paramLists.isEmpty()) { return b.paramLists[0].params }
        }
    }
    return ArrayList<FuncParam>()
}

func ReturnType(d: Decl): Option<Ty> {
    if (let Some(ty) <- d.GetTy()) {
        if (let Some(f) <- (ty as FuncTy)) { return Some(f.retTy) }
    }
    throw Exception("CJO function has no function type: " + d.identifier.Val())
}

func Identity(d: Decl): String {
    if (let Some(ext) <- (d as ExtendDecl)) { return "extend:" + TypeName(ext.extendedType.getOrThrow().GetTy()) }
    if (!d.mangledName.isEmpty()) { return d.mangledName }
    if (!d.rawMangleName.isEmpty()) { return d.rawMangleName }
    return BaseMangler().Mangle(d)
}

func Members(d: Decl): ArrayList<Decl> {
    let result = ArrayList<Decl>(d.GetMemberDecls())
    if (let Some(e) <- (d as EnumDecl)) { result.add(all: e.constructors) }
    return result
}

func TopDecls(p: Package): ArrayList<Decl> {
    let result = ArrayList<Decl>()
    for (file in p.files) { result.add(all: file.decls); result.add(all: file.exportedInternalDecls) }
    return result
}

func AccessName(access: AccessLevel): String {
    match (access) {
        case AccessLevel.PUBLIC => "public"
        case AccessLevel.PROTECTED => "protected"
        case AccessLevel.INTERNAL => "internal"
        case _ => "private"
    }
}

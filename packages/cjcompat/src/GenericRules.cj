package cjcompat

import std.collection.*
import cjcj::ast.*

func BoundName(t: Type): String {
    if (let Some(ty) <- t.GetTy()) { return TypeName(Some(ty)) }
    if (let Some(r) <- (t as RefType)) {
        if (r.typeArguments.isEmpty()) { return r.ref.identifier.Val() }
        var text = r.ref.identifier.Val() + "<"
        for (i in 0..r.typeArguments.size) {
            if (i > 0) { text += ", " }
            text += BoundName(r.typeArguments[i])
        }
        return text + ">"
    }
    return TypeName(t.GetTy())
}

func GenericParams(d: Decl): ArrayList<GenericParamDecl> {
    if (let Some(g) <- d.GetGeneric()) { return g.typeParameters }
    return ArrayList<GenericParamDecl>()
}
func Constraints(d: Decl): HashMap<String, ArrayList<Type>> {
    let result = HashMap<String, ArrayList<Type>>()
    if (let Some(g) <- d.GetGeneric()) {
        for (c in g.genericConstraints) {
            if (let Some(t) <- c.refType) {
                let key = TypeName(t.GetTy())
                if (let Some(existing) <- result.get(key)) {
                    existing.add(all: c.upperBounds)
                } else {
                    result[key] = ArrayList<Type>(c.upperBounds)
                }
            }
        }
    }
    return result
}


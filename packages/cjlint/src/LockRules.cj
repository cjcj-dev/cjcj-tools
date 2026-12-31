package cjlint

import cjcj::ast.*
import std.collection.*

func syncMutexType(ty: Ty): Bool {
    if (let Some(declaration) <- Ty.GetDeclPtrOfTy(Some(ty))) {
        return declaration.fullPackageName == "std.sync" &&
            ["Mutex", "ReentrantMutex"].contains(declaration.identifier.Val())
    }
    return false
}

func lockVariable(node: Option<Expr>): Option<VarDecl> {
    if (let Some(expression) <- node) {
        if ((expression as RefExpr).isSome() || (expression as MemberAccess).isSome()) {
            if (let Some(target) <- expression.GetTarget()) { return target as VarDecl }
        }
    }
    return None
}

func referenceLockVariable(variable: VarDecl): Bool {
    if (let Some(ty) <- variable.GetTy()) { return syncMutexType(ty) }
    return false
}

class TryLockRecord {
    let member: MemberAccess
    let variable: VarDecl
    init(member: MemberAccess, variable: VarDecl) { this.member = member; this.variable = variable }
}

private class TryLockCheck {
    let acquired = HashMap<String, TryLockRecord>()
    var depths = HashMap<String, Int64>()

    private func update(member: MemberAccess, acquiring: Bool): Unit {
        let base = member.baseExpr ?? return
        let variable = lockVariable(base) ?? return
        let identity = lockOrderIdentity(base) ?? return
        let depth = depths.get(identity) ?? 0
        if (acquiring && member.field == "lock" && referenceLockVariable(variable)) {
            if (!acquired.contains(identity)) { acquired[identity] = TryLockRecord(member, variable) }
            depths[identity] = depth + 1
        } else if (!acquiring && member.field == "unlock" && depth > 0) {
            depths[identity] = depth - 1
        }
    }

    // Branches share the same entry state. A release must cover every path.
    private func alternatives(branches: ArrayList<Option<Expr>>, acquiring: Bool): Unit {
        if (branches.isEmpty()) { return }
        let entry = depths
        let merged = HashMap<String, Int64>()
        for (branch in branches) {
            depths = entry.clone()
            if (let Some(body) <- branch) { scan(body, acquiring) }
            for ((identity, depth) in depths) {
                if (depth > (merged.get(identity) ?? 0)) { merged[identity] = depth }
            }
        }
        depths = merged
    }

    func scan(root: Node, acquiring: Bool): Unit {
        Walker(root, visitPre: { node: Node =>
            if (let Some(member) <- (node as MemberAccess)) {
                update(member, acquiring)
            } else if (let Some(branch) <- (node as IfExpr)) {
                if (let Some(cond) <- branch.condExpr) { scan(cond, acquiring) }
                let thenBody: Option<Expr> = if (let Some(body) <- branch.thenBody) { Some(body) } else { None }
                alternatives(ArrayList<Option<Expr>>([thenBody, branch.elseBody]), acquiring)
                return VisitAction.SKIP_CHILDREN
            } else if (let Some(choice) <- (node as MatchExpr)) {
                if (let Some(selector) <- choice.selector) { scan(selector, acquiring) }
                let arms = ArrayList<Option<Expr>>()
                for (arm in choice.matchCases) { if (let Some(body) <- arm.exprOrDecls) { arms.add(body) } }
                for (arm in choice.matchCaseOthers) { if (let Some(body) <- arm.exprOrDecls) { arms.add(body) } }
                alternatives(arms, acquiring)
                return VisitAction.SKIP_CHILDREN
            } else if (!acquiring && ((node as WhileExpr).isSome() || (node as ForInExpr).isSome())) {
                // A loop in finally may execute zero times.
                return VisitAction.SKIP_CHILDREN
            }
            return VisitAction.WALK_CHILDREN
        }).Walk()
    }
}

func checkTryLocks(engine: RuleEngine, root: Node): Unit {
    let checked = HashSet<Node>()
    Walker(root, visitPre: { node: Node =>
        if (let Some(attempt) <- (node as TryExpr)) {
            if (!checked.add(attempt)) { return VisitAction.SKIP_CHILDREN }
            let check = TryLockCheck()
            if (let Some(body) <- attempt.tryBlock) { check.scan(body, true) }
            if (let Some(body) <- attempt.finallyBlock) { check.scan(body, false) }
            for ((identity, record) in check.acquired) {
                if ((check.depths.get(identity) ?? 0) == 0) { continue }
                var prefix = ""
                if (let Some(base) <- record.member.baseExpr) {
                    if (let Some(member) <- (base as MemberAccess)) {
                        if (let Some(receiver) <- member.baseExpr) {
                            if (let Some(reference) <- (receiver as RefExpr)) { prefix = reference.ref.identifier.Val() + "." }
                        }
                    }
                }
                let name = record.variable.identifier.Val()
                engine.emit(record.member, "G_CON_02_lock", [prefix + name, name])
            }
            return VisitAction.SKIP_CHILDREN
        }
        return VisitAction.WALK_CHILDREN
    }).Walk()
}

class ThreadSafetyCheck {
    private let active = HashSet<Node>()
    private let completed = HashMap<Node, Bool>()
    private let pending = HashSet<Node>()

    func assignmentSafe(assignment: AssignExpr): Bool {
        if (let Some(left) <- assignment.leftValue) {
            if (let Some(reference) <- (left as RefExpr)) {
                if (let Some(target) <- reference.ref.target) {
                    return !target.TestAttr(Attribute.STATIC) && !target.TestAttr(Attribute.GLOBAL)
                }
                return false
            }
        }
        return true
    }
    func mutexState(call: CallExpr): Int64 {
        if (let Some(base) <- call.baseFunc) {
            if (let Some(member) <- (base as MemberAccess)) {
                if (let Some(receiver) <- member.baseExpr) {
                    if (let Some(ty) <- receiver.GetTy()) {
                        if (syncMutexType(ty)) {
                            if (member.field == "lock") { return 1 }
                            if (member.field == "unlock") { return -1 }
                        }
                    }
                }
            }
        }
        return 0
    }
    func functionSafe(target: Option<Decl>): Bool {
        if (let Some(declaration) <- target) {
            if (let Some(function) <- (declaration as FuncDecl)) {
                if (let Some(body) <- function.funcBody) {
                    if (let Some(block) <- body.body) { return blockSafe(block) }
                }
            }
        }
        return true
    }
    func callSafe(call: CallExpr): Bool {
        if (let Some(base) <- call.baseFunc) {
            if (let Some(reference) <- (base as RefExpr)) {
                if (!functionSafe(reference.ref.target)) { return false }
                for (target in reference.ref.targets) { if (!functionSafe(target)) { return false } }
            }
        }
        return true
    }
    func blockSafe(block: Block): Bool {
        if (let Some(result) <- completed.get(block)) { return result }
        if (pending.contains(block) || !active.add(block)) { return true }
        try {
            let result = scanBlock(block)
            // A nested success can depend on an active caller that later fails.
            // Unprotected failures propagate immediately to every caller.
            if (result) { pending.add(block) } else { completed[block] = false }
            if (active.size == 1 && result) {
                for (visited in pending) { completed[visited] = true }
            }
            return result
        } finally {
            active.remove(block)
            if (active.isEmpty()) { pending.clear() }
        }
    }

    private func scanBlock(block: Block): Bool {
        var locked = false
        for (node in block.body) {
            if (let Some(assignment) <- (node as AssignExpr)) {
                if (!locked && !assignmentSafe(assignment)) { return false }
            } else if (let Some(increment) <- (node as IncOrDecExpr)) {
                if (let Some(desugared) <- increment.desugarExpr) {
                    if (let Some(assignment) <- (desugared as AssignExpr)) {
                        if (!locked && !assignmentSafe(assignment)) { return false }
                    }
                }
            } else if (let Some(call) <- (node as CallExpr)) {
                let state = mutexState(call)
                if (state == 1) { locked = true } else if (state == -1) { locked = false }
                if (!locked && !callSafe(call)) { return false }
            }
        }
        return true
    }
}

func checkThreadSafeOverrides(engine: RuleEngine, root: Node): Unit {
    let check = ThreadSafetyCheck()
    let unsafeMethods = ArrayList<(String, FuncDecl)>()
    let safeNames = HashSet<String>()
    Walker(root, visitPre: { node: Node =>
        if (let Some(function) <- (node as FuncDecl)) {
            if (hasModifier(function, TokenKind.OVERRIDE) || hasModifier(function, TokenKind.REDEF)) {
                if (let Some(body) <- function.funcBody) {
                    if (let Some(block) <- body.body) {
                        if (!check.blockSafe(block)) {
                            if (let Some(owner) <- function.outerDecl) {
                                if (let Some(child) <- (owner as ClassDecl)) {
                                    if (let Some(parent) <- child.GetSuperClassDecl()) { unsafeMethods.add((parent.identifier.Val(), function)) }
                                }
                            }
                        }
                    }
                }
            }
        }
        return VisitAction.WALK_CHILDREN
    }).Walk()
    Walker(root, visitPre: { node: Node =>
        if (let Some(parent) <- (node as ClassDecl)) {
            for ((name, _) in unsafeMethods) {
                if (name != parent.identifier.Val()) { continue }
                for (member in parent.GetMemberDecls()) {
                    if (let Some(function) <- (member as FuncDecl)) {
                        if (check.functionSafe(function)) { safeNames.add(name + "/" + function.identifier.Val()) }
                    }
                }
                break
            }
        }
        return VisitAction.WALK_CHILDREN
    }).Walk()
    for ((name, function) in unsafeMethods) {
        if (safeNames.contains(name + "/" + function.identifier.Val())) {
            engine.emit(function, "G_CON_03_override_func_thread_safe", [function.identifier.Val()])
        }
    }
}

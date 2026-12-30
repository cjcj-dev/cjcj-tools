package cjlint

import cjcj::ast.*
import std.collection.*

// Resolved declaration identity also distinguishes equal spellings in separate
// scopes/files. A member lock additionally belongs to a particular receiver.
func lockOrderIdentity(expression: Expr): Option<String> {
    if (let Some(paren) <- (expression as ParenExpr)) {
        if (let Some(inner) <- paren.expr) { return lockOrderIdentity(inner) }
    }
    if (let Some(reference) <- (expression as RefExpr)) {
        if (reference.isThis || reference.isSuper) {
            if (let Some(owner) <- Ty.GetDeclPtrOfTy(reference.GetTy())) { return Some("this/" + owner.objectId.toString()) }
        }
        if (let Some(target) <- reference.ref.target) { return Some(target.objectId.toString()) }
    } else if (let Some(member) <- (expression as MemberAccess)) {
        if (let Some(target) <- member.GetTarget()) {
            if (let Some(base) <- member.baseExpr) {
                if (let Some(receiver) <- lockOrderIdentity(base)) {
                    return Some(receiver + "." + target.objectId.toString())
                }
            }
        }
    }
    // An unresolved or computed receiver has no reliable static lock identity.
    return None
}

class LockSequence {
    let engine: RuleEngine
    let node: SynchronizedExpr
    let function: String
    let edges = ArrayList<(String, String)>()
    let edgeSet = HashSet<String>()
    init(engine: RuleEngine, node: SynchronizedExpr, function: String) {
        this.engine = engine; this.node = node; this.function = function
    }
    func recordEdge(held: String, acquired: String): Unit {
        if (held == acquired) { return }
        let key = held + "\u{0}" + acquired
        if (edgeSet.add(key)) { edges.add((held, acquired)) }
    }
}

class LockOrderCheck {
    let sequences = ArrayList<LockSequence>()
    func synchronizedBlock(engine: RuleEngine, node: SynchronizedExpr, function: String): Unit {
        for (existing in sequences) {
            if (existing.function == function && existing.engine.path == engine.path &&
                existing.node.begin == node.begin && existing.node.end == node.end) { return }
        }
        let sequence = LockSequence(engine, node, function)
        let held = ArrayList<Option<String>>()
        Walker(node, visitPre: { nested: Node =>
            if (let Some(expression) <- (nested as LambdaExpr)) {
                lambda(engine, expression)
                return VisitAction.SKIP_CHILDREN
            }
            if (let Some(body) <- (nested as FuncBody)) {
                functionBody(engine, body, isNested: true)
                return VisitAction.SKIP_CHILDREN
            }
            if (let Some(syncExpr) <- (nested as SynchronizedExpr)) {
                let identity = if (let Some(mutex) <- syncExpr.mutex) { lockOrderIdentity(mutex) } else { None<String> }
                if (let Some(acquired) <- identity) {
                    for (entry in held) {
                        if (let Some(outer) <- entry) { sequence.recordEdge(outer, acquired) }
                    }
                }
                held.add(identity)
            }
            return VisitAction.WALK_CHILDREN
        }, visitPost: { nested: Node =>
            if (nested is SynchronizedExpr && !held.isEmpty()) {
                held.remove(at: held.size - 1)
            }
            return VisitAction.KEEP_DECISION
        }).Walk()
        if (!sequence.edges.isEmpty()) { sequences.add(sequence) }
    }
    func lambda(engine: RuleEngine, expression: LambdaExpr): Unit {
        if (let Some(body) <- expression.funcBody) {
            if (let Some(block) <- body.body) {
                let name = "lambda_" + expression.objectId.toString()
                Walker(block, visitPre: { node: Node =>
                    if (let Some(nested) <- (node as LambdaExpr)) {
                        lambda(engine, nested); return VisitAction.SKIP_CHILDREN
                    }
                    if (let Some(nestedBody) <- (node as FuncBody)) {
                        functionBody(engine, nestedBody, isNested: true); return VisitAction.SKIP_CHILDREN
                    }
                    if (let Some(syncExpr) <- (node as SynchronizedExpr)) {
                        synchronizedBlock(engine, syncExpr, name); return VisitAction.SKIP_CHILDREN
                    }
                    return VisitAction.WALK_CHILDREN
                }).Walk()
            }
        }
    }
    func functionBody(engine: RuleEngine, body: FuncBody, isNested!: Bool = false): Unit {
        if (let Some(function) <- body.funcDecl) {
            var outer = function.identifier.Val()
            var packageName = function.fullPackageName
            if (let Some(parent) <- body.parentClassLike) { outer = parent.identifier.Val(); packageName = parent.fullPackageName }
            else if (let Some(parent) <- body.parentStruct) { outer = parent.identifier.Val(); packageName = parent.fullPackageName }
            else if (let Some(parent) <- body.parentEnum) { outer = parent.identifier.Val(); packageName = parent.fullPackageName }
            if (!isNested && (outer.isEmpty() || packageName.isEmpty())) { return }
            let name = if (isNested) { "local_" + function.objectId.toString() } else { function.objectId.toString() }
            Walker(body, visitPre: { node: Node =>
                if (let Some(nestedBody) <- (node as FuncBody) && !refEq(nestedBody, body)) {
                    functionBody(engine, nestedBody, isNested: true); return VisitAction.SKIP_CHILDREN
                }
                if (let Some(expression) <- (node as LambdaExpr)) { lambda(engine, expression); return VisitAction.SKIP_CHILDREN }
                if (let Some(syncExpr) <- (node as SynchronizedExpr)) {
                    synchronizedBlock(engine, syncExpr, name); return VisitAction.SKIP_CHILDREN
                }
                return VisitAction.WALK_CHILDREN
            }).Walk()
        }
    }
    func collect(engine: RuleEngine, root: Node): Unit {
        Walker(root, visitPre: { node: Node =>
            if (let Some(body) <- (node as FuncBody)) { functionBody(engine, body); return VisitAction.SKIP_CHILDREN }
            if (let Some(expression) <- (node as LambdaExpr)) { lambda(engine, expression); return VisitAction.SKIP_CHILDREN }
            return VisitAction.WALK_CHILDREN
        }).Walk()
    }
    private func isLaterSequence(a: LockSequence, b: LockSequence): Bool {
        if (a.node.begin.line != b.node.begin.line) { return a.node.begin.line > b.node.begin.line }
        return a.node.begin.column > b.node.begin.column
    }
    private func emitCycle(emitted: HashSet<String>, earlier: LockSequence, later: LockSequence): Unit {
        let key = "${later.engine.path}:${later.node.begin.line}:${later.node.begin.column}:${earlier.engine.path}:${earlier.node.begin.line}"
        if (emitted.contains(key)) { return }
        emitted.add(key)
        later.engine.emit(later.node, "P_01_dead_lock", [earlier.node.begin.line.toString(), earlier.engine.path])
    }
    func finish(): Unit {
        let emitted = HashSet<String>()
        for (i in 0..sequences.size) {
            let first = sequences[i]
            for (j in i + 1..sequences.size) {
                let second = sequences[j]
                if (first.function == second.function) { continue }
                var inverted = false
                for ((a, b) in first.edges) {
                    if (second.edgeSet.contains(b + "\u{0}" + a)) { inverted = true; break }
                }
                if (!inverted) { continue }
                let later = if (first.node.begin.line > second.node.begin.line) { first } else { second }
                let earlier = if (first.node.begin.line > second.node.begin.line) { second } else { first }
                emitCycle(emitted, earlier, later)
            }
        }
        // Detect 3+ lock transitive cycles (e.g. A->B, B->C, C->A) across distinct functions.
        let adj = HashMap<String, ArrayList<(String, LockSequence)>>()
        for (seq in sequences) {
            for ((u, v) in seq.edges) {
                if (!adj.contains(u)) { adj[u] = ArrayList<(String, LockSequence)>() }
                adj[u].add((v, seq))
            }
        }
        for (startSeq in sequences) {
            for ((startLock, nextLock) in startSeq.edges) {
                let queue = ArrayList<(String, ArrayList<LockSequence>)>()
                let initialPath = ArrayList<LockSequence>([startSeq])
                queue.add((nextLock, initialPath))
                let visitedLocks = HashSet<String>([nextLock])
                var head: Int64 = 0
                while (head < queue.size) {
                    let (curr, path) = queue[head]
                    head++
                    if (let Some(outgoing) <- adj.get(curr)) {
                        for ((dest, stepSeq) in outgoing) {
                            var dupFunc = false
                            for (seen in path) {
                                if (seen.function == stepSeq.function) { dupFunc = true; break }
                            }
                            if (dupFunc) { continue }
                            if (dest == startLock) {
                                if (path.size >= 2) {
                                    var earlier = stepSeq
                                    var later = stepSeq
                                    for (member in path) {
                                        if (isLaterSequence(member, later)) { later = member }
                                        if (isLaterSequence(earlier, member)) { earlier = member }
                                    }
                                    emitCycle(emitted, earlier, later)
                                }
                                continue
                            }
                            if (visitedLocks.add(dest)) {
                                let nextPath = path.clone()
                                nextPath.add(stepSeq)
                                queue.add((dest, nextPath))
                            }
                        }
                    }
                }
            }
        }
    }
}

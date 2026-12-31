package cjlint

import cjcj::ast.*
import std.collection.*
import std.convert.*

// Test-quality lint rules modeled on Blood's test_quality.blood:
//   - G.TST.01 (AssertlessTest): @TestCase / @Test function executing no assertion
//     (with transitive interprocedural helper fixpoint check across the package).
//   - G.TST.02 (SleepInTest): sleep(...) inside a test function (flaky timing hazard).
//   - G.TST.03 (ConditionalAssert): assertions only reachable inside conditional
//     branches/loops/catch blocks without an unconditional check.

private struct CheckFlow {
    let fallthrough: Bool
    let returned: Bool
    let jumped: Bool
    init(fallthrough: Bool, returned: Bool, jumped!: Bool = false) {
        this.jumped = jumped
        this.fallthrough = fallthrough
        this.returned = returned
    }
    func mustCheck(): Bool {
        return !fallthrough && !returned && !jumped
    }
    func either(other: CheckFlow): CheckFlow {
        CheckFlow(fallthrough || other.fallthrough, returned || other.returned, jumped: jumped || other.jumped)
    }
    func followedBy(other: CheckFlow): CheckFlow {
        if (!fallthrough) { return this }
        CheckFlow(other.fallthrough, returned || other.returned, jumped: jumped || other.jumped)
    }
    func afterLoop(): CheckFlow {
        // A break or continue bypasses the rest of this iteration, but an
        // assertion after the loop still covers that path.
        CheckFlow(fallthrough || jumped, returned)
    }
}

private let FLOW_CHECKED = CheckFlow(false, false)
private let FLOW_UNCHECKED = CheckFlow(true, false)

private class TestCaseEntry {
    let filePath: String
    let fn: FuncDecl
    let ownerType: String
    let skipped: Bool
    init(filePath: String, fn: FuncDecl, ownerType: String, skipped: Bool) {
        this.filePath = filePath
        this.fn = fn
        this.ownerType = ownerType
        this.skipped = skipped
    }
}

private class HelperEntry {
    let id: Int64
    let fn: FuncDecl
    let name: String
    let ownerType: String
    let enclosingFn: Option<FuncDecl>
    init(id: Int64, fn: FuncDecl, name: String, ownerType: String, enclosingFn: Option<FuncDecl>) {
        this.id = id
        this.fn = fn
        this.name = name
        this.ownerType = ownerType
        this.enclosingFn = enclosingFn
    }
}

private func macroSimpleName(invocation: MacroInvocation, fallback: String): String {
    let full = invocation.macroCallDiagInfo.fullName
    let raw = if (!full.isEmpty()) { full } else { fallback }
    if (let Some(dot) <- raw.lastIndexOf(".")) {
        return raw[dot + 1..]
    }
    return raw
}

private func isAssertionMacroName(name: String): Bool {
    return match (name) {
        case "Assert" | "Expect" | "Fail" | "FailExpect" | "PowerAssert" |
            "AssertThrows" | "ExpectThrows" => true
        case _ => false
    }
}

private func isAssertionCallName(name: String): Bool {
    return match (name) {
        case "assert" | "assertEqual" | "assertNotEqual" | "assertThrows" |
            "assertTrue" | "assertFalse" | "expect" | "expectEqual" |
            "expectNotEqual" | "expectThrows" | "fail" | "failExpect" |
            "powerAssert" => true
        case _ => false
    }
}

private func isSleepQualifier(expr: Expr): Bool {
    if (let Some(ref) <- (expr as RefExpr)) {
        let name = ref.ref.identifier.Val()
        return name == "sync" || name == "Thread" || name == "time" || name == "posix" || name == "LibC"
    }
    if (let Some(ma) <- (expr as MemberAccess)) {
        let field = ma.field.Val()
        return field == "sync" || field == "Thread" || field == "time"
    }
    return false
}

private func argsLookLikeDuration(call: CallExpr): Bool {
    for (arg in call.args) {
        if (let Some(expr) <- arg.expr) {
            if (expr.ToString().contains("Duration")) { return true }
        }
    }
    return false
}

private func isSleepCall(call: CallExpr): Bool {
    if (let Some(base) <- call.baseFunc) {
        if (let Some(ref) <- (base as RefExpr)) {
            return ref.ref.identifier.Val() == "sleep"
        }
        if (let Some(ma) <- (base as MemberAccess)) {
            if (ma.field.Val() == "sleep") {
                if (let Some(recv) <- ma.baseExpr) {
                    if (isSleepQualifier(recv)) { return true }
                }
                return argsLookLikeDuration(call)
            }
        }
    }
    return false
}

private func extractCallTarget(call: CallExpr): Option<(String, String)> {
    // Returns (receiverHint, funcName) where receiverHint is "" for bare call,
    // "this"/"super" for member call on self, or identifier for Type.method().
    if (let Some(base) <- call.baseFunc) {
        if (let Some(ref) <- (base as RefExpr)) {
            return Some(("", ref.ref.identifier.Val()))
        }
        if (let Some(ma) <- (base as MemberAccess)) {
            let field = ma.field.Val()
            if (let Some(recv) <- ma.baseExpr) {
                if (let Some(ref) <- (recv as RefExpr)) {
                    let rname = ref.ref.identifier.Val()
                    if (rname == "this" || rname == "super") {
                        return Some(("this", field))
                    }
                    return Some((rname, field))
                }
            }
            return Some(("*", field))
        }
    }
    return None
}

private func peelParens(expr: Expr): Expr {
    var cur = expr
    while (let Some(p) <- (cur as ParenExpr)) {
        if (let Some(inner) <- p.expr) { cur = inner } else { break }
    }
    return cur
}

private func evalConstInt(expr: Expr): Option<Int64> {
    let cur = peelParens(expr)
    if (let Some(lit) <- (cur as LitConstExpr)) {
        if (lit.kind == LitConstKind.INTEGER) {
            let cleaned = lit.rawString.replace("_", "")
            // Strip optional integer type suffix (i8/i16/i32/i64/u8/u16/u32/u64)
            var end = cleaned.size
            if (let Some(pos) <- cleaned.indexOf("i")) { end = pos }
            else if (let Some(pos) <- cleaned.indexOf("u")) { end = pos }
            let digits = cleaned[..end]
            try { return Some(Int64.parse(digits)) } catch (_: Exception) { return None }
        }
        return None
    }
    if (let Some(un) <- (cur as UnaryExpr)) {
        if (un.op == TokenKind.SUB) {
            if (let Some(inner) <- un.expr) {
                if (let Some(v) <- evalConstInt(inner)) { return Some(-v) }
            }
        }
    }
    return None
}

private func forInGuaranteedNonEmpty(expr: ForInExpr): Bool {
    if (expr.patternGuard.isSome()) { return false }
    if (let Some(src) <- expr.inExpression) {
        let cur = peelParens(src)
        if (let Some(arr) <- (cur as ArrayLit)) {
            return !arr.children.isEmpty()
        }
        if (let Some(rng) <- (cur as RangeExpr)) {
            if (rng.stepExpr.isSome()) { return false }
            if ((let Some(s) <- rng.startExpr) && (let Some(e) <- rng.stopExpr)) {
                if ((let Some(lo) <- evalConstInt(s)) && (let Some(hi) <- evalConstInt(e))) {
                    return if (rng.isClosed) { lo <= hi } else { lo < hi }
                }
            }
        }
    }
    return false
}

private func isAssertionMacro(node: Node): Bool {
    if (let Some(me) <- (node as MacroExpandExpr)) {
        return isAssertionMacroName(macroSimpleName(me.invocation, me.identifier.Val()))
    }
    if (let Some(md) <- (node as MacroExpandDecl)) {
        return isAssertionMacroName(macroSimpleName(md.invocation, md.identifier.Val()))
    }
    return false
}

private class TestQualityAnalyzer {
    let helpers = ArrayList<HelperEntry>()
    let byScopeAndName = HashMap<String, ArrayList<Int64>>()
    let byBareName = HashMap<String, ArrayList<Int64>>()
    let localByFn = HashMap<Node, HashMap<String, ArrayList<Int64>>>()
    let tests = ArrayList<TestCaseEntry>()
    let seenTestFns = HashSet<Node>()
    let helperByFn = HashMap<Node, HelperEntry>()
    var helperAny = Array<Bool>()
    var helperMust = Array<Bool>()

    private func addScopedHelper(scopeKey: String, id: Int64): Unit {
        if (let Some(list) <- byScopeAndName.get(scopeKey)) {
            list.add(id)
        } else {
            let list = ArrayList<Int64>()
            list.add(id)
            byScopeAndName[scopeKey] = list
        }
    }

    private func addBareHelper(name: String, id: Int64): Unit {
        if (let Some(list) <- byBareName.get(name)) {
            list.add(id)
        } else {
            let list = ArrayList<Int64>()
            list.add(id)
            byBareName[name] = list
        }
    }

    private func addLocalHelper(enclosing: FuncDecl, name: String, id: Int64): Unit {
        let table = if (let Some(existing) <- localByFn.get(enclosing)) {
            existing
        } else {
            let created = HashMap<String, ArrayList<Int64>>()
            localByFn[enclosing] = created
            created
        }
        if (let Some(list) <- table.get(name)) {
            list.add(id)
        } else {
            let list = ArrayList<Int64>()
            list.add(id)
            table[name] = list
        }
    }

    private func registerHelper(fn: FuncDecl, ownerType: String, enclosingFn: Option<FuncDecl>): Unit {
        if (helperByFn.contains(fn)) { return }
        let id = helpers.size
        let name = fn.identifier.Val()
        let helper = HelperEntry(id, fn, name, ownerType, enclosingFn)
        helpers.add(helper)
        helperByFn[fn] = helper
        if (let Some(parent) <- enclosingFn) {
            addLocalHelper(parent, name, id)
        } else {
            addScopedHelper("${ownerType}::${name}", id)
            addBareHelper(name, id)
        }
        // Register local helper functions declared inside this function's body.
        if (let Some(body) <- fn.funcBody) {
            if (let Some(block) <- body.body) {
                collectLocalFuncs(block, ownerType, fn)
            }
        }
    }

    private func collectLocalFuncs(node: Node, ownerType: String, enclosingFn: FuncDecl): Unit {
        Walker(node, visitPre: { cur: Node =>
            if (let Some(localFn) <- (cur as FuncDecl)) {
                registerHelper(localFn, ownerType, Some(enclosingFn))
                return VisitAction.SKIP_CHILDREN
            }
            if ((cur as ClassDecl).isSome() || (cur as StructDecl).isSome()) {
                return VisitAction.SKIP_CHILDREN
            }
            return VisitAction.WALK_CHILDREN
        }).Walk()
    }

    private func collectDecl(filePath: String, decl: Decl, ownerType: String): Unit {
        if (let Some(macroDecl) <- (decl as MacroExpandDecl)) {
            var isTestCase = false
            var isTopLevelTest = false
            var isSkipped = false
            var cur: Decl = macroDecl
            while (let Some(md) <- (cur as MacroExpandDecl)) {
                let mname = macroSimpleName(md.invocation, md.identifier.Val())
                if (mname == "TestCase") { isTestCase = true }
                else if (mname == "Test") { isTopLevelTest = true }
                else if (mname == "Skip") { isSkipped = true }
                if (let Some(inner) <- md.invocation.decl) {
                    cur = inner
                } else {
                    return
                }
            }
            if (let Some(fn) <- (cur as FuncDecl)) {
                if ((isTestCase || isTopLevelTest) && !seenTestFns.contains(fn)) {
                    seenTestFns.add(fn)
                    tests.add(TestCaseEntry(filePath, fn, ownerType, isSkipped))
                }
                registerHelper(fn, ownerType, None)
                return
            }
            collectDecl(filePath, cur, ownerType)
            return
        }
        if (let Some(cls) <- (decl as ClassDecl)) {
            let typeName = cls.identifier.Val()
            if (let Some(body) <- cls.body) {
                for (member in body.decls) { collectDecl(filePath, member, typeName) }
            }
            return
        }
        if (let Some(st) <- (decl as StructDecl)) {
            let typeName = st.identifier.Val()
            if (let Some(body) <- st.body) {
                for (member in body.decls) { collectDecl(filePath, member, typeName) }
            }
            return
        }
        if (let Some(ext) <- (decl as ExtendDecl)) {
            let typeName = if (let Some(ty) <- ext.extendedType) { ty.ToString() } else { "" }
            for (member in ext.members) { collectDecl(filePath, member, typeName) }
            return
        }
        if (let Some(fn) <- (decl as FuncDecl)) {
            registerHelper(fn, ownerType, None)
        }
    }

    func collectFile(file: File): Unit {
        for (decl in file.decls) {
            collectDecl(file.filePath, decl, "")
        }
    }

    private func matchingArity(ids: ArrayList<Int64>, arity: Int64): ArrayList<Int64> {
        let out = ArrayList<Int64>()
        for (id in ids) {
            if (let Some(body) <- helpers[id].fn.funcBody) {
                if (!body.paramLists.isEmpty()) {
                    let list = body.paramLists[0]
                    var required = 0
                    for (param in list.params where param.assignment.isNone()) { required++ }
                    if (arity < required || (arity > list.params.size && list.variadicArgIndex == 0)) { continue }
                }
            }
            out.add(id)
        }
        return out
    }

    private func resolveCalleeIds(call: CallExpr, ownerType: String, currentFn: Option<FuncDecl>): ArrayList<Int64> {
        let empty = ArrayList<Int64>()
        let (recv, name) = extractCallTarget(call) ?? return empty
        if (recv.isEmpty()) {
            var scope = currentFn
            while (let Some(fn) <- scope) {
                if (let Some(locals) <- localByFn.get(fn)) {
                    if (let Some(ids) <- locals.get(name)) { return matchingArity(ids, call.args.size) }
                }
                scope = helperByFn[fn].enclosingFn
            }
        }
        let owner = if (recv.isEmpty() || recv == "this") { ownerType } else { recv }
        if (!owner.isEmpty() && owner != "*") {
            if (let Some(ids) <- byScopeAndName.get("${owner}::${name}")) {
                return matchingArity(ids, call.args.size)
            }
        }
        if (recv == "this") { return empty }
        // A named instance receiver may not identify its type in the parsed AST.
        let candidates = if (recv.isEmpty()) { byScopeAndName.get("::${name}") } else { byBareName.get(name) }
        return matchingArity(candidates ?? return empty, call.args.size)
    }

    private func callChecks(call: CallExpr, ownerType: String, currentFn: Option<FuncDecl>, must!: Bool): Bool {
        let ids = resolveCalleeIds(call, ownerType, currentFn)
        // Only use the library naming convention if no matching helper shadows it.
        if (ids.isEmpty()) {
            let (_, name) = extractCallTarget(call) ?? return false
            return isAssertionCallName(name)
        }
        for (id in ids) {
            if (must && !helperMust[id]) { return false }
            if (!must && helperAny[id]) { return true }
        }
        return must
    }

    private func nodeHasAnyCheck(root: Node, ownerType: String, currentFn: Option<FuncDecl>): Bool {
        let found = Array<Bool>(1, repeat: false)
        Walker(root, visitPre: { node: Node =>
            if (found[0]) { return VisitAction.STOP_NOW }
            // Do not credit an uncalled local function declaration inside the body.
            if ((node as FuncDecl).isSome() || (node as LambdaExpr).isSome()) {
                return VisitAction.SKIP_CHILDREN
            }
            if (isAssertionMacro(node)) {
                found[0] = true
                return VisitAction.STOP_NOW
            }
            if (let Some(call) <- (node as CallExpr)) {
                if (callChecks(call, ownerType, currentFn, must: false)) {
                    found[0] = true
                    return VisitAction.STOP_NOW
                }
            }
            return VisitAction.WALK_CHILDREN
        }).Walk()
        return found[0]
    }

    private func evalSeq(nodes: ArrayList<Node>, ownerType: String, currentFn: Option<FuncDecl>): CheckFlow {
        var flow = FLOW_UNCHECKED
        for (item in nodes) {
            if (!flow.fallthrough) { break }
            flow = flow.followedBy(evalFlow(item, ownerType, currentFn))
        }
        return flow
    }

    private func evalFlow(node: Node, ownerType: String, currentFn: Option<FuncDecl>): CheckFlow {
        // Uncalled nested function or lambda literal does not execute its body directly.
        if ((node as FuncDecl).isSome() || (node as LambdaExpr).isSome()) {
            return FLOW_UNCHECKED
        }
        if (isAssertionMacro(node)) {
            return FLOW_CHECKED
        }
        if (let Some(call) <- (node as CallExpr)) {
            // Arguments evaluate before the call itself.
            var flow = FLOW_UNCHECKED
            for (arg in call.args) {
                if (!flow.fallthrough) { return flow }
                flow = flow.followedBy(evalFlow(arg, ownerType, currentFn))
            }
            if (let Some(base) <- call.baseFunc) {
                flow = flow.followedBy(evalFlow(base, ownerType, currentFn))
            }
            if (callChecks(call, ownerType, currentFn, must: true)) { return flow.followedBy(FLOW_CHECKED) }
            return flow
        }
        if (let Some(block) <- (node as Block)) {
            return evalSeq(block.body, ownerType, currentFn)
        }
        if (let Some(ret) <- (node as ReturnExpr)) {
            if (let Some(expr) <- ret.expr) {
                let r = evalFlow(expr, ownerType, currentFn)
                if (!r.fallthrough) { return r }
            }
            return CheckFlow(false, true)
        }
        if (let Some(thr) <- (node as ThrowExpr)) {
            if (let Some(expr) <- thr.expr) {
                let r = evalFlow(expr, ownerType, currentFn)
                if (!r.fallthrough) { return r }
            }
            // An uncaught throw fails the test rather than silently passing.
            return FLOW_CHECKED
        }
        if ((node as JumpExpr).isSome()) {
            return CheckFlow(false, false, jumped: true)
        }
        if (let Some(ifExpr) <- (node as IfExpr)) {
            var condition = FLOW_UNCHECKED
            if (let Some(cond) <- ifExpr.condExpr) {
                let c = evalFlow(cond, ownerType, currentFn)
                if (!c.fallthrough) { return c }
                condition = c
            }
            let thenRes = if (let Some(tb) <- ifExpr.thenBody) {
                evalFlow(tb, ownerType, currentFn)
            } else {
                FLOW_UNCHECKED
            }
            let elseRes = if (let Some(eb) <- ifExpr.elseBody) {
                evalFlow(eb, ownerType, currentFn)
            } else {
                FLOW_UNCHECKED
            }
            return condition.followedBy(thenRes.either(elseRes))
        }
        if (let Some(matchExpr) <- (node as MatchExpr)) {
            var selector = FLOW_UNCHECKED
            if (let Some(sel) <- matchExpr.selector) {
                let s = evalFlow(sel, ownerType, currentFn)
                if (!s.fallthrough) { return s }
                selector = s
            }
            if (matchExpr.matchCases.isEmpty() && matchExpr.matchCaseOthers.isEmpty()) {
                return selector
            }
            var arms = FLOW_CHECKED
            var hasCatchAll = false
            for (mc in matchExpr.matchCases) {
                if (mc.patternGuard.isNone()) {
                    for (pat in mc.patterns) {
                        if ((pat as WildcardPattern).isSome() || (pat as VarPattern).isSome()) {
                            hasCatchAll = true
                        }
                    }
                }
                let armRes = if (let Some(block) <- mc.exprOrDecls) {
                    evalFlow(block, ownerType, currentFn)
                } else {
                    FLOW_UNCHECKED
                }
                arms = arms.either(armRes)
            }
            for (mco in matchExpr.matchCaseOthers) {
                if (let Some(cond) <- mco.matchExpr) {
                    if ((cond as WildcardExpr).isSome()) { hasCatchAll = true }
                } else {
                    hasCatchAll = true
                }
                let armRes = if (let Some(block) <- mco.exprOrDecls) {
                    evalFlow(block, ownerType, currentFn)
                } else {
                    FLOW_UNCHECKED
                }
                arms = arms.either(armRes)
            }
            // Selectorless match without a wildcard branch can fall through unmatched.
            if (matchExpr.selector.isNone() && !hasCatchAll) {
                arms = arms.either(FLOW_UNCHECKED)
            }
            return selector.followedBy(arms)
        }
        if (let Some(whileExpr) <- (node as WhileExpr)) {
            var condition = FLOW_UNCHECKED
            if (let Some(cond) <- whileExpr.condExpr) {
                let c = evalFlow(cond, ownerType, currentFn)
                if (!c.fallthrough) { return c }
                condition = c
            }
            var bodyRet = false
            if (let Some(body) <- whileExpr.body) {
                bodyRet = evalFlow(body, ownerType, currentFn).returned
            }
            return condition.followedBy(CheckFlow(true, bodyRet))
        }
        if (let Some(doWhile) <- (node as DoWhileExpr)) {
            var flow = FLOW_UNCHECKED
            if (let Some(body) <- doWhile.body) { flow = evalFlow(body, ownerType, currentFn) }
            if (let Some(cond) <- doWhile.condExpr) {
                flow = flow.followedBy(evalFlow(cond, ownerType, currentFn))
            }
            return flow.afterLoop()
        }
        if (let Some(forExpr) <- (node as ForInExpr)) {
            var source = FLOW_UNCHECKED
            if (let Some(src) <- forExpr.inExpression) { source = evalFlow(src, ownerType, currentFn) }
            if (let Some(body) <- forExpr.body) {
                let loop = evalFlow(body, ownerType, currentFn).afterLoop()
                return source.followedBy(if (forInGuaranteedNonEmpty(forExpr)) { loop } else { loop.either(FLOW_UNCHECKED) })
            }
            return source
        }
        if (let Some(tryExpr) <- (node as TryExpr)) {
            // A finally block always executes on every exit path.
            if (let Some(fin) <- tryExpr.finallyBlock) {
                let f = evalFlow(fin, ownerType, currentFn)
                if (f.mustCheck()) { return FLOW_CHECKED }
            }
            let tryRes = if (let Some(tb) <- tryExpr.tryBlock) {
                evalFlow(tb, ownerType, currentFn)
            } else {
                FLOW_UNCHECKED
            }
            var flow = tryRes
            for (cb in tryExpr.catchBlocks) { flow = flow.either(evalFlow(cb, ownerType, currentFn)) }
            return flow
        }
        if (let Some(bin) <- (node as BinaryExpr)) {
            if (bin.op == TokenKind.AND || bin.op == TokenKind.OR || bin.op == TokenKind.COALESCING) {
                var flow = FLOW_UNCHECKED
                if (let Some(lhs) <- bin.leftExpr) { flow = evalFlow(lhs, ownerType, currentFn) }
                if (let Some(rhs) <- bin.rightExpr) {
                    flow = flow.followedBy(FLOW_UNCHECKED.either(evalFlow(rhs, ownerType, currentFn)))
                }
                return flow
            }
        }
        if ((node as SpawnExpr).isSome()) {
            // Spawn runs asynchronously; do not treat its body as guaranteed before test return.
            return FLOW_UNCHECKED
        }
        return evalSeq(node.Children(), ownerType, currentFn)
    }

    private func computeHelperFixpoints(): Unit {
        let n = helpers.size
        helperAny = Array<Bool>(n, repeat: false)
        helperMust = Array<Bool>(n, repeat: false)
        if (n == 0) { return }
        // Least fixpoint: monotonic iteration terminates in at most n rounds.
        var changed = true
        var iter: Int64 = 0
        while (changed && iter <= n) {
            changed = false
            iter++
            for (i in 0..n) {
                let h = helpers[i]
                if (let Some(body) <- h.fn.funcBody) {
                    if (let Some(block) <- body.body) {
                        if (!helperAny[i] && nodeHasAnyCheck(block, h.ownerType, Some(h.fn))) {
                            helperAny[i] = true
                            changed = true
                        }
                        if (!helperMust[i] && evalFlow(block, h.ownerType, Some(h.fn)).mustCheck()) {
                            helperMust[i] = true
                            changed = true
                        }
                    }
                }
            }
        }
    }

    private func checkSleepCalls(entry: TestCaseEntry, fn: FuncDecl, block: Block, findings: ArrayList<Finding>,
        visited: HashSet<Node>): Unit {
        if (!visited.add(fn)) { return }
        let testName = entry.fn.identifier.Val()
        Walker(block, visitPre: { node: Node =>
            if ((node as FuncDecl).isSome()) { return VisitAction.SKIP_CHILDREN }
            if (let Some(call) <- (node as CallExpr)) {
                for (id in resolveCalleeIds(call, entry.ownerType, Some(fn))) {
                    let local = helpers[id]
                    if (local.enclosingFn.isSome()) {
                        if (let Some(Some(body)) <- local.fn.funcBody?.body) {
                            checkSleepCalls(entry, local.fn, body, findings, visited)
                        }
                    }
                }
                if (isSleepCall(call)) {
                    findings.add(Finding(entry.filePath, call.begin, call.end,
                        "G_TST_02_sleep_in_test", [testName]))
                }
            } else if (let Some(me) <- (node as MacroExpandExpr)) {
                let tokens = me.invocation.args
                var i: Int64 = 0
                while (i + 1 < tokens.size) {
                    if (tokens[i].kind == TokenKind.IDENTIFIER && tokens[i].Value() == "sleep" &&
                        tokens[i + 1].kind == TokenKind.LPAREN) {
                        findings.add(Finding(entry.filePath, tokens[i].Begin(), tokens[i].End(),
                            "G_TST_02_sleep_in_test", [testName]))
                    }
                    i++
                }
            }
            return VisitAction.WALK_CHILDREN
        }).Walk()
    }

    func analyze(selected: HashSet<String>, findings: ArrayList<Finding>): Unit {
        if (tests.isEmpty()) { return }
        let checkAssertless = selected.contains("G.TST.01")
        let checkSleep = selected.contains("G.TST.02")
        let checkConditional = selected.contains("G.TST.03")
        if (!checkAssertless && !checkSleep && !checkConditional) { return }

        if (checkAssertless || checkConditional) {
            computeHelperFixpoints()
        }

        for (entry in tests) {
            if (let Some(body) <- entry.fn.funcBody) {
                if (let Some(block) <- body.body) {
                    if (checkSleep) {
                        checkSleepCalls(entry, entry.fn, block, findings, HashSet<Node>())
                    }
                    if (!entry.skipped && (checkAssertless || checkConditional)) {
                        let hasAny = nodeHasAnyCheck(block, entry.ownerType, Some(entry.fn))
                        if (!hasAny) {
                            if (checkAssertless) {
                                findings.add(Finding(entry.filePath, entry.fn.identifier.Begin(),
                                    entry.fn.identifier.End(), "G_TST_01_assertless_test",
                                    [entry.fn.identifier.Val()]))
                            }
                        } else if (checkConditional) {
                            let flow = evalFlow(block, entry.ownerType, Some(entry.fn))
                            if (!flow.mustCheck()) {
                                findings.add(Finding(entry.filePath, entry.fn.identifier.Begin(),
                                    entry.fn.identifier.End(), "G_TST_03_conditional_assert",
                                    [entry.fn.identifier.Val()]))
                            }
                        }
                    }
                }
            }
        }
    }
}

func checkTestQualityPackage(selected: HashSet<String>, findings: ArrayList<Finding>, pkg: Package): Unit {
    if (!selected.contains("G.TST.01") && !selected.contains("G.TST.02") && !selected.contains("G.TST.03")) {
        return
    }
    let analyzer = TestQualityAnalyzer()
    for (file in pkg.files) {
        analyzer.collectFile(file)
    }
    analyzer.analyze(selected, findings)
}

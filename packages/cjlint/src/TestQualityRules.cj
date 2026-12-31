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
    init(fallthrough: Bool, returned: Bool) {
        this.fallthrough = fallthrough
        this.returned = returned
    }
    func mustCheck(): Bool {
        return !fallthrough && !returned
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

private func isDirectCheckNode(node: Node): Bool {
    if (let Some(me) <- (node as MacroExpandExpr)) {
        return isAssertionMacroName(macroSimpleName(me.invocation, me.identifier.Val()))
    }
    if (let Some(md) <- (node as MacroExpandDecl)) {
        return isAssertionMacroName(macroSimpleName(md.invocation, md.identifier.Val()))
    }
    if (let Some(call) <- (node as CallExpr)) {
        if (let Some((_, name)) <- extractCallTarget(call)) {
            return isAssertionCallName(name)
        }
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
    let seenHelperFns = HashSet<Node>()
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
        if (seenHelperFns.contains(fn)) { return }
        seenHelperFns.add(fn)
        let id = helpers.size
        let name = fn.identifier.Val()
        helpers.add(HelperEntry(id, fn, name, ownerType, enclosingFn))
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

    private func resolveCalleeIds(call: CallExpr, ownerType: String, currentFn: Option<FuncDecl>): ArrayList<Int64> {
        let out = ArrayList<Int64>()
        if (let Some((recv, name)) <- extractCallTarget(call)) {
            if (recv.isEmpty()) {
                if (let Some(fn) <- currentFn) {
                    if (let Some(locals) <- localByFn.get(fn)) {
                        if (let Some(ids) <- locals.get(name)) { out.add(all: ids); return out }
                    }
                }
                if (!ownerType.isEmpty()) {
                    if (let Some(ids) <- byScopeAndName.get("${ownerType}::${name}")) {
                        out.add(all: ids)
                        return out
                    }
                }
                if (let Some(ids) <- byScopeAndName.get("::${name}")) {
                    out.add(all: ids)
                    return out
                }
                return out
            }
            if (recv == "this") {
                if (!ownerType.isEmpty()) {
                    if (let Some(ids) <- byScopeAndName.get("${ownerType}::${name}")) {
                        out.add(all: ids)
                    }
                }
                return out
            }
            if (recv != "*") {
                if (let Some(ids) <- byScopeAndName.get("${recv}::${name}")) {
                    out.add(all: ids)
                    return out
                }
            }
            // Fallback for helper method invoked on an instance variable (e.g. helper.assertValid(...))
            if (let Some(ids) <- byBareName.get(name)) {
                out.add(all: ids)
            }
        }
        return out
    }

    private func callHasAnyCheck(call: CallExpr, ownerType: String, currentFn: Option<FuncDecl>): Bool {
        if (isDirectCheckNode(call)) { return true }
        for (id in resolveCalleeIds(call, ownerType, currentFn)) {
            if (helperAny[id]) { return true }
        }
        return false
    }

    private func callMustCheck(call: CallExpr, ownerType: String, currentFn: Option<FuncDecl>): Bool {
        if (isDirectCheckNode(call)) { return true }
        let ids = resolveCalleeIds(call, ownerType, currentFn)
        if (ids.isEmpty()) { return false }
        for (id in ids) {
            if (!helperMust[id]) { return false }
        }
        return true
    }

    private func nodeHasAnyCheck(root: Node, ownerType: String, currentFn: Option<FuncDecl>): Bool {
        let found = Array<Bool>(1, repeat: false)
        Walker(root, visitPre: { node: Node =>
            if (found[0]) { return VisitAction.STOP_NOW }
            // Do not credit an uncalled local function declaration inside the body.
            if ((node as FuncDecl).isSome()) { return VisitAction.SKIP_CHILDREN }
            if (isDirectCheckNode(node)) {
                found[0] = true
                return VisitAction.STOP_NOW
            }
            if (let Some(call) <- (node as CallExpr)) {
                if (callHasAnyCheck(call, ownerType, currentFn)) {
                    found[0] = true
                    return VisitAction.STOP_NOW
                }
            }
            return VisitAction.WALK_CHILDREN
        }).Walk()
        return found[0]
    }

    private func evalSeq(nodes: ArrayList<Node>, ownerType: String, currentFn: Option<FuncDecl>): CheckFlow {
        var fallthrough = true
        var returned = false
        for (item in nodes) {
            if (!fallthrough) { break }
            let res = evalFlow(item, ownerType, currentFn)
            returned = returned || res.returned
            fallthrough = res.fallthrough
        }
        return CheckFlow(fallthrough, returned)
    }

    private func evalFlow(node: Node, ownerType: String, currentFn: Option<FuncDecl>): CheckFlow {
        // Uncalled nested function or lambda literal does not execute its body directly.
        if ((node as FuncDecl).isSome() || (node as LambdaExpr).isSome()) {
            return FLOW_UNCHECKED
        }
        if (isDirectCheckNode(node)) {
            return FLOW_CHECKED
        }
        if (let Some(call) <- (node as CallExpr)) {
            // Arguments evaluate before the call itself.
            var argFallthrough = true
            var argReturned = false
            for (arg in call.args) {
                if (!argFallthrough) { break }
                let r = evalFlow(arg, ownerType, currentFn)
                argReturned = argReturned || r.returned
                argFallthrough = r.fallthrough
            }
            if (!argFallthrough) { return CheckFlow(false, argReturned) }
            if (let Some(base) <- call.baseFunc) {
                let b = evalFlow(base, ownerType, currentFn)
                argReturned = argReturned || b.returned
                if (!b.fallthrough) { return CheckFlow(false, argReturned) }
            }
            if (callMustCheck(call, ownerType, currentFn)) {
                return CheckFlow(false, argReturned)
            }
            return CheckFlow(true, argReturned)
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
            // break / continue exits the current loop iteration without asserting.
            return FLOW_UNCHECKED
        }
        if (let Some(ifExpr) <- (node as IfExpr)) {
            var condRet = false
            if (let Some(cond) <- ifExpr.condExpr) {
                let c = evalFlow(cond, ownerType, currentFn)
                if (!c.fallthrough) { return c }
                condRet = c.returned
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
            return CheckFlow(thenRes.fallthrough || elseRes.fallthrough,
                condRet || thenRes.returned || elseRes.returned)
        }
        if (let Some(matchExpr) <- (node as MatchExpr)) {
            var selRet = false
            if (let Some(sel) <- matchExpr.selector) {
                let s = evalFlow(sel, ownerType, currentFn)
                if (!s.fallthrough) { return s }
                selRet = s.returned
            }
            if (matchExpr.matchCases.isEmpty() && matchExpr.matchCaseOthers.isEmpty()) {
                return CheckFlow(true, selRet)
            }
            var anyFallthrough = false
            var anyReturned = selRet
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
                anyFallthrough = anyFallthrough || armRes.fallthrough
                anyReturned = anyReturned || armRes.returned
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
                anyFallthrough = anyFallthrough || armRes.fallthrough
                anyReturned = anyReturned || armRes.returned
            }
            // Selectorless match without a wildcard branch can fall through unmatched.
            if (matchExpr.selector.isNone() && !hasCatchAll) {
                anyFallthrough = true
            }
            return CheckFlow(anyFallthrough, anyReturned)
        }
        if (let Some(whileExpr) <- (node as WhileExpr)) {
            var condRet = false
            if (let Some(cond) <- whileExpr.condExpr) {
                let c = evalFlow(cond, ownerType, currentFn)
                if (!c.fallthrough) { return c }
                condRet = c.returned
            }
            var bodyRet = false
            if (let Some(body) <- whileExpr.body) {
                bodyRet = evalFlow(body, ownerType, currentFn).returned
            }
            return CheckFlow(true, condRet || bodyRet)
        }
        if (let Some(doWhile) <- (node as DoWhileExpr)) {
            var bodyRet = false
            if (let Some(body) <- doWhile.body) {
                let b = evalFlow(body, ownerType, currentFn)
                if (!b.fallthrough) { return b }
                bodyRet = b.returned
            }
            if (let Some(cond) <- doWhile.condExpr) {
                let c = evalFlow(cond, ownerType, currentFn)
                return CheckFlow(c.fallthrough, bodyRet || c.returned)
            }
            return CheckFlow(true, bodyRet)
        }
        if (let Some(forExpr) <- (node as ForInExpr)) {
            var srcRet = false
            if (let Some(src) <- forExpr.inExpression) {
                let s = evalFlow(src, ownerType, currentFn)
                if (!s.fallthrough) { return s }
                srcRet = s.returned
            }
            if (forInGuaranteedNonEmpty(forExpr)) {
                if (let Some(body) <- forExpr.body) {
                    let b = evalFlow(body, ownerType, currentFn)
                    return CheckFlow(b.fallthrough, srcRet || b.returned)
                }
            } else if (let Some(body) <- forExpr.body) {
                let b = evalFlow(body, ownerType, currentFn)
                return CheckFlow(true, srcRet || b.returned)
            }
            return CheckFlow(true, srcRet)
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
            if (tryExpr.catchBlocks.isEmpty()) {
                return tryRes
            }
            var anyFallthrough = tryRes.fallthrough
            var anyReturned = tryRes.returned
            for (cb in tryExpr.catchBlocks) {
                let c = evalFlow(cb, ownerType, currentFn)
                anyFallthrough = anyFallthrough || c.fallthrough
                anyReturned = anyReturned || c.returned
            }
            return CheckFlow(anyFallthrough, anyReturned)
        }
        if (let Some(bin) <- (node as BinaryExpr)) {
            if (bin.op == TokenKind.AND || bin.op == TokenKind.OR || bin.op == TokenKind.COALESCING) {
                var lhsRet = false
                if (let Some(lhs) <- bin.leftExpr) {
                    let l = evalFlow(lhs, ownerType, currentFn)
                    if (!l.fallthrough) { return l }
                    lhsRet = l.returned
                }
                var rhsRet = false
                if (let Some(rhs) <- bin.rightExpr) {
                    rhsRet = evalFlow(rhs, ownerType, currentFn).returned
                }
                return CheckFlow(true, lhsRet || rhsRet)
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

    private func checkSleepCalls(entry: TestCaseEntry, block: Block, findings: ArrayList<Finding>): Unit {
        let testName = entry.fn.identifier.Val()
        Walker(block, visitPre: { node: Node =>
            if (let Some(call) <- (node as CallExpr)) {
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
                        checkSleepCalls(entry, block, findings)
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

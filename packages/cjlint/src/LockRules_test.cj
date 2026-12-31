package cjlint

import cjcj::ast.*
import cjcj::basic.{Position, SourceManager}
import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*

private func lockBlock(nodes: Array<Node>): Block {
    let block = Block()
    block.body.add(all: nodes)
    return block
}

private class LockFixture {
    let mutex = VarDecl()
    let findings = ArrayList<Finding>()

    init() {
        let decl = ClassDecl()
        decl.identifier = SrcIdentifier("ReentrantMutex")
        decl.fullPackageName = "std.sync"
        mutex.identifier = SrcIdentifier("mu")
        mutex.SetTy(ClassTy("ReentrantMutex", decl, []))
    }

    func operation(name: String): CallExpr {
        let receiver = RefExpr()
        receiver.SetTarget(mutex)
        receiver.SetTy(mutex.GetTy().getOrThrow())
        let access = MemberAccess()
        access.baseExpr = receiver
        access.field = SrcIdentifier(name)
        let call = CallExpr()
        call.baseFunc = access
        return call
    }

    func attempt(column: Int64, body: Array<Node>, cleanup: Array<Node>): TryExpr {
        let node = TryExpr()
        node.begin = Position(1, 7, column)
        node.tryBlock = lockBlock(body)
        node.finallyBlock = lockBlock(cleanup)
        return node
    }

    func check(attempts: Array<TryExpr>): Int64 {
        let engine = RuleEngine(HashSet<String>(), findings, "test.cj", SourceManager(), fileID: 1)
        let root = lockBlock([mutex])
        for (node in attempts) { root.body.add(node) }
        checkTryLocks(engine, root)
        return findings.size
    }
}

@Test
func distinctTriesOnOneLineAreChecked(): Unit {
    let f = LockFixture()
    @Expect(f.check([f.attempt(3, [], []), f.attempt(40, [f.operation("lock")], [])]), 1)
}

@Test
func reentrantAcquisitionsNeedMatchingReleases(): Unit {
    for (balanced in [false, true]) {
        let f = LockFixture()
        let cleanup: Array<Node> = if (balanced) { [f.operation("unlock"), f.operation("unlock")] } else { [f.operation("unlock")] }
        let attempt = f.attempt(3, [f.operation("lock"), f.operation("lock")], cleanup)
        @Expect(f.check([attempt]), if (balanced) { 0 } else { 1 })
    }
}

@Test
func alternativeAcquisitionsAndConditionalReleases(): Unit {
    let f = LockFixture()
    let either = IfExpr()
    either.thenBody = lockBlock([f.operation("lock")])
    either.elseBody = lockBlock([f.operation("lock")])
    @Expect(f.check([f.attempt(3, [either], [f.operation("unlock")])]), 0)
    let sometimes = IfExpr()
    sometimes.thenBody = lockBlock([f.operation("unlock")])
    @Expect(f.check([f.attempt(40, [f.operation("lock")], [sometimes])]), 1)
}

private func callBlock(block: Block): CallExpr {
    let body = FuncBody()
    body.body = block
    let function = FuncDecl()
    function.funcBody = body
    let reference = RefExpr()
    reference.SetTarget(function)
    let call = CallExpr()
    call.baseFunc = reference
    return call
}

private func sharedWrite(): AssignExpr {
    let shared = VarDecl()
    shared.EnableAttr(Attribute.GLOBAL)
    let reference = RefExpr()
    reference.SetTarget(shared)
    let write = AssignExpr()
    write.leftValue = reference
    return write
}

@Test
func repeatedBlockSafetyPreservesFailureAndLockState(): Unit {
    let check = ThreadSafetyCheck()
    let unsafeBlock = lockBlock([callBlock(lockBlock([sharedWrite()]))])
    let f = LockFixture()
    let guarded = lockBlock([f.operation("lock"), sharedWrite(), f.operation("unlock")])
    for (_ in 0..2) {
        @Expect(!check.blockSafe(unsafeBlock))
        @Expect(check.blockSafe(guarded))
    }
}

@Test
func recursiveSafetyDoesNotCacheProvisionalSuccess(): Unit {
    let check = ThreadSafetyCheck()
    let first = Block()
    let second = lockBlock([callBlock(first)])
    first.body.add(callBlock(second))
    first.body.add(sharedWrite())
    @Expect(!check.blockSafe(first))
    @Expect(!check.blockSafe(second))
    let safe = Block()
    safe.body.add(callBlock(safe))
    @Expect(check.blockSafe(safe))
}

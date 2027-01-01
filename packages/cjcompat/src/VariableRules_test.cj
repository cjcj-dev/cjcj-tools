package cjcompat

import cjcj::ast.*
import std.unittest.*
import std.unittest.testmacro.*

@Test
func missingInitializerDoesNotImplyAValueChange(): Unit {
    let left = VarDecl()
    let right = VarDecl()
    @Assert(SameValue(left, right))
    left.initializer = LitConstExpr()
    @Assert(SameValue(left, right))
    @Assert(SameValue(right, left))
}

@Test
func nestedExpressionsRequireMatchingChildren(): Unit {
    let left = VarDecl()
    let right = VarDecl()
    let x = ParenExpr()
    let y = ParenExpr()
    left.initializer = x
    right.initializer = y
    @Assert(SameValue(left, right))
    x.expr = LitConstExpr()
    @Assert(!SameValue(left, right))
    let literal = LitConstExpr()
    y.expr = literal
    @Assert(SameValue(left, right))
    literal.stringValue = "changed"
    @Assert(!SameValue(left, right))
    right.initializer = literal
    @Assert(!SameValue(left, right))
}

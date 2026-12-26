package lowlevel

global_asm!("cjhead_asm_marker:", "ret")

@C[align: 64]
public struct Aligned {
    public var value: Int64 = 0
}

@C[packed]
public struct Packed {
    public var tag: UInt8 = 0
    public var value: Int64 = 0
}

@RuntimeFn
@NoHeapAlloc
@NoStackGrow
public func leaf(x: Int64): Int64 { x + 424242 }

@RuntimeFn
func hiddenLeaf(x: Int64): Int64 { x + 535353 }

public func visible(): Int64 { 646464 }

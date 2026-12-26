@RuntimeFn @NoHeapAlloc @NoStackGrow func leaf(value: Int64): Int64 { value }

@When[os == "JS"] @JS[module: "./host.mjs"] foreign func host(): Int64
@When[os == "JS"] @JSExport public func exported(): Int64 { 1 }

@C[align: 16]
struct Aligned { var value: Int64 = 0 }

@C[packed]
struct Packed { var value: Int64 = 0 }

func modal(value: Int64 @local!): Int64 @local? { value }

unsafe func demo(value: Int64): Unit {
    var output: Int64 = 0
    asm!(
        "mov {dst}, {src}", // preserve asm comment
        dst = out("rax") output,
        src = in(reg) value,
        options(nomem, nostack),
        clobber_abi("C")
    )
}

@When[arch == "x86_64"]
global_asm!(
    ".text",
    "nop",
    options(att_syntax)
)

main() { println(leaf(7)) }

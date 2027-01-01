import std.env.getVariable
import std.process.executeWithOutput

func run(tool: String, args: Array<String>): Int64 {
    let (status, out, err) = executeWithOutput(tool, args)
    if (status != 0) {
        eprintln(tool + ": " + String.fromUtf8(out) + String.fromUtf8(err))
    }
    status
}

main(args: Array<String>): Int64 {
    if (!args.isEmpty() && args[0] == "post-build") {
        return 0
    }
    let dir = getVariable("OUT_DIR").getOrThrow()
    let src = getVariable("CJPM_MANIFEST_DIR").getOrThrow() + "/tiny.c"
    let obj = dir + "/tiny.o"
    let cc = getVariable("CC") ?? "cc"
    let ar = getVariable("CJPM_AR") ?? getVariable("AR") ?? "ar"
    if (run(cc, ["-c", src, "-o", obj]) != 0) {
        return 1
    }
    if (run(ar, ["rcs", dir + "/libtiny.a", obj]) != 0) {
        return 1
    }
    println("cjpm::rerun-if-changed=tiny.c")
    println("cjpm::rerun-if-env-changed=CC")
    println("cjpm::link-search=native=${dir}")
    println("cjpm::link-lib=static=tiny")
    0
}

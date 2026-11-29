package cjprof

main(): Int64 {
    for (sig in [5i32, 19i32, 20i32, 21i32, 22i32]) {
        if (resumeSignal(sig) != 0) { throw Exception("unexpected signal forwarding: ${sig}") }
    }
    if (resumeSignal(10) != 10 || resumeSignal(15) != 15) { throw Exception("ordinary signal lost") }
    if (eventChild(0).isSome() || eventChild(2147483648).isSome() || eventChild(7) != Some(7i32)) {
        throw Exception("invalid clone-event child classification")
    }
    println("PASS recorder stop and child classification")
    return 0
}

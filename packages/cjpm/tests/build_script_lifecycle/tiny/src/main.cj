package tinyapp

foreign func tiny_answer(n: Int32): Int32

main() {
    let answer = unsafe { tiny_answer(35) }
    println(answer)
}

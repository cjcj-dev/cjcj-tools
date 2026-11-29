class A{func next():A{return this}
func value():Int64{return 7}}
main(){let a=A()
println(a.next() // keep
    .next().value())}

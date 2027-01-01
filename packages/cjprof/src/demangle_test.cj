package cjprof

import std.unittest.*
import std.unittest.testmacro.*

@Test
func demangleFreeFunctions(): Unit {
    @Assert(demangleSymbol("_Z3foov"), "foo()")
    @Assert(demangleSymbol("_Z3sumii"), "sum(int, int)")
    @Assert(demangleSymbol("_Z4sendPKcm"), "send(char const*, unsigned long)")
    @Assert(demangleSymbol("_Z3mixbdfj"), "mix(bool, double, float, unsigned int)")
}

@Test
func demangleMembers(): Unit {
    @Assert(demangleSymbol("_ZN3app6Widget3runEv"), "app::Widget::run()")
    @Assert(demangleSymbol("_ZNK3Foo4readERKi"), "Foo::read(int const&) const")
    @Assert(demangleSymbol("_ZN3FooC1Ei"), "Foo::Foo(int)")
    @Assert(demangleSymbol("_ZN3FooD0Ev"), "Foo::~Foo()")
    @Assert(demangleSymbol("_ZN3FooclEd"), "Foo::operator()(double)")
}

@Test
func demangleNamedTypes(): Unit {
    @Assert(demangleSymbol("_Z4takeO3Foo"), "take(Foo&&)")
    @Assert(demangleSymbol("_Z3foo3BarS_"), "foo(Bar, Bar)")
    @Assert(demangleSymbol("_Z4copyP3BarS0_"), "copy(Bar*, Bar*)")
    @Assert(demangleSymbol("_ZN3Foo6assignERKS_"), "Foo::assign(Foo const&)")
    @Assert(demangleSymbol("_ZN3BoxIiE3getEv"), "Box<int>::get()")
    @Assert(demangleSymbol("_ZSt4putsPKc"), "std::puts(char const*)")
}

@Test
func preserveNonItaniumSymbols(): Unit {
    for (name in ["", "main", "malloc", "i", "Pi", "3Foo", "__cxa_throw", "foo_Z3barv"]) {
        @Assert(demangleSymbol(name), name)
    }
}

@Test
func preserveIncompleteOrUnsupportedEncodings(): Unit {
    let deep = String.fromUtf8(Array<UInt8>(256, repeat: b'P'))
    for (name in ["_Z", "_Z0v", "_Z03foov", "_Z7foo", "_ZN3Foo", "_Z3foovx", "_Z3fooP",
        "_Z3fooS_", "_Z3fooS9_", "_Z3foo!", "_Z3fooIi", "_Z9999999999999999999999999foo",
        "_ZN3BoxIE3getEv", "_Z1f" + deep + "i", "_Z3fooiv", "_Z3fooSZZZZZZZZZZZZZZ_",
        "_Z3fooIiEvT_", "_ZTV3Foo", "_Z3foov.clone.1", "_Z1f1é"]) {
        @Assert(demangleSymbol(name), name)
    }
}

@Test
func limitSymbolExpansion(): Unit {
    let large = "_Z1f" + String.fromUtf8(Array<UInt8>(4096, repeat: b'i'))
    @Assert(demangleSymbol(large), large)
    let typeName = String.fromUtf8(Array<UInt8>(256, repeat: b'A'))
    let repeated = "_Z1f256" + typeName + String.join(Array<String>(64, repeat: "S_"), delimiter: "")
    @Assert(demangleSymbol(repeated), repeated)
}

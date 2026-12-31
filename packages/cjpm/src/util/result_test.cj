package cjpm.util

import std.unittest.*
import std.unittest.testmacro.*

@Test
func allResultPreservesEmptyFailuresAndCollectsLaterErrors(): Unit {
    func transform(value: Int64): Result<Int64, Array<String>> {
        if (value == 0) {
            return Err(Array<String>())
        }
        if (value < 0) {
            return Err([value.toString()])
        }
        Ok(value)
    }

    let mixed = [0, 42].allResult(transform)
    @Assert(mixed.isErr)
    @Assert(mixed.err.getOrThrow().isEmpty())
    let errors = [-1, 0, 42, -2].iterator().allResult(transform)
    @Assert(errors.err.getOrThrow(), ["-1", "-2"])
    @Assert([42].allResult(transform).ok.getOrThrow(), [42])
    @Assert(Array<Int64>().allResult(transform).ok.getOrThrow().isEmpty())
}

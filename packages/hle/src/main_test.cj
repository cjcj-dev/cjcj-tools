package hle

import std.env.getTempDirectory
import std.fs.*
import std.unittest.*
import std.unittest.testmacro.*

@Test
func declarationFileUsesExactPackageProperties(): Unit {
    let dir = Directory.createTemp(getTempDirectory())
    try {
        let source = dir.join("api.d.ts")
        File.writeTo(source, Array<Byte>())
        let file = FileInfo(source)
        @Assert(getTypeDeclFile(file), "index.d.ts")
        for ((manifest, expected) in [
            (##"{"status":"wrong.d.ts","types":"api.d.ts"}"##, "api.d.ts"),
            (##"{"prototypes":"wrong.d.ts","typings":"api-v2.d.ts"}"##, "api-v2.d.ts"),
            (##"{"status":"wrong.d.ts","other-types":"wrong.d.ts"}"##, "index.d.ts"),
            (##"{/* types: 'wrong.d.ts' */ nested: {types: 'wrong.d.ts'}, typings: 'api.d.ts',}"##, "api.d.ts"),
            (##"{"description":"types: 'wrong.d.ts'", "types":"apiXdYts"}"##, "index.d.ts")
        ]) {
            File.writeTo(dir.join("oh-package.json5"), manifest.toArray())
            @Expect(getTypeDeclFile(file), expected)
        }
    } finally {
        remove(dir, recursive: true)
    }
}

package hle

import hle.entry.A2CJ
import hle.tool.*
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

@Test
func invalidMapTranslationPreservesExistingBinding(): Unit {
    let dir = Directory.createTemp(getTempDirectory())
    try {
        let path = dir.join("api.cj")
        File.writeTo(path, "previous binding".toArray())
        let config = GlobalConfig("demo", true)
        config.module = "api.d.ts"
        config.outPath = dir.toString()
        let ns = NameSpace()
        ns.types.add(TypeType("Broken", "", "", TsTypeRef("HashMap", [TsString])))
        config.moduleMeta.namespaces.add(ns)
        var diagnosed = false
        try {
            A2CJ(config).transfer()
        } catch (e: IllegalArgumentException) {
            diagnosed = e.message.contains("HashMap")
        }
        @Expect(diagnosed)
        @Expect(String.fromUtf8(File.readFrom(path)), "previous binding")
    } finally {
        remove(dir, recursive: true)
    }
}

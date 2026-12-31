package cjpm.implement

import std.collection.*
import std.env.getTempDirectory
import std.fs.*
import std.unittest.*
import std.unittest.testmacro.*
import cjpm.config.makeExeName
import cjpm.config.TomlInfo

@Test
func bundleRulesMatchUnicodeLiteralsAndCharacterClasses(): Unit {
    @Expect(isPathIncluded("é", "é"))
    @Expect(isPathIncluded("é.cj", "?.cj"))
    @Expect(!isPathIncluded("é.cj", "??.cj"))
    @Expect(isPathIncluded("src/子/猫.cj", "src/**/[猫犬].cj"))
    @Expect(!isPathIncluded("src/子/鳥.cj", "src/**/[猫犬].cj"))

    let toml = TomlInfo()
    toml.pkg.includeRules = ["文档/*.txt"]
    toml.pkg.excludeRules = ["文档/秘密.txt"]
    @Expect(shouldBundlePath("文档/公开.txt", toml))
    @Expect(!shouldBundlePath("文档/秘密.txt", toml))
}

@Test
func publishReportsExactSizeLimit(): Unit {
    let maxSize = Int64(Int32.Max)
    let encoded = size2Bytes(maxSize, "tarball").getOrThrow()
    let expected: Array<Byte> = [0xff, 0xff, 0xff, 0x7f]
    @Assert(encoded, expected)
    let messages = ArrayList<String>()
    let overflow = size2Bytes(maxSize + 1, "tarball", reportError: { text => messages.add(text) })
    @Assert(overflow.isNone())
    @Assert(messages.size, 1)
    let message = messages[0]
    @Assert(message.contains("tarball"))
    @Assert(message.contains("2147483647 bytes") || message.contains("2147483647 字节"))
}

@Test
func uninstallRequiresAllRemovalsAndSuccessfulSave(): Unit {
    let original = installedBinList
    let dir = Directory.createTemp(getTempDirectory())
    let root = dir.toString()
    let registry = dir.join(INSTALL_LIST)
    try {
        Directory.create(dir.join("bin"))
        installedBinList = HashMap<String, InstallBinary>()
        for (name in ["first", "last", "keep"]) {
            installedBinList[name] = InstallBinary()
            File.writeTo(dir.join("bin").join(makeExeName(name)), [0])
        }
        @Assert(saveInstallList(root))
        @Assert(!doUninstall(root, ArrayList<String>(["first", "missing", "last"])))
        let saved = loadInstallList(root).getOrThrow()
        @Assert(saved.size, 1)
        @Assert(saved.contains("keep"))
        @Assert(!exists(dir.join("bin").join(makeExeName("first"))))
        @Assert(!exists(dir.join("bin").join(makeExeName("last"))))

        // A directory in place of the loaded registry makes writes fail even as root.
        remove(registry)
        Directory.create(registry)
        @Assert(!uninstallBinaries(root, ArrayList<String>(["keep"])))
        @Assert(!exists(dir.join("bin").join(makeExeName("keep"))))
    } finally {
        installedBinList = original
        remove(dir, recursive: true)
    }
}

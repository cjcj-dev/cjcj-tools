package cangjie_lsp

import std.fs.*
import std.unittest.*
import std.unittest.testmacro.*
import cjcj::macro_pkg.{RuntimeHandle, SetOpenedLibHandles, ClearOpenedLibHandles}

@Test
func retainedMacroReloadWarnsInsteadOfWedgingAndMatchesCanonicalPath(): Unit {
    let root = Directory.createTemp(Path("/tmp"))
    try {
        let libDir = root.join("lib")
        let subDir = root.join("sub")
        Directory.create(libDir, recursive: true)
        Directory.create(subDir, recursive: true)
        let libFile = libDir.join("lib-macro_retained.so")
        File.writeTo(libFile, "v1".toArray())
        let canonical = canonicalArtifactPath(libFile.toString())
        let nonCanonical = subDir.toString() + "/../lib/lib-macro_retained.so"
        @Assert(canonicalArtifactPath(nonCanonical), canonical)

        let handle = RuntimeHandle(nonCanonical)
        handle.opened = true
        handle.retain = true
        ClearOpenedLibHandles()
        SetOpenedLibHandles(handle)
        try {
            let libs = AnalysisLibraries()
            // First observation records fingerprint without warning.
            @Assert(libs.refreshMacro(nonCanonical, canonical + ":fp1").isNone())
            // Macro rebuild on disk: retained handle cannot be dlclose'd, so warn
            // instead of throwing and update stored fingerprint so editing stays alive.
            let warn1 = libs.refreshMacro(canonical, canonical + ":fp2")
            @Assert(warn1.isSome())
            @Assert(warn1.getOrThrow().contains("restart"))
            // Subsequent edits with the same rebuilt macro keep warning cleanly and never throw.
            let warn2 = libs.refreshMacro(nonCanonical, canonical + ":fp2")
            @Assert(warn2.isSome())
            // Another rebuild still does not throw.
            let warn3 = libs.refreshMacro(canonical, canonical + ":fp3")
            @Assert(warn3.isSome())
            // Reverting to the loaded fingerprint clears the warning.
            @Assert(libs.refreshMacro(canonical, canonical + ":fp1").isNone())
        } finally {
            ClearOpenedLibHandles()
        }
    } finally {
        remove(root, recursive: true)
    }
}

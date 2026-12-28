package lsp_semantic_contract
import cangjie_lsp_core.*
import cangjie_lsp_protocol.*

func check(value: Bool, name: String): Unit {
    if (!value) { throw Exception("LSP_SEMANTIC_TARGET_FAIL " + name) }
    println("LSP_SEMANTIC_TARGET_PASS " + name)
}
main(args: Array<String>): Int64 {
    try {
        if (args.size != 2) { return 2 }
        let text = "package lsp_semantic_fixture\npublic func pick(value: Int64): Int64 { return value }\npublic func pick(value: Bool): Bool { return value }\npublic func use(): Int64 {\n    let value: Int64 = 40\n    let text = \"😀\"\n    let result = /*😀*/ pick(value)\n    return result\n}\n"
        let snapshot = DocumentSnapshot(args[1], 1, text)
        let doc = SemanticDocument(snapshot, args[0], importPaths: [args[0]+"/modules/linux_x86_64_cjnative"])
        check(doc.succeeded, "real-sema-cache")
        let pick = ProtocolPosition(6, 24)
        check(ProtocolPositionAt(text, ProtocolOffset(text, pick)).character == 24, "utf16-after-supplementary")
        let found = doc.Definition(pick).getOrThrow()
        check(found.path == args[1] && found.start.line == 1 && found.start.character == 12, "resolved-int-overload")
        let local = doc.Definition(ProtocolPosition(6, 29)).getOrThrow()
        check(local.start.line == 4 && local.start.character == 8, "local-binding-not-same-named-parameter")
        let localRefs = doc.References(ProtocolPosition(6, 29), includeDeclaration: true)
        check(localRefs.size == 2, "local-reference-set")
        check(doc.References(ProtocolPosition(1, 17), includeDeclaration: true).size == 2, "parameter-reference-set")
        check(doc.References(ProtocolPosition(2, 12)).isEmpty(), "unused-overload-control")
        check(doc.Definition(ProtocolPosition(5, 16)).isNone(), "string-is-not-reference")
        let next = SemanticDocument(DocumentSnapshot(args[1], 2, text.replace("pick(value)", "pick(true)")), args[0], importPaths: [args[0]+"/modules/linux_x86_64_cjnative"])
        check(!next.succeeded && next.Definition(pick).isNone(), "type-error-does-not-publish-stale-index")
        check(doc.Definition(pick).getOrThrow().start.line == 1 && doc.snapshot.version == 1, "old-snapshot-retains-binding")
        let macroText = "package lsp_semantic_fixture\nimport std.unittest.testmacro.Expect\n" +
            "import std.unittest.expectEqual\nfunc run() {\nlet a = \"abc\"\nlet b = \"b\"\n" +
            "@Expect(a.contains(b))\n@Expect(a, a)\n}\n"
        let expanded = SemanticDocument(DocumentSnapshot(args[1], 3, macroText), args[0],
            importPaths: [args[0]+"/modules/linux_x86_64_cjnative"])
        check(expanded.succeeded, "expect-expansion")
        let receiver = expanded.Hover(ProtocolPosition(6, 8)).getOrThrow()
        check(receiver.text == "a: Struct-String", "macro-receiver-type")
        check(receiver.location.start.character == 8 && receiver.location.end.character == 9, "macro-receiver-span")
        let method = expanded.Hover(ProtocolPosition(6, 12)).getOrThrow()
        check(method.text == "contains: (Struct-String) -> Bool", "macro-method-type")
        check(method.location.start.character == 10 && method.location.end.character == 18, "macro-method-span")
        check(expanded.Hover(ProtocolPosition(6, 19)).getOrThrow().text == "b: Struct-String", "macro-argument-type")
        check(expanded.Hover(ProtocolPosition(6, 9)).isNone(), "macro-dot-excluded")
        check(expanded.Hover(ProtocolPosition(6, 20)).isNone(), "macro-closing-paren-excluded")
        check(expanded.Hover(ProtocolPosition(7, 8)).getOrThrow().location.start.character == 8, "macro-first-argument")
        check(expanded.Hover(ProtocolPosition(7, 11)).getOrThrow().location.start.character == 11, "macro-repeated-argument")
        check(expanded.Definition(ProtocolPosition(6, 9)).isNone(), "macro-no-navigation-on-dot")
        check(expanded.References(ProtocolPosition(6, 9)).isEmpty(), "macro-no-references-on-dot")
        let interpolation = "\"😀 \${box.value}\""
        let span = CompletionSpan(interpolation, ProtocolPosition(0, 12))
        check(span.prefix == "va", "interpolation-prefix")
        check(interpolation[span.first..span.last] == "value", "interpolation-full-edit")
        check(ProtocolPositionAt(interpolation, span.first).character == 10, "interpolation-utf16")
        let trailing = CompletionSpan("\"\${box.}\"", ProtocolPosition(0, 7))
        check(trailing.first == trailing.last && trailing.first == 7, "interpolation-trailing-dot")
        check(CompletionSpan("a.va", ProtocolPosition(0, 4)).prefix == "va", "prefix-at-eof")
        check(CompletionSpan("", ProtocolPosition(0, 0)).prefix.isEmpty(), "empty-context")

        return 0
    } catch (e: Exception) { eprintln(e.message); return 41 }
}

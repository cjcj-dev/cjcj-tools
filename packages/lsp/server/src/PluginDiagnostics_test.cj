package cangjie_lsp

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import cangjie_lsp_core.SemanticLocation
import cangjie_lsp_protocol.ProtocolPosition
import cjcj::frontend.{PluginDiagnosticRecord, PluginQuickFix, PluginRelatedSpan, PluginSpan, PluginTextEdit}
import cjcj::meta_transformation.PluginDiagSeverity

@Test
func pluginDiagnosticsMergeOnlyMatchingRecordsAndKeepDistinctFixes(): Unit {
    let snapshot = SemanticSnapshot("", [], HashMap<String, String>(), HashSet<String>(),
        HashSet<String>(), "", false, None)
    let path = "/input.cj"
    let span = PluginSpan(path, 1, 1, 1, 2)
    let other = PluginSpan(path, 1, 1, 1, 3)
    let error = PluginDiagSeverity.ERROR
    let first = PluginQuickFix("Replace", [PluginTextEdit(span, "a")])
    let second = PluginQuickFix("Replace", [PluginTextEdit(span, "b")])
    let record = PluginDiagnosticRecord("plugin", error, "E", "problem", span,
        [PluginRelatedSpan(span, "first")], [first], None)
    let records = [record, record,
        PluginDiagnosticRecord("plugin", error, "E", "problem", span,
            [PluginRelatedSpan(other, "second")], [first, second], None),
        PluginDiagnosticRecord("other", error, "E", "problem", span, [], [first], None),
        PluginDiagnosticRecord("plugin", error, "F", "problem", span, [], [], None),
        PluginDiagnosticRecord("plugin", error, "E", "different", span, [], [], None),
        PluginDiagnosticRecord("plugin", error, "E", "problem", other, [], [], None),
        PluginDiagnosticRecord("plugin", PluginDiagSeverity.WARNING, "E", "problem", span, [], [], None)]
    let items = ArrayList<JsonValue>()
    let hasError = snapshot.addPluginDiagnostics(path, records, { s =>
        SemanticLocation(s.file, ProtocolPosition(0, 0), ProtocolPosition(0, Int64(s.endCol) - 1))
    }, items)
    @Expect(hasError)
    @Assert(items.size, 6)
    @Expect(field(items[0], "relatedInformation").asArray().getItems().size, 2)
    let actions = snapshot.pluginActions[path]
    @Assert(actions.size, 3)
    for (i in 0..2) {
        let action = actions[i][1]
        let edits = field(field(field(action, "edit"), "changes"), snapshot.documentUri(path)).asArray()
        @Expect(string(edits.getItems()[0], "newText"), ["a", "b"][i])
        @Expect(field(action, "diagnostics").asArray().getItems()[0].toString(), items[0].toString())
    }
}

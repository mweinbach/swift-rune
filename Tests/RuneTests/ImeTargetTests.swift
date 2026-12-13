import Testing
@testable import Rune

@Test func imeTargetPrefersExplicitPlatformClausesAndOtherwiseUsesSelection() {
    var edit = TextEdit("A")
    edit.setCaret(1)
    edit.setPreedit("漢字", cursor: 0..<3, clauses: [ImeClause(utf8Range: 3..<6, isTarget: true)])
    #expect(edit.preeditTarget() == 3..<6)
    #expect(edit.imeText() == nil)
    edit.setPreedit("漢字", cursor: 0..<3, clauses: [ImeClause(utf8Range: 1..<3, isTarget: true)])
    #expect(edit.preeditTarget() == 0..<3)
    edit.cancelComposition()
    #expect(edit.preeditTarget() == nil)
    edit.setPreedit("w", cursor: 1..<1)
    #expect(edit.preeditTarget() == nil)
    let finished = edit.finishComposition()
    #expect(finished && edit.text == "Aw")
    #expect(edit.imeText()?.text == "Aw")
}

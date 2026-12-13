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

@Test func imePreeditCursorFloorsEachUTF8ScalarAndOrdersEndpoints() {
    var edit = TextEdit("")
    edit.setPreedit("日本語", cursor: 1..<4, clauses: [.init(utf8Range: 0..<5, isTarget: true)])
    #expect(edit.preedit?.cursor == 0..<3)
    #expect(edit.preeditTarget() == 0..<3)
    #expect(edit.effectivePreeditClauses().map(\.utf8Range) == [0..<3, 3..<9])
    #expect(TextEdit.preeditCursor(in: "日本語", anchor: 5, focus: 1) == 0..<3)
    edit.preeditClauses = [.init(utf8Range: 2..<3, isTarget: true),
                           .init(utf8Range: 3..<3, isTarget: true)]
    #expect(edit.preeditTarget() == 0..<3)
    edit.setPreedit("日本語", cursor: 1..<2)
    #expect(edit.preedit?.cursor == 0..<0)
    #expect(edit.preeditTarget() == nil)
    #expect(edit.effectivePreeditClauses().map(\.utf8Range) == [0..<9])
    edit.preedit = ("日本語", 50..<99)
    #expect(edit.preedit?.cursor == 9..<9)
    #expect(edit.preeditTarget() == nil)
}

@Test @MainActor func windowBlurClearsTransientModifiersEvenBeforeTheFirstFrame() {
    let rt = Runtime(state: (), viewport: Vec2(120, 80)) { _, _ in el().sizeFull() }
    let locks = KeyModifierState().withCapsLock(true).withNumLock(true).withScrollLock(true)
    for turn in 0..<3 {
        if turn == 1 { _ = rt.frame(at: 0.1) }
        if turn == 2 { rt.windowFocus(true) }
        rt.setKeyModifierState(locks.withAltGraph(true).withHyper(true).withXkbMeta(true))
        rt.inputMachines.currentMods = Mods(shift: true, ctrl: true)
        rt.inputMachines.controlClick = .secondary
        rt.windowFocus(false)
        #expect(rt.keyModifierState() == locks)
        #expect(rt.inputMachines.currentMods == .none)
        #expect(rt.inputMachines.controlClick == .ordinary)
    }
}

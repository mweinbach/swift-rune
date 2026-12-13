import Foundation
import Testing
@testable import Rune

@Suite("Secure text editor ownership")
struct SecureEditorOwnershipTests {
    private func address(_ value: TextEdit) -> UInt {
        value.withUTF8 { UInt(bitPattern: $0.baseAddress) }
    }

    @Test func ownerCopiesKeepExactAuthoredBytesUntilAnEdit() {
        let source = String(repeating: "e\u{301} 🔑\r\n", count: 32)
        var first = TextEdit(source, multiline: true)
        first.isSecure = true
        let copy = first
        #expect(address(copy) == address(first))
        #expect(copy.withUTF8 { $0.elementsEqual(source.utf8) })
        first.isRevealed = true
        first.replaceUTF8Range(0..<3, with: "é")
        #expect(address(copy) != address(first))
        #expect(first.withUTF8 { Array($0.prefix(2)) } == [0xc3, 0xa9])
        #expect(copy.withUTF8 { $0.elementsEqual(source.utf8) })
        #expect(first.withUTF8 { $0.count } + 1 == source.utf8.count)
        #expect(Array(copy.text.utf8) == Array(source.utf8))
        #expect(copy.displayString == TextEdit.multilineSecureMask)
        first.clear()
        #expect(first.withUTF8 { $0.isEmpty })
        #expect(copy.withUTF8 { $0.elementsEqual(source.utf8) })
    }

    @Test func transitionsDropCompositionAndRestoreOrdinaryHistory() {
        var edit = TextEdit("base")
        edit.insert("!")
        edit.setPreedit("draft", cursor: 1..<4, clauses: [ImeClause(utf8Range: 0..<5, isTarget: true)])
        let old = edit
        #expect(edit.historyLen().undo == 1)
        edit.isSecure = true
        #expect(edit.historyLen().undo == 0)
        #expect(edit.preedit == nil && edit.preeditClauses.isEmpty)
        #expect(edit.withPreeditUTF8 { $0.count } == nil)
        #expect(old.withPreeditUTF8 { $0.elementsEqual("draft".utf8) } == true)
        edit.preedit = ("ignored", nil)
        edit.preeditClauses = [ImeClause(utf8Range: 0..<7, isTarget: false)]
        #expect(edit.preedit == nil && edit.preeditClauses.isEmpty)
        edit.setSelection(anchor: 0, focus: 4)
        edit.insert("new")
        let secureUndo = edit.undo()
        let secureRedo = edit.redo()
        #expect(!secureUndo && !secureRedo)
        #expect(edit.text == "new!")
        edit.isSecure = false
        #expect(edit.text == "new!")
        edit.insert("?")
        #expect(edit.text == "new?!")
        let undone = edit.undo()
        #expect(undone)
        #expect(edit.text == "new!")
        let redone = edit.redo()
        #expect(redone)
        #expect(edit.text == "new?!")
        #expect(old.text == "base!")
    }

    @Test func unicodeMaskUsesScalarSlotsAndFloorsInteriorByteOffsets() {
        var edit = TextEdit("e\u{301}🙂", multiline: false)
        edit.isSecure = true
        #expect(edit.displayString == "•••")
        let positions = (-1...8).map { edit.displayIndex(forUTF8Offset: $0) }
        #expect(positions == [0, 0, 3, 3, 6, 6, 6, 6, 9, 9])
        edit.setSelection(anchor: 6, focus: 2)
        #expect(edit.anchor == 3 && edit.cursor == 1)
        #expect(edit.withUTF8 { $0.count } == 7)
        edit.isRevealed = true
        #expect(edit.displayString.utf8.elementsEqual("e\u{301}🙂".utf8))
        edit.conceal()
        #expect(edit.withUTF8 { $0.elementsEqual("•••".utf8) })
    }

    @Test func keyedModelKeepsOneStorageAcrossUnrelatedUpdatesAndFocus() throws {
        struct Draft {
            var edit = TextEdit("unchanged", multiline: false)
            var count = 0
        }
        let rt = Runtime(state: Draft(), viewport: Vec2(260, 72), pixelScale: 1) { _, _ in
            textInput(key: "secret", \Draft.edit).secure().size(240, 32)
        }
        _ = rt.frame(at: 0)
        #expect(rt.state.edit.isSecure)
        let copy = rt.state.edit
        let field = try #require(rt.flatNodes.first { $0.key == "secret" })
        rt.setFocus(path: field.path, keyboard: true, at: 0.1)
        rt.update(at: 0.1) { state, _ in state.count += 1 }
        _ = rt.frame(at: 0.1)
        #expect(address(copy) == address(rt.state.edit))
        rt.state.edit.selectAll()
        rt.paste("replacement")
        _ = rt.frame(at: 0.2)
        #expect(rt.state.edit.text == "replacement")
        #expect(rt.state.edit.isSecure && rt.state.edit.focused)
        #expect(address(copy) != address(rt.state.edit))
        #expect(copy.text == "unchanged")
        #expect(rt.element(byKey: "secret")?.text == nil)
    }

    @Test func activePreeditUpdatesDetachOnlyTheEditorThatChanged() {
        var edit = TextEdit("ab")
        edit.setPreedit("東京", cursor: 0..<3)
        let copy = edit
        #expect(copy.withPreeditUTF8 { $0.elementsEqual("東京".utf8) } == true)
        edit.preedit?.cursor = 3..<6
        #expect(copy.preedit?.cursor == 0..<3)
        #expect(edit.preedit?.cursor == 3..<6)
        edit.setPreedit("駅")
        #expect(edit.withPreeditUTF8 { $0.elementsEqual("駅".utf8) } == true)
        edit.commitPreedit("駅")
        #expect(edit.text == "ab駅")
        #expect(edit.withPreeditUTF8 { $0.count } == nil)
        #expect(copy.preedit?.text == "東京")
    }
}

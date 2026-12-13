// crates/rune-edit/src/drag_tests.rs
import Testing
@testable import Rune

@Suite("Selection moves and text drops")
struct DraggedSliceTests {
    @Test func forwardBackwardAndCopyAreEachAtomic() {
        for copy in [false, true] {
            var edit = TextEdit("hello world")
            edit.setSelection(anchor: 6, focus: 11)
            #expect(edit.dragSelectionTo(0, copy: copy) == true)
            let expected = copy ? "worldhello world" : "worldhello "
            #expect(edit.text == expected)
            #expect(edit.selectedText == "world" && edit.selectedUTF8Range == 0..<5)
            #expect(edit.historyLen().undo == 1 && edit.historyLen().redo == 0)
            #expect(edit.undo() == true)
            #expect(edit.text == "hello world" && edit.selectedUTF8Range == 6..<11)
            #expect(edit.redo() == true)
            #expect(edit.text == expected && edit.selectedUTF8Range == 0..<5)
        }
        var edit = TextEdit("hello world")
        edit.setSelection(anchor: 0, focus: 5)
        #expect(edit.dragSelectionTo(11, copy: false) == true)
        #expect(edit.text == " worldhello" && edit.selectedUTF8Range == 6..<11)
        #expect(edit.undo() == true)
        #expect(edit.text == "hello world" && edit.selectedUTF8Range == 0..<5)
    }

    @Test func selfDropAndSecureFieldDoNotRevealOrDelete() throws {
        var edit = TextEdit("hello world")
        edit.setSelection(anchor: 6, focus: 11)
        for i in 6...11 {
            #expect(edit.dragSelectionTo(i, copy: true) == false)
            #expect(edit.dragSelectionTo(i, copy: false) == false)
        }
        #expect(edit.text == "hello world")
        #expect(edit.historyLen().undo == 0 && edit.selectedUTF8Range == 6..<11)
        edit.isSecure = true
        edit.isRevealed = true
        edit.setSelection(anchor: 0, focus: 5)
        #expect(edit.extractDragSlice() == nil)
        #expect(!edit.dragSelectionTo(11, copy: true) && !edit.dragSelectionTo(11, copy: false))
        #expect(edit.deleteDragSource(0..<5) == false)
        #expect(edit.text == "hello world")
    }

    @Test func richMovePreservesPillsMarksAndUndo() {
        var edit = TextEdit("hi ").rich()
        edit.insertPill(id: "u:1", label: "@ada")
        edit.insert(" bold")
        edit.setSelection(anchor: 8, focus: 12)
        edit.toggleMark(.bold)
        edit.clearHistory()
        edit.setSelection(anchor: 3, focus: 12)
        #expect(edit.dragSelectionTo(0, copy: false) == true)
        #expect(edit.text == "@ada boldhi " && edit.selectedUTF8Range == 0..<9)
        #expect(edit.pills.map(\.range) == [0..<4] && edit.pills.map(\.id) == ["u:1"])
        #expect(edit.richMarks.contains(RichMarkRange(5..<9, .bold)))
        #expect(edit.historyLen().undo == 1)
        #expect(edit.undo() == true)
        #expect(edit.text == "hi @ada bold" && edit.selectedUTF8Range == 3..<12)
        #expect(edit.pills.map(\.range) == [3..<7])
        #expect(edit.snapDropOffset(4) == 3 && edit.snapDropOffset(5) == 7)
    }

    @Test func singleLineTextAndFlattenedRichRanges() throws {
        var field = TextEdit("hello world", multiline: false)
        #expect(field.insertTextAt(6, "big\n") == true)
        #expect(field.text == "hello bigworld" && field.selectedUTF8Range == 6..<9)
        #expect(field.historyLen().undo == 1)
        #expect(field.undo() && field.text == "hello world")
        let raw = "\n\none\n\n🐱\u{2028}two"
        var source = TextEdit.fromRichParts(text: raw, richMarks: [
            RichMarkRange(7..<11, .bold), RichMarkRange(14..<17, .italic)
        ])
        source.setSelection(anchor: 0, focus: source.textByteCount)
        let slice = try #require(source.extractDragSlice())
        var target = TextEdit.fromRichParts(text: "!", multiline: false)
        #expect(target.insertDragSliceAt(0, slice) == 0..<11)
        #expect(target.text == "one 🐱two!")
        #expect(target.richMarks.contains(RichMarkRange(4..<8, .bold)))
        #expect(target.richMarks.contains(RichMarkRange(8..<11, .italic)))
        #expect(target.undo() && target.text == "!")
    }

    @Test func fullFitBudgetMoveAndStaleSource() throws {
        var source = TextEdit("hello world")
        source.setSelection(anchor: 6, focus: 11)
        let slice = try #require(source.extractDragSlice())
        var target = TextEdit("target box")
        target.maxLen = 13
        #expect(!target.canInsertFullDragSliceAt(0, slice))
        #expect(target.canInsertFullDragSliceWith(0, slice, singleLine: true, secure: false,
                                                 budgetOverride: InputBudget(max: 15)))
        target.maxLen = 15
        #expect(target.canInsertFullDragSliceAt(0, slice))
        #expect(target.insertDragSliceAt(0, slice) == 0..<5)
        #expect(target.text == "worldtarget box")
        source.maxLen = 5
        #expect(source.dragSelectionTo(0, copy: false) == false)
        #expect(source.text == "hello world" && source.selectedUTF8Range == 6..<11)
        #expect(source.deleteDragSource(0..<5) == false)
        #expect(source.deleteDragSource(6..<11) == true)
        #expect(source.text == "hello " && source.undo())
        #expect(source.text == "hello world")
    }

    @Test func precedingSoftBreaksCannotUnderflow() throws {
        var edit = TextEdit.fromRichParts(text: "one\ntwo\nthree\nfour", softBreaks: [1, 3])
        edit.clearHistory()
        edit.setSelection(anchor: 8, focus: 13)
        let single = try #require(edit.extractDragSlice())
        #expect(single.plain == "three" && single.softBreaks.isEmpty)
        edit.setSelection(anchor: 8, focus: 18)
        let multi = try #require(edit.extractDragSlice())
        #expect(multi.plain == "three\nfour" && multi.softBreaks == [1])
        #expect(edit.dragSelectionTo(0, copy: false) == true)
        #expect(edit.text == "three\nfourone\ntwo\n")
        #expect(edit.selectedUTF8Range == 0..<10 && edit.softBreaks == [1, 2])
        #expect(edit.historyLen().undo == 1)
        #expect(edit.undo() == true)
        #expect(edit.text == "one\ntwo\nthree\nfour" && edit.softBreaks == [1, 3])
    }
}

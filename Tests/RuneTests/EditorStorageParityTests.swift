import Foundation
import Testing
@testable import Rune

@Suite("Editor metadata, pills and persisted byte offsets")
struct EditorStorageParityTests {
    @Test func pillTextIsFlattenedPerScalarAndCopiedAtomically() {
        var edit = TextEdit("before ")
        edit.setCaret(edit.text.utf8.count)
        edit.insertPill(id: "user", label: "a\r\n\u{80}\u{9F}\u{2028}\u{2029}e\u{301}")
        #expect(edit.text.utf8.elementsEqual("before a      e\u{301}".utf8))
        edit.setSelection(anchor: 0, focus: edit.text.utf8.count)
        #expect(edit.selectedWithPills { _ in nil }.utf8.elementsEqual(edit.text.utf8))
        #expect(edit.selectedWithPills { _ in "@" } == "before @")
        edit.isSecure = true
        #expect(edit.selectedWithPills { _ in Issue.record("Masked metadata escaped"); return nil }.isEmpty)
    }

    @Test func pastedInlineCssRestoresSuppressedMarksAndRejectsHexadecimalFloats() {
        let source = #"<b>a<font color="red" style="color:blue; font-weight:400">β</font>z</b>"#
        let edit = TextEdit.fromHTMLWithColor(source)
        #expect(edit.text == "aβz")
        #expect(edit.richMarks.contains(RichMarkRange(0..<1, .bold)))
        #expect(edit.richMarks.contains(RichMarkRange(1..<3, .color("#0000ff"))))
        #expect(edit.richMarks.contains(RichMarkRange(3..<4, .bold)))
        #expect(HTMLColor.parseCSSColor("rgb(0x1p+0 0 0)") == nil)
        #expect(HTMLColor.parseCSSColor("hsl(0x1p+0turn 100% 50%)") == nil)
        #expect(HTMLColor.parseCSSColor("rgb(1e2% 0 0 / 1e-2)") == "#ff0000")
        #expect(HTMLColor.parseCSSColor("rgb(255 0 0 / 0)") == nil)
    }

    @Test func historyRefusesNonIntegerAndOverflowingJsonOffsets() {
        let valid = #"{"v":2,"d":"hi","undo":[{"at":0,"r":"","i":"hi","bl":0,"al":2,"b":{"a":0,"f":0,"m":[],"k":["p"],"s":[]},"a":{"a":2,"f":2,"m":[],"k":["p"],"s":[]}}],"redo":[]}"#
        for number in ["0.0", "0e1", "true", "-1", "18446744073709551616"] {
            let json = valid.replacingOccurrences(of: #""at":0"#, with: #""at":"# + number)
            var edit = TextEdit("hi")
            let accepted = edit.restoreHistoryJson(json)
            #expect(!accepted)
            #expect(edit.historyLen() == (0, 0))
        }
        var edit = TextEdit("hi")
        let accepted = edit.restoreHistoryJson(valid)
        #expect(accepted)
        _ = edit.undo()
        #expect(edit.text.isEmpty)
    }

    @Test func historySoftBreaksAndListBytesAreBounded() {
        let value: [String: Any] = [
            "a": 0, "f": 0, "m": [], "k": [["b", 257], ["h", 258]], "s": [1]
        ]
        let meta = TextEdit.historyMetaFrom(value)
        #expect(meta?.blocks[0] == .bullet(1))
        #expect(meta?.blocks[1] == .heading(2))
        #expect(meta?.softBreaks == [1])
        var invalid = value
        invalid["s"] = [UInt64(UInt32.max) + 1]
        #expect(TextEdit.historyMetaFrom(invalid) == nil)
    }
}

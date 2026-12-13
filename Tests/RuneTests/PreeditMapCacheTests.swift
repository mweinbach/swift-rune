import Testing
@testable import Rune

@Suite("Display maps shared by IME and rich spans")
struct PreeditMapCacheTests {
    private func sharesSpans(_ a: DisplayMap, _ b: DisplayMap) -> Bool {
        a.spans.withUnsafeBufferPointer { lhs in
            b.spans.withUnsafeBufferPointer { rhs in
                !lhs.isEmpty && lhs.baseAddress == rhs.baseAddress
            }
        }
    }

    @Test func projectedRangesAgreeAroundCompositionAndReplacement() {
        var edit = TextEdit("**bold** [tok] étail end")
            .withConcealed([0..<2, 6..<8])
            .withReplacements([(9..<14, "T")])
        edit.setSelection(anchor: 15, focus: 19)
        edit.setPreedit("日本語変換", cursor: 0..<9)
        let map = edit.displayMapCow()
        #expect(edit.displayMap() == map)
        let n = edit.text.utf8.count
        for (start, end) in [(0, 2), (0, 8), (2, 6), (0, 14), (9, 14), (0, 15),
                             (2, 17), (15, 19), (17, n), (0, n), (19, n), (n, n)] {
            var streamed: [Range<Int>] = []
            edit.forEachDisplayRange(in: map, start, end) { streamed.append($0..<$1) }
            #expect(streamed == edit.mapRangeToDisplay(start, end))
            #expect(streamed == map.mapRange(start, end))
        }
        var collapsed = TextEdit("**bold** end").withConcealed([0..<2, 6..<8])
        collapsed.setCaret(8)
        collapsed.setPreedit("かな")
        var split: [Range<Int>] = []
        collapsed.forEachDisplayRange(in: collapsed.displayMapCow(), 0, 12) {
            split.append($0..<$1)
        }
        #expect(split == [0..<4, 10..<14])
    }

    @Test func oneSpanBufferAcross512StylesBlocksPillsAndFrameCopies() {
        let text = String(repeating: "**tok**\n", count: 512)
        var edit = TextEdit(text).withConcealed((0..<512).map { ($0 * 8)..<($0 * 8 + 2) })
        let mid = 256 * 8 + 3
        edit.isRichEnabled = true
        edit.setCaret(mid)
        edit.richMarks = [RichMarkRange(2..<5, .bold), RichMarkRange((mid - 1)..<(mid + 2), .italic)]
        edit.blocks = Array(repeating: .code, count: 513)
        edit.setSoftBreaks([10, 260, 500])
        let plain = edit.displayMap()
        #expect(sharesSpans(plain, edit.displayMapPlain()))
        edit.setPreedit("変換中", cursor: 0..<9)
        let first = edit.displayMapCow()
        var total = 0
        for i in 0..<512 {
            let start = i * 8 + 2
            var result: [Range<Int>] = []
            edit.forEachDisplayRange(in: first, start, start + 3) { result.append($0..<$1) }
            #expect(result == edit.mapRangeToDisplay(start, start + 3))
            total += result.count
        }
        #expect(total == 513)
        #expect(edit.richDisplaySpecs().blocks.count == 513)
        #expect(edit.displayPills().isEmpty)
        #expect(edit.displaySoftBreaks() == [10, 260, 500])
        let frame = edit
        #expect(sharesSpans(first, frame.displayMapCow()))
        #expect(sharesSpans(first, edit.displayMap()))
        edit.cancelPreedit()
        #expect(sharesSpans(plain, edit.displayMap()))
        #expect(sharesSpans(first, frame.displayMapCow()))
    }

    @Test func selectionCompositionTransformsAndMutationsCannotReuseStaleOffsets() {
        var edit = TextEdit("aa bb cc dd").withConcealed([0..<2])
        edit.setCaret(5)
        edit.setPreedit("か")
        let initial = edit.displayMap()
        let frame = edit
        edit.setPreedit("かんじ")
        #expect(edit.displayMap().displayLen == initial.displayLen + 6)
        edit.setConcealed([0..<2, 6..<8])
        #expect(edit.displayMap().displayLen == edit.display().text.utf8.count)
        #expect(edit.mapRangeToDisplay(6, 8).isEmpty)
        edit.setReplacements([(9..<11, "XXXX")])
        #expect(edit.displayMap().displayLen == edit.display().text.utf8.count)
        edit.clearReplacements()
        #expect(edit.displayMap().displayLen == edit.display().text.utf8.count)
        edit.clearConcealed()
        #expect(edit.displayMap().displayLen == edit.display().text.utf8.count)
        edit.setSelection(anchor: 3, focus: 5)
        #expect(edit.displayMap().displayLen == edit.display().text.utf8.count)
        edit.setCarets(primary: .caret(8), secondary: [])
        #expect(edit.displayMap().displayLen == edit.display().text.utf8.count)
        edit.setSelectionRaw(anchor: 2, cursor: 5)
        #expect(edit.displayMap().displayLen == edit.display().text.utf8.count)
        edit.setPreedit("")
        #expect(edit.displayMap().isIdentity)
        edit.setPreedit("字")
        let finished = edit.finishPreedit()
        #expect(finished)
        #expect(edit.displayMap().displayLen == edit.text.utf8.count)
        edit.setPreedit("仮")
        _ = edit.undo()
        #expect(edit.preedit == nil)
        edit.setPreedit("名")
        edit.insert("Z")
        #expect(edit.preedit == nil)
        edit.setConcealed([0..<2])
        edit.setPreedit("秘")
        _ = edit.displayMap()
        edit.isSecure = true
        #expect(edit.preeditMapCache == nil && edit.plainMapCache == nil)
        #expect(edit.displayMap().isIdentity)
        var fragments = 0
        edit.forEachDisplayRange(in: initial, 0, 5) { _, _ in fragments += 1 }
        #expect(fragments == 0)
        #expect(sharesSpans(initial, frame.displayMap()))
    }

    @Test func warmingAnEditorPreservesValueEquality() {
        func editor() -> TextEdit {
            var edit = TextEdit("hello world").withConcealed([0..<2])
            edit.setCaret(6)
            edit.setPreedit("かな", cursor: 0..<6)
            return edit
        }
        let cold = editor(), warm = editor()
        _ = warm.displayMapCow()
        #expect(cold == warm)
    }
}

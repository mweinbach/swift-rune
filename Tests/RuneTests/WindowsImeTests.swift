import Foundation
import Testing
@testable import Rune

@Suite("Windows clauses, caret offsets and document reconversion")
struct WindowsImeTests {
    @Test func targetUsesTheFirstRunOfAttributesAtScalarStarts() {
        let text = "あ😀𠀀Z"
        let marked = WindowsIme.preedit(text, cursor: 0, boundaries: [0, 1, 3, 5, 6],
                                       attributes: [0, 1, 0, 3, 0, 2])
        #expect(marked.cursorUTF8 == 3..<11)
        #expect(marked.clauses == [
            ImeClause(utf8Range: 0..<3), ImeClause(utf8Range: 3..<7, isTarget: true),
            ImeClause(utf8Range: 7..<11, isTarget: true), ImeClause(utf8Range: 11..<12)
        ])
        let update = WindowsIme.preedit(text, cursor: 0, boundaries: [0, 3, 6], attributes: [1, 0, 0, 3])
        #expect(update.cursorUTF8 == 0..<3)
        #expect(update.clauses.map(\.isTarget) == [true, true])
        let truncated = WindowsIme.preedit(text, cursor: 0, boundaries: [], attributes: [0, 1])
        #expect(truncated.cursorUTF8 == 3..<12)
    }

    @Test func malformedBoundariesAndCursorOnlyEventsStayInRange() {
        let text = "A😀𠀀中"
        let expected = [0, 1, 1, 5, 5, 9, 12, 12]
        for (i, offset) in expected.enumerated() {
            let pre = WindowsIme.preedit(text, cursor: Int32(i), boundaries: [], attributes: [])
            #expect(pre.cursorUTF8 == offset..<offset)
        }
        let pre = WindowsIme.preedit(text, cursor: -1, boundaries: [0, 0, 1, 2, 3, .max, 5, 6], attributes: [2])
        #expect(pre.cursorUTF8 == nil)
        #expect(pre.clauses.map(\.utf8Range) == [0..<1, 1..<5, 9..<12])
    }

    @Test func confirmedReplacementsRoundOutwardWithoutSplittingSurrogates() {
        let text = ImeText(startUTF8: 20, text: "a😀中", selectionUTF8: 1..<5)
        #expect(WindowsIme.confirm(text, offsetBytes: 2, length: 1) == 21..<25)
        #expect(WindowsIme.confirm(text, offsetBytes: 4, length: 1) == 21..<25)
        #expect(WindowsIme.confirm(text, offsetBytes: 4, length: 0) == 21..<21)
        #expect(WindowsIme.confirm(text, offsetBytes: 8, length: 0) == 28..<28)
        #expect(WindowsIme.confirm(text, offsetBytes: 3, length: 1) == nil)
        #expect(WindowsIme.confirm(text, offsetBytes: 8, length: 1) == nil)
        #expect(WindowsIme.confirm(text, offsetBytes: 2, length: .max) == nil)
        var overflow = text
        overflow.startUTF8 = .max
        #expect(WindowsIme.confirm(overflow, offsetBytes: 2, length: 1) == nil)
        #expect(ImeUTF16Bridge.utf8Range(in: text.text, fromNSRange: NSRange(location: Int.max - 1, length: 3)) == nil)
    }

    @Test func documentFeedAndReconversionUseDifferentSelections() {
        var slice = ImeText(startUTF8: 12, text: "foo 😀 日中", selectionUTF8: 4..<8)
        #expect(WindowsIme.reconversion(slice, feed: false) == NSRange(location: 4, length: 2))
        #expect(WindowsIme.reconversion(slice, feed: true) == NSRange(location: 6, length: 0))
        for (at, location, length) in [(1, 0, 3), (3, 3, 0), (4, 4, 2), (9, 7, 1), (12, 8, 1), (15, 9, 0)] {
            slice.selectionUTF8 = at..<at
            #expect(WindowsIme.reconversion(slice, feed: false) == NSRange(location: location, length: length))
        }
    }

    @Test func reconversionUsesUnicode17WordBoundaries() {
        let examples: [(String, [Int])] = [
            ("あ𠀀か😀한끝", [0, 3, 7, 10, 14, 20]),
            ("한글ㄱ가", [0, 15]),
            ("'A", [0, 1, 2]),
            ("can't", [0, 5]),
            ("a\u{200D}✁", [0, 4, 7]),
            ("👩🏽‍💻", [0, 15]),
            ("🇦\u{200D}🇧🇨", [0, 11, 15]),
            ("1,000.50.", [0, 8, 9]),
            ("א'ב", [0, 5]),
            ("a\r\nb", [0, 1, 3, 4])
        ]
        for (sample, breaks) in examples {
            for (start, end) in zip(breaks, breaks.dropFirst()) {
                for byte in start..<end {
                    #expect(WindowsIme.word(in: sample, at: byte) == start..<end)
                }
            }
        }
    }

    @Test func surroundingTextKeepsBytesAndClipsToParagraphAndBudget() {
        let full = "zero\n😀e\u{301}漢字\nend"
        let slice = ImeUTF16Bridge.imeTextSlice(text: full, selectionUTF8: 9..<12, maxContextBytes: 3)
        #expect(slice.startUTF8 == 9 && slice.selectionUTF8 == 0..<3)
        #expect(slice.text.utf8.elementsEqual("e\u{301}漢".utf8))
        let paragraph = ImeUTF16Bridge.imeTextSlice(text: full, selectionUTF8: 9..<12, maxContextBytes: .max)
        #expect(paragraph.startUTF8 == 5 && paragraph.selectionUTF8 == 4..<7)
        #expect(paragraph.text.utf8.elementsEqual("😀e\u{301}漢字".utf8))
        let zero = ImeUTF16Bridge.imeTextSlice(text: full, selectionUTF8: 8..<8, maxContextBytes: .min)
        #expect(zero.startUTF8 == 5 && zero.text.isEmpty)
    }

    @Test func transitionsDoNotConsumeSteadyOrIdleNotifications() {
        var host = HostIme()
        func dispatch(_ event: ImeEvent, composing: Bool, hasHandler: Bool) -> Bool {
            host.shouldDispatch(event, composing: composing, hasHandler: hasHandler)
        }
        let clear = ImeEvent.preedit("", cursorUTF8: nil, clauses: [])
        #expect(!dispatch(.disabled, composing: false, hasHandler: true))
        #expect(!dispatch(clear, composing: false, hasHandler: true))
        #expect(!dispatch(.commit(""), composing: false, hasHandler: true))
        #expect(dispatch(.enabled, composing: false, hasHandler: true))
        #expect(!dispatch(.enabled, composing: false, hasHandler: true))
        #expect(dispatch(.preedit("한", cursorUTF8: 3..<3, clauses: []), composing: false, hasHandler: false))
        #expect(dispatch(clear, composing: true, hasHandler: false))
        #expect(dispatch(.disabled, composing: false, hasHandler: true))
        #expect(!dispatch(.disabled, composing: false, hasHandler: true))
        #expect(dispatch(.disabled, composing: true, hasHandler: false))
    }
}

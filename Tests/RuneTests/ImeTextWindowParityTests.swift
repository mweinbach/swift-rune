import Testing
@testable import Rune

@Suite("Multiline IME window and reconversion text")
struct ImeTextWindowParityTests {
    @Test func emptySecureAndComposingStates() {
        var empty = TextEdit()
        #expect(empty.imeTextWindow() == ImeText(text: "", selectionUTF8: 0..<0))
        empty.isSecure = true
        #expect(empty.imeTextWindow() == nil)
        var edit = TextEdit("dagk\nhell", multiline: true)
        edit.setCaret(4)
        #expect(edit.imeTextWindow() == ImeText(text: "dagk\nhell", selectionUTF8: 4..<4))
        #expect(edit.imeTextSnapshot() == ImeText(text: "dagk", selectionUTF8: 4..<4))
        edit.setPreedit("x", cursor: 1..<1)
        #expect(edit.imeTextWindow() == nil && edit.imeTextSnapshot() == nil)
    }

    @Test func recenteringKeepsSlackOnBothSides() throws {
        var edit = TextEdit(String(repeating: "line123456\n", count: 1200), multiline: true)
        edit.setCaret(0)
        let first = try #require(edit.imeTextWindow())
        #expect(first.startUTF8 == 0 && first.text.utf8.count == 4096)
        let edge = 4096 - 512
        for position in [11, 110, 1100, 2200, edge] {
            edit.setCaret(position)
            let next = try #require(edit.imeTextWindow(previousStart: 0))
            #expect(next.startUTF8 == 0)
            #expect(next.selectionUTF8 == position..<position)
        }
        edit.setCaret(edge + 1)
        let moved = try #require(edit.imeTextWindow(previousStart: 0))
        #expect(moved.startUTF8 > 0)
        #expect(moved.startUTF8 + moved.selectionUTF8.lowerBound == edge + 1)
        edit.setCaret(edge)
        let back = try #require(edit.imeTextWindow(previousStart: moved.startUTF8))
        #expect(back.startUTF8 == moved.startUTF8)
        #expect(back.startUTF8 + back.selectionUTF8.lowerBound == edge)
    }

    @Test func repeatedEndOfFileTypingKeepsOrigin() throws {
        var edit = TextEdit(String(repeating: "a", count: 5000))
        edit.setCaret(5000)
        let first = try #require(edit.imeTextWindow())
        #expect(first.startUTF8 > 0)
        #expect(first.startUTF8 + first.text.utf8.count == 5000)
        for _ in 0..<1500 {
            edit.insert("x")
            let next = try #require(edit.imeTextWindow(previousStart: first.startUTF8))
            #expect(next.startUTF8 == first.startUTF8)
            #expect(next.text.utf8.count <= 4096)
            #expect(next.startUTF8 + next.selectionUTF8.upperBound == edit.text.utf8.count)
        }
    }

    @Test func hugeDocumentKeepsUtf8ScalarsAndCrLfPairsIntact() throws {
        let document = String(repeating: "😀aé日\r\n", count: 6000)
        var edit = TextEdit(document, multiline: true)
        let bytes = Array(document.utf8)
        #expect(edit.text.utf8.elementsEqual(bytes))
        func splitsLine(_ p: Int) -> Bool { p > 0 && p < bytes.count && bytes[p - 1] == 13 && bytes[p] == 10 }
        var previous: Int?
        for step in stride(from: 0, to: bytes.count, by: 337) {
            let position = edit.clampScalarBoundary(step)
            edit.setCaret(position)
            let window = try #require(edit.imeTextWindow(previousStart: previous))
            let start = window.startUTF8, end = window.startUTF8 + window.text.utf8.count
            #expect(end - start <= 4096)
            #expect(!splitsLine(start) && !splitsLine(end))
            #expect(bytes[start..<end].elementsEqual(window.text.utf8))
            #expect(window.selectionUTF8.isEmpty && start + window.selectionUTF8.lowerBound == position)
            previous = start
        }
        edit.setSelection(anchor: 0, focus: bytes.count)
        #expect(edit.imeTextWindow(previousStart: previous) == nil)
        var emoji = TextEdit(String(repeating: "😀", count: 2000))
        emoji.setCaret(4000)
        for offset in [nil, 2001] {
            let window = try #require(emoji.imeTextWindow(previousStart: offset))
            #expect(window.startUTF8 % 4 == 0 && window.text.utf8.count <= 4096)
            #expect(window.startUTF8 + window.selectionUTF8.lowerBound == 4000)
        }
    }

    @Test func fullSelectionAtCrLfAndShrinkingBackToBudget() throws {
        let exact = try #require(TextEdit.imeWindow(in: "ab\r\ncd", selection: 3..<5,
                                                   previousStart: nil, maxBytes: 2))
        #expect(exact == ImeText(startUTF8: 3, text: "\nc", selectionUTF8: 0..<2))
        var edit = TextEdit(String(repeating: "z", count: 4096))
        edit.setCaret(4096)
        #expect(edit.imeTextWindow(previousStart: 0)?.startUTF8 == 0)
        edit.insert("z")
        let over = try #require(edit.imeTextWindow(previousStart: 0))
        #expect(over.startUTF8 > 0)
        edit.setSelection(anchor: 4096, focus: 4097)
        edit.insert("")
        #expect(edit.imeTextWindow(previousStart: over.startUTF8)?.startUTF8 == over.startUTF8)
    }
}

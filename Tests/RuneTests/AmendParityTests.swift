import Testing
@testable import Rune

@Suite("Text amendments and recorded replacement")
struct AmendParityTests {
    @Test("Formatters coalesce a typing run without exposing intermediate drafts on undo")
    func uppercase() {
        var e = TextEdit()
        for letter in ["a", "b", "c"] {
            _ = e.handleKey(KeyEvent(key: .text(letter)))
            e.amendText(e.text.uppercased())
        }
        #expect(e.text == "ABC" && e.cursor == 3)
        #expect(e.historyLen().undo == 1)
        e.undo()
        #expect(e.text.isEmpty && e.cursor == 0)
        e.redo()
        #expect(e.text == "ABC" && e.cursor == 3)
    }

    @Test("Unicode expansion inside a word preserves scalar position and grouping")
    func expansion() {
        var e = TextEdit("AC")
        e.setCaret(1)
        _ = e.handleKey(KeyEvent(key: .text("i")))
        e.amendText("AİC")
        #expect(e.cursor == 3)
        _ = e.handleKey(KeyEvent(key: .text("b")))
        e.amendText("AİBC")
        #expect(e.cursor == 4 && e.historyLen().undo == 1)
        e.undo()
        #expect(e.text == "AC" && e.cursor == 1)
        e.redo()
        #expect(e.text == "AİBC" && e.cursor == 4)

        var inside = TextEdit("aiö")
        inside.setCaret(2)
        inside.amendText("AİÖ")
        #expect(inside.cursor == "Aİ".utf8.count)

        var shrinking = TextEdit("abcdef")
        shrinking.setCaret(5)
        shrinking.amendText("aXf")
        #expect(shrinking.cursor == 2)
    }

    @Test("Discarding a whole step closes its group, filtering within a run preserves it")
    func rejectedKeystroke() {
        var e = TextEdit()
        _ = e.handleKey(KeyEvent(key: .text("1")))
        e.breakHistoryGroup()
        _ = e.handleKey(KeyEvent(key: .text("x")))
        e.amendText("1")
        #expect(e.historyLen().undo == 1)
        for letter in ["2", "a", ".", "b", "5"] {
            _ = e.handleKey(KeyEvent(key: .text(letter)))
            e.amendText(e.text.filter { $0.isNumber || $0 == "." })
        }
        #expect(e.text == "12.5" && e.historyLen().undo == 2)
        e.undo()
        #expect(e.text == "1")
        e.undo()
        #expect(e.text.isEmpty)
        e.redo()
        e.redo()
        #expect(e.text == "12.5" && e.cursor == 4)

        var restored = TextEdit("AXC")
        restored.setSelection(anchor: 1, focus: 2)
        _ = restored.handleKey(KeyEvent(key: .text("x")))
        restored.amendText("AXC")
        #expect(restored.cursor == 2 && restored.historyLen().undo == 0)
    }

    @Test("Empty history, undo and unchanged values preserve the right redo branch")
    func branching() {
        var e = TextEdit("a")
        e.amendText("A")
        _ = e.handleKey(KeyEvent(key: .text("b")))
        e.undo()
        e.amendText("A")
        #expect(e.historyLen().redo == 1)
        e.amendText("AA")
        #expect(e.historyLen().redo == 0 && e.historyLen().undo == 2)
        e.undo()
        #expect(e.text == "A")
        e.undo()
        #expect(e.text == "a")
    }

    @Test("All carets rebase across multi-byte replacements, undo and redo")
    func multiCaret() {
        var e = TextEdit("AB\nCD", multiline: true)
        e.setCaret(1)
        let added = e.addCaret(4)
        #expect(added)
        _ = e.handleKey(KeyEvent(key: .text("i")))
        e.amendText("AİB\nCİD")
        #expect(e.carets() == [.caret(3), .caret(8)])
        #expect(e.historyLen().undo == 1)
        e.undo()
        #expect(e.text == "AB\nCD")
        #expect(e.carets() == [.caret(1), .caret(4)])
        e.redo()
        #expect(e.text == "AİB\nCİD")
        #expect(e.carets() == [.caret(3), .caret(8)])
    }

    @Test("Composition, pristine state and secure history survive amendments")
    func composition() {
        var e = TextEdit("a")
        e.setPreedit("かん", cursor: 0..<6)
        e.amendText("A")
        #expect(e.isPristine && e.isComposing)
        #expect(e.preedit?.text == "かん" && e.preedit?.cursor == 0..<6)
        e.commitPreedit("bi")
        e.amendText("ABİ")
        #expect(!e.isPristine && !e.isComposing && e.cursor == 4)
        e.undo()
        #expect(e.text == "A")

        var secure = TextEdit("a")
        secure.isSecure = true
        secure.isRevealed = true
        _ = secure.handleKey(KeyEvent(key: .text("i")))
        secure.amendText("Aİ")
        #expect(secure.cursor == 3 && secure.historyLen().undo == 0)
        #expect(secure.isSecure && secure.isRevealed)
    }

    @Test("Rich spans, atomic pills and soft line blocks rebase around the change")
    func richText() {
        var e = TextEdit.fromRichParts(text: "ai @bot c", richMarks: [
            RichMarkRange(0..<2, .bold), RichMarkRange(3..<7, .pill("bot:1")), RichMarkRange(8..<9, .italic)
        ])
        e.amendText("Aİ @bot c")
        #expect(e.richMarks == [
            RichMarkRange(0..<3, .bold), RichMarkRange(4..<8, .pill("bot:1")), RichMarkRange(9..<10, .italic)
        ])
        e.amendText("Aİ @fox c")
        #expect(e.richMarks == [RichMarkRange(0..<3, .bold), RichMarkRange(9..<10, .italic)])

        var lines = TextEdit.fromRichParts(text: "one\ntwo\nthree", blocks: [.heading(1), .paragraph, .quote], softBreaks: [2])
        lines.amendText("one two\nthree")
        #expect(lines.blocks == [.heading(1), .quote])
        #expect(lines.softBreaks == [1])
    }

    @Test("Undo and redo preserve concealed text between disjoint changes")
    func concealed() {
        var e = TextEdit("ab [hidden] c").withConcealed([3..<11])
        _ = e.handleKey(KeyEvent(key: .text("d")))
        e.amendText("AB [hidden] cd")
        #expect(e.concealed == [3..<11])
        e.undo()
        #expect(e.text == "ab [hidden] c" && e.concealed == [3..<11])
        e.redo()
        #expect(e.text == "AB [hidden] cd" && e.concealed == [3..<11])
    }

    @Test("Grouped amendments round-trip through history validation")
    func history() throws {
        var e = TextEdit("ab")
        e.undoGroup { edit in
            edit.insert("i")
            edit.amendText("ABİ")
            edit.insert("c")
            edit.amendText("ABİC")
        }
        let data = try #require(e.historyJson(maxSteps: 16, maxBytes: 1 << 20))
        var restored = TextEdit("ABİC")
        let loaded = restored.restoreHistoryJson(data)
        #expect(loaded)
        #expect(restored.historyLen().undo == 1)
        restored.undo()
        #expect(restored.text == "ab")
        restored.redo()
        #expect(restored.text == "ABİC" && restored.cursor == 5)
    }

    @Test("Recall creates discrete undo steps and bypasses the typing budget")
    func recall() {
        var e = TextEdit().withInputBudget(.utf16(5))
        _ = e.handleKey(KeyEvent(key: .text("draft")))
        e.setPreedit("かな")
        e.replaceTextRecorded("git status")
        #expect(!e.isComposing)
        e.replaceTextRecorded("cargo build")
        e.inputBudget = nil
        _ = e.handleKey(KeyEvent(key: .text("!")))
        #expect(e.historyLen().undo == 4)
        for draft in ["cargo build", "git status", "draft", ""] {
            e.undo()
            #expect(e.text == draft)
        }
        for draft in ["draft", "git status", "cargo build", "cargo build!"] {
            e.redo()
            #expect(e.text == draft)
        }

        var secure = TextEdit("first")
        secure.isSecure = true
        secure.replaceTextRecorded("second")
        secure.undo()
        #expect(secure.text == "second" && secure.historyLen().undo == 0)
    }

    @Test("Recall restores direction, secondary selections and rich style")
    func recallMetadata() {
        var e = TextEdit("hello world")
        e.setSelection(anchor: 4, focus: 1)
        let added = e.addSelection(anchor: 10, focus: 6)
        #expect(added)
        e.replaceTextRecorded("recalled")
        #expect(e.carets() == [.caret(8)])
        e.undo()
        #expect(e.carets() == [.selection(4, 1), .selection(10, 6)])
        e.setPreedit("かな")
        e.replaceTextRecorded("hello world")
        #expect(!e.isComposing && e.carets() == [.caret(11)] && e.historyLen().redo == 1)

        let mark = RichMarkRange(6..<10, .bold)
        var rich = TextEdit.fromRichParts(text: "title\nbody", richMarks: [mark], blocks: [.heading(1), .paragraph], softBreaks: [1])
        rich.replaceTextRecorded("title\nbody")
        #expect(rich.richMarks.isEmpty && rich.blocks == [.paragraph, .paragraph] && rich.softBreaks.isEmpty)
        rich.undo()
        #expect(rich.richMarks == [mark] && rich.blocks == [.heading(1), .paragraph] && rich.softBreaks == [1])
    }
}

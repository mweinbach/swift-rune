import Rune
import Testing
@testable import RuneKit

@Suite("Source-backed diff line transactions")
struct DiffEditingTests {
    private func edit(_ text: String, line: Int = 1) throws -> DiffEditing {
        let diff = FileDiff.fromTexts(path: "a.rs", old: text, new: text)
        return try #require(DiffEditing(file: 0, diff: diff, line: line, options: .default))
    }

    private func event(_ key: Key, _ mods: Mods = .none) -> KeyEvent { KeyEvent(key: key, mods: mods) }

    @Test func typingRecomputesPatchWithoutChangingInitialText() throws {
        let text = "one\ntwo\nthree\n"
        var editor = try edit(text, line: 2)
        #expect(editor.diff().hunks.isEmpty)
        editor.field.setCaret(3)
        editor.field.insert("!")
        let synced = editor.sync()
        #expect(synced && editor.text == "one\ntwo!\nthree\n")
        #expect(editor.diff().additionsCount == 1 && editor.diff().deletionsCount == 1)
        #expect(editor.diff(restoring: true).text(.new) == text)
        let repeated = editor.sync()
        #expect(!repeated)
    }

    @Test func breakKeepsIndentAndJoinsAreSymmetric() throws {
        var editor = try edit("fn a() {\n    call(x, y);\n}\n", line: 2)
        editor.field.setCaret(11)
        #expect(editor.key(event(.enter)) == .changed)
        #expect(editor.text == "fn a() {\n    call(x,\n    y);\n}\n")
        #expect(editor.line == 3 && editor.field.cursor == 4)
        editor.field.setCaret(2)
        #expect(editor.key(event(.enter)) == .changed)
        #expect(editor.text == "fn a() {\n    call(x,\n  \n  y);\n}\n")
        #expect(editor.line == 4 && editor.field.cursor == 0)
        #expect(editor.key(event(.backspace)) == .changed)
        #expect(editor.text == "fn a() {\n    call(x,\n    y);\n}\n")
        editor.field.setCaret(0)
        #expect(editor.key(event(.backspace)) == .changed)
        #expect(editor.line == 2 && editor.field.cursor == 11)
        editor.field.setCaret(100)
        #expect(editor.key(event(.delete)) == .changed)
        #expect(editor.text == "fn a() {\n    call(x,    y);}\n")
    }

    @Test func arrowsRememberScalarColumnAndRespectFieldCommands() throws {
        var editor = try edit("1234日6\nab\n🍏bcdef\n")
        editor.field.setCaret(7)
        #expect(editor.key(event(.arrowDown)) == .moved)
        #expect(editor.line == 2 && editor.field.cursor == 2)
        #expect(editor.key(event(.arrowDown)) == .moved)
        #expect(editor.line == 3 && editor.field.cursor == 8)
        #expect(editor.key(event(.arrowDown)) == .kept)
        #expect(editor.field.cursor == 9)
        #expect(editor.key(event(.arrowUp, Mods(cmd: true))) == .moved)
        #expect(editor.line == 1)
        #expect(editor.key(event(.end, Mods(ctrl: true))) == .moved)
        #expect(editor.line == 3)
        #expect(editor.key(event(.home, Mods(ctrl: true))) == .moved)
        editor.field.setCaret(0)
        #expect(editor.key(event(.arrowLeft)) == .pass)
        editor.place(line: 2, column: 0)
        #expect(editor.key(event(.arrowLeft)) == .moved)
        #expect(editor.line == 1 && editor.field.cursor == 8)
        #expect(editor.key(event(.arrowRight)) == .moved)
        #expect(editor.line == 2 && editor.field.cursor == 0)
        #expect(editor.key(event(.arrowDown, Mods(shift: true))) == .pass)
        editor.field.preedit = ("かん", nil)
        #expect(editor.key(event(.enter)) == .pass)
        #expect(editor.key(event(.escape)) == .pass)
    }

    @Test func undoCoalescesTypingPerLineAndRedoRestores() throws {
        var editor = try edit("a\nb\n")
        editor.field.setCaret(1)
        for ch in ["x", "y"] {
            editor.field.insert(ch)
            let synced = editor.sync()
            #expect(synced)
        }
        #expect(editor.key(event(.enter)) == .changed)
        editor.field.insert("z")
        let synced = editor.sync()
        #expect(synced && editor.text == "axy\nz\nb\n")
        #expect(editor.key(event(.text("z"))) == .pass)
        for expected in ["axy\n\nb\n", "axy\nb\n", "a\nb\n"] {
            #expect(editor.key(event(.command("z"))) == .changed)
            #expect(editor.text == expected)
        }
        #expect(editor.key(event(.command("z"))) == .kept)
        #expect(editor.key(event(.command("z"), Mods(shift: true))) == .changed)
        #expect(editor.text == "axy\nb\n")
    }

    @Test func pasteAndPlacePreserveTabsAndLineEndings() throws {
        var editor = try edit("a\r\nb\r\n")
        editor.field.setCaret(1)
        let normal = editor.paste("one line")
        #expect(!normal)
        let multi = editor.paste("\txy\n日\r\n2")
        #expect(multi && editor.text == "a\txy\r\n日\r\n2\r\nb\r\n")
        #expect(editor.line == 3 && editor.field.cursor == 1)
        editor.place(line: 1, column: 2)
        #expect(editor.field.cursor == 1)
        editor.place(line: 1, column: 3)
        #expect(editor.field.cursor == 2)
        editor.place(line: 2, column: .infinity)
        #expect(editor.field.cursor == 0)
        editor.field.multiline = true
        editor.field.insert("a\nβ")
        let synced = editor.sync()
        #expect(synced && editor.text == "a\txy\r\na\r\nβ日\r\n2\r\nb\r\n")
        #expect(editor.line == 3 && editor.field.cursor == 2)
    }

    @Test func indentInfersTabsOrClampedSpaceWidth() throws {
        for (text, expected) in [("\ta\n\tb\n", "\t\ta\n\tb\n"), ("  a\n  b", "    a\n  b"),
                                 (" a\n b\n", "   a\n b\n"), ("a\nb\n", "    a\nb\n")] {
            var editor = try edit(text)
            #expect(editor.key(event(.tab)) == .changed)
            #expect(editor.text == expected)
            #expect(editor.key(event(.tab, Mods(shift: true))) == .changed)
            #expect(editor.text == text)
        }
    }
}

import Testing
@testable import Rune

@Suite("Native text command dispatch")
struct EditCommandParityTests {
    @Test("Selector spelling distinguishes movement from edit and viewport commands")
    func parsing() {
        for name in [
            "moveForward", "moveBackward", "moveLeft", "moveRight", "moveUp", "moveDown",
            "moveWordForward", "moveWordBackward", "moveWordLeft", "moveWordRight",
            "moveToBeginningOfLine", "moveToEndOfLine", "moveToLeftEndOfLine", "moveToRightEndOfLine",
            "moveToBeginningOfParagraph", "moveToEndOfParagraph", "moveToBeginningOfDocument",
            "moveToEndOfDocument", "pageUp", "pageDown"
        ] {
            #expect(EditCmd.fromMacosSelector(name + ":")?.moveExtend == false)
            #expect(EditCmd.fromMacosSelector(name + "AndModifySelection:")?.moveExtend == true)
        }
        for name in ["moveParagraphBackward", "moveParagraphForward"] {
            #expect(EditCmd.fromMacosSelector(name + ":") == nil)
            #expect(EditCmd.fromMacosSelector(name + "AndModifySelection:")?.moveExtend == true)
        }
        for name in [
            "deleteBackward", "deleteForward", "deleteBackwardByDecomposingPreviousCharacter",
            "deleteWordForward", "deleteWordBackward", "deleteToBeginningOfLine", "deleteToEndOfLine",
            "deleteToBeginningOfParagraph", "deleteToEndOfParagraph", "transpose", "yank", "selectAll",
            "selectParagraph", "selectWord", "selectLine", "insertNewline", "insertParagraphSeparator",
            "insertNewlineIgnoringFieldEditor", "insertLineBreak", "insertTab", "insertTabIgnoringFieldEditor",
            "insertBacktab"
        ] {
            #expect(EditCmd.fromMacosSelector(name + ":") != nil)
            #expect(EditCmd.fromMacosSelector(name + "AndModifySelection:") == nil)
        }
        for name in ["noop:", "scrollPageUp:", "cancelOperation:", "moveRight", "missing:"] {
            #expect(EditCmd.fromMacosSelector(name) == nil)
        }
        let ignored = KeyCommands.fromMacosSelectors(["", "noop:"])
        #expect(ignored.isEmpty && !ignored.fromSelector)
        let unknown = KeyCommands.fromMacosSelectors(["scrollPageDown:"])
        #expect(!unknown.isEmpty && unknown.cmds.isEmpty)
        #expect(unknown.dispatch(for: .text("ƒ")) == .suppressText)
        let macro = KeyCommands.fromMacosSelectors(["moveRight:", "noop:", "deleteBackward:", "insertParagraphSeparator:"])
        #expect(macro.cmds == [.moveRight(extend: false), .deleteBackward, .insertNewline])
        #expect(macro.dispatch(for: .enter) == .runCommands)
        #expect(KeyCommands.fromMacosSelectors(["insertNewline:"]).dispatch(for: .enter) == .normalKey)
    }

    @Test("Kill and yank keep words and trailing newlines separate from clipboard contents")
    func killAndYank() {
        var edit = TextEdit("alpha beta\ngamma", multiline: true)
        var kill = ""
        edit.setCaret(0)
        edit.applyCommand(.moveWordForward(extend: false), platform: .mac)
        #expect(edit.cursor == 5)
        edit.applyCommand(.moveWordForward(extend: true), platform: .mac)
        #expect(edit.selectedText == " beta")
        edit.applyCommand(.moveWordBackward(extend: false), platform: .mac)
        #expect(edit.cursor == 5 && !edit.hasSelection)
        edit.applyCommand(.deleteWordForward, killBuffer: &kill, platform: .mac)
        #expect(edit.text == "alpha\ngamma" && kill == " beta")
        edit.applyCommand(.yank, killBuffer: &kill)
        #expect(edit.text == "alpha beta\ngamma")
        edit.applyCommand(.deleteToEndOfParagraph, killBuffer: &kill)
        #expect(edit.text == "alpha betagamma" && kill == "\n")
        edit.applyCommand(.yank, killBuffer: &kill)
        edit.applyCommand(.deleteToEndOfLine, killBuffer: &kill)
        #expect(edit.text == "alpha beta\n" && kill == "gamma")
    }

    @Test("An edit invalidates the previous layout for subsequent selector actions")
    func macro() {
        var edit = TextEdit("one two\nthree four", multiline: true)
        var kill = ""
        edit.applyCommands([.moveToBeginningOfParagraph(extend: false), .deleteWordForward,
                            .moveToEndOfDocument(extend: false), .yank], killBuffer: &kill, platform: .mac)
        #expect(edit.text == "one two\n fourthree" && kill == "three")
        edit.setCaret(7)
        edit.applyCommand(.moveParagraphForward(extend: true))
        #expect(edit.selectedText == "\n fourthree")
        edit.applyCommand(.moveToBeginningOfParagraph(extend: false))
        edit.applyCommand(.moveParagraphBackward(extend: true))
        #expect(edit.selectedText == "one two\n")
    }

    @Test("Transpose swaps whole graphemes and keeps hard breaks and pills intact")
    func transpose() {
        var edit = TextEdit("abc\nde", multiline: true)
        edit.setCaret(1)
        edit.applyCommand(.transpose)
        #expect(edit.text == "bac\nde" && edit.cursor == 2)
        edit.setCaret(3)
        edit.applyCommand(.transpose)
        #expect(edit.text == "bca\nde" && edit.cursor == 3)
        edit.setCaret(4)
        edit.applyCommand(.transpose)
        #expect(edit.text == "bca\nde")
        edit.setCaret(6)
        edit.applyCommand(.transpose)
        #expect(edit.text == "bca\ned")
        edit.undo()
        #expect(edit.text == "bca\nde")
        for grapheme in ["e\u{301}", "👨‍👩‍👧", "🏁"] {
            var unicode = TextEdit(grapheme + "x")
            unicode.setCaret(grapheme.utf8.count)
            unicode.applyCommand(.transpose)
            #expect(unicode.text == "x" + grapheme)
        }
        var pill = TextEdit.fromRichParts(text: "a@ada", richMarks: [RichMarkRange(1..<5, .pill("Ada"))])
        pill.setCaret(1)
        pill.applyCommand(.transpose)
        #expect(pill.text == "a@ada")
    }

    @Test("Page moves retain column and neighboring carets move independently")
    func pageAndMultipleCarets() {
        var edit = TextEdit("l0\nl1\nl2\nl3\nl4\nl5", multiline: true)
        edit.setCaret(1)
        edit.applyCommand(.pageDown(extend: false), pageLines: 3)
        #expect(edit.cursor == 10)
        edit.applyCommand(.pageUp(extend: true), pageLines: 2)
        #expect(edit.anchor == 10 && edit.cursor == 4)
        edit.applyCommand(.pageUp(extend: false), pageLines: 10)
        #expect(edit.cursor == 0)

        var multi = TextEdit("alpha one\nbeta two\ngamma three", multiline: true)
        multi.setCaret(5)
        let addedSecond = multi.addCaret(14)
        let addedThird = multi.addCaret(24)
        #expect(addedSecond && addedThird)
        multi.applyCommand(.deleteToEndOfLine)
        #expect(multi.text == "alpha\nbeta\ngamma")
        #expect(multi.carets() == [.caret(5), .caret(10), .caret(16)])
        multi.applyCommand(.moveBackward(extend: false))
        #expect(multi.carets() == [.caret(4), .caret(9), .caret(15)])
        multi.applyCommand(.moveToBeginningOfDocument(extend: false))
        #expect(multi.carets() == [.caret(0)])
    }

    @Test("Read-only and masked fields preserve their editing and disclosure boundaries")
    func guardsAndSelection() {
        var edit = TextEdit("hello world")
        for byte in [0, 2, 5, 11] {
            edit.setCaret(byte)
            edit.applyCommands([.selectWord, .deleteBackward], readOnly: true)
            #expect(edit.selectedText == (byte == 11 ? "world" : "hello"))
        }
        var pill = TextEdit.fromRichParts(text: "hi @ada next", richMarks: [RichMarkRange(3..<7, .pill("Ada"))])
        pill.setCaret(3)
        pill.applyCommand(.selectWord)
        #expect(pill.selectedUTF8Range == 3..<7)
        var secure = TextEdit("alpha beta")
        secure.isSecure = true
        secure.setCaret(2)
        secure.applyCommand(.selectWord)
        #expect(secure.selectedUTF8Range == 0..<10)
        var kill = "safe"
        secure.applyCommand(.deleteWordBackward, killBuffer: &kill)
        #expect(secure.text == "" && kill == "safe")
        secure.applyCommand(.yank, killBuffer: &kill)
        #expect(secure.text == "safe" && secure.historyLen().undo == 0)
    }

    @MainActor
    @Test("App handlers see original native events before selector fallback")
    func nativeFallback() {
        struct State { var edit = TextEdit("hello world"); var seen: [KeyEvent] = [] }
        let runtime = Runtime(state: State(), viewport: Vec2(300, 50)) { _, _ in
            textInput(key: "i", \State.edit).sizeFull().autofocus(true).onInputKey { state, key, _ in
                state.seen.append(key)
                return state.seen.count == 1
            }
        }
        runtime.setKeyPlatform(.mac)
        _ = runtime.frame(at: 0)
        let event = KeyEvent(key: .text("ƒ"), mods: Mods(alt: true))
        let commands = KeyCommands.fromMacosSelectors(["deleteWordBackward:"])
        #expect(runtime.keyDown(event, editingCommands: commands, at: 0.01))
        #expect(runtime.state.edit.text == "hello world")
        #expect(runtime.keyDown(event, editingCommands: commands, at: 0.02))
        #expect(runtime.state.edit.text == "hello ")
        #expect(runtime.keyDown(event, editingCommands: .fromMacosSelectors(["scrollPageUp:"]), at: 0.03))
        #expect(runtime.state.edit.text == "hello ")
        #expect(runtime.keyDown(event, editingCommands: .fromMacosSelectors(["yank:"]), at: 0.04))
        #expect(runtime.state.edit.text == "hello world")
        #expect(runtime.state.seen == Array(repeating: event, count: 4))
    }
}

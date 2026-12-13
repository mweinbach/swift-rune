import Testing
@testable import Rune

@Suite("DefaultKeyBinding.dict text commands")
struct MacOSKeyBindingTests {
    @Test func wordMotionDeletionAndSelection() {
        var edit = TextEdit("alpha beta")
        edit.setCursor(utf8Offset: 0)
        func apply(_ names: [String], readOnly: Bool = false) -> TextEdit.EditOutcome {
            edit.applyMacOSCommands(names.compactMap(MacOSKeyBindings.key), layout: nil, textSystem: nil,
                                    pixelScale: 1, readOnly: readOnly)
        }
        #expect(apply(["moveWordForward:"]) == .navigation)
        // Word movement can stop before or after the intervening space on different hosts.
        let end = edit.cursor
        #expect((5...6).contains(end))
        #expect(apply(["moveWordBackwardAndModifySelection:"]) == .navigation)
        #expect(edit.selectedUTF8Range == 0..<end)
        #expect(apply(["deleteWordBackward:"], readOnly: true) == .ignored)
        #expect(edit.text == "alpha beta")
        #expect(apply(["deleteWordBackward:", "moveForward:"]) == .modified)
        let remaining = String("alpha beta".dropFirst(end))
        #expect(edit.text == remaining)
        #expect(edit.cursor == 1)
        #expect(apply(["deleteWordForward:"]) == .modified)
        #expect(edit.text == String(remaining.prefix(1)))
    }

    @Test func bindingsOnlyOverrideKnownEditCommands() {
        for selector in ["noop:", "cancelOperation:", "scrollPageUp:", "deleteWordBackwardAndModifySelection:", "moveLeft"] {
            #expect(MacOSKeyBindings.key(for: selector) == nil)
        }
        #expect(MacOSKeyBindings.key(for: "moveToEndOfLineAndModifySelection:") ==
            KeyEvent(key: .arrowRight, mods: Mods(shift: true, cmd: true)))
        #expect(MacOSKeyBindings.key(for: "moveToBeginningOfDocument:") ==
            KeyEvent(key: .arrowUp, mods: Mods(cmd: true)))
    }

    @Test func legacyEditingKeyProjectionPreservesMacroOrder() {
        let commands = KeyCommands.fromMacosSelectors([
            "moveWordForwardAndModifySelection:", "deleteBackwardByDecomposingPreviousCharacter:",
            "selectWord:", "deleteToEndOfParagraph:", "selectAll:"
        ])
        #expect(commands.cmds.compactMap(MacOSKeyBindings.legacyKey) == [
            KeyEvent(key: .arrowRight, mods: Mods(shift: true, alt: true)),
            KeyEvent(key: .backspace),
            KeyEvent(key: .delete, mods: Mods(cmd: true)),
            KeyEvent(key: .command("a"), mods: Mods(cmd: true))
        ])
    }

    @Test func focusedHandlersGetOriginalOptionChordBeforeEditing() throws {
        struct State { var edit = TextEdit("alpha beta"); var seen: [KeyEvent] = [] }
        let rt = Runtime(state: State(), viewport: Vec2(240, 50)) { _, _ in
            textInput(key: "field", \State.edit).sizeFull().onInputKey { state, key, _ in
                state.seen.append(key)
                return state.seen.count == 1
            }
        }
        _ = rt.frame(at: 0)
        rt.update(at: 0.1) { state, tx in state.edit.setCursor(utf8Offset: 0); tx.focus("field") }
        _ = rt.frame(at: 0.1)
        let key = KeyEvent(key: .text("ƒ"), mods: Mods(alt: true))
        let commands = [try #require(MacOSKeyBindings.key(for: "moveWordForward:"))]
        #expect(rt.keyDown(key, editingCommands: commands, at: 0.2))
        #expect(rt.state.edit.cursor == 0)
        #expect(rt.keyDown(key, editingCommands: commands, at: 0.3))
        #expect((5...6).contains(rt.state.edit.cursor))
        #expect(rt.state.seen == [key, key])
        #expect(rt.state.edit.text == "alpha beta")
    }
}

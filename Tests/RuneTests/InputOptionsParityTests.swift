import Testing
@testable import Rune

@Suite("Input controls and edit options")
@MainActor
struct InputOptionsParityTests {
    @Test("Length budgets count scalars or UTF-16 without splitting graphemes")
    func inputBudget() {
        let family = "👨‍👩‍👧‍👦"
        let value = "e\u{301}" + family
        #expect(LengthUnit.chars.measure(value) == 9)
        #expect(LengthUnit.utf16.measure(value) == 13)
        var edit = TextEdit("").withInputBudget(.utf16(12))
        edit.insertUser(value)
        #expect(edit.text == "e\u{301}")
        edit.setSelection(anchor: 0, focus: edit.cursor)
        edit.paste(family + "🚀")
        #expect(edit.text == family)
        edit.setPreedit("é😃")
        edit.commitPreedit("é😃")
        #expect(edit.text == family + "é")
        #expect(edit.cursor == (family + "é").utf8.count)
        edit.setSelection(anchor: 0, focus: edit.cursor)
        edit.inputBudget = .utf16(0)
        edit.insertUser("x")
        #expect(edit.text == family + "é")
        #expect(edit.selectedUTF8Range == 0..<edit.text.utf8.count)
    }

    @Test("User-only limits allow app insertions and share room across carets")
    func appAndMultiCaret() {
        var edit = TextEdit("abc", multiline: true).withInputBudget(.utf16User(5))
        let added = edit.addCaret(0)
        #expect(added)
        edit.insertUser("🚀")
        #expect(edit.text == "🚀abc")
        edit.insert("Z")
        #expect(edit.text == "🚀ZabcZ")
        edit.paste("q")
        #expect(edit.text == "🚀ZabcZ")
    }

    @Test("Newline fields reserve only the primary submit chord")
    func returnInsertsNewline() {
        var edit = TextEdit("hi", multiline: true).withReturnInsertsNewline()
        let result = edit.handleKey(KeyEvent(key: .enter))
        #expect(result == .modified)
        #expect(edit.text == "hi\n")
        let primary = KeyPlatform.current.isMac ? Mods(cmd: true) : Mods(ctrl: true)
        let submit = edit.handleKey(KeyEvent(key: .enter, mods: primary))
        #expect(submit == .submit)
        var chord = primary
        chord.shift = true
        let ignored = edit.handleKey(KeyEvent(key: .enter, mods: chord))
        #expect(ignored == .ignored)
        #expect(edit.text == "hi\n")
        edit.multiline = false
        let single = edit.handleKey(KeyEvent(key: .enter))
        #expect(single == .submit)
    }

    @Test("Field options are scoped across typing, paste and user callbacks")
    func mountedOverrides() {
        struct Model { var edit = TextEdit("", multiline: true).withInputBudget(.chars(20)) }
        let runtime = Runtime(state: Model(), viewport: Vec2(300, 80)) { _, _ in
            textInput(key: "i", \Model.edit).size(300, 80).autofocus(true)
                .returnInsertsNewline().inputBudget(.utf16User(4)).onInputKey { state, event, _ in
                    if event.key == .text("!") {
                        state.edit.insertUser("!!")
                        return true
                    }
                    return false
                }
        }
        _ = runtime.frame(at: 0)
        _ = runtime.keyDown(KeyEvent(key: .text("🚀")), at: 0.01)
        _ = runtime.keyDown(KeyEvent(key: .enter), at: 0.02)
        _ = runtime.keyDown(KeyEvent(key: .text("!")), at: 0.03)
        runtime.paste(ClipboardContent("p"), at: 0.04)
        #expect(runtime.state.edit.text == "🚀\n!")
        #expect(runtime.state.edit.inputBudget == .chars(20))
        #expect(!runtime.state.edit.returnInsertsNewline)
    }

    @Test("A disappearing editor is never recreated by a stale accessor")
    func optionalEditor() {
        struct Model { var active: TextEdit? = TextEdit("prior"); var writes = 0 }
        let runtime = Runtime(state: Model(), viewport: Vec2(200, 60)) { _, _ in
            textInput(key: "i", \Model.active).size(200, 60).autofocus(true)
                .onEditOpt(get: { $0.active }, set: { state, value in
                    state.writes += 1
                    state.active = value
                })
                .inputBudget(.chars(8)).onInputKey { state, _, _ in
                    state.active = nil
                    state.writes = 0
                    return false
                }
        }
        _ = runtime.frame(at: 0)
        _ = runtime.keyDown(KeyEvent(key: .text("x")), at: 0.01)
        runtime.paste(ClipboardContent("post"), at: 0.02)
        _ = runtime.frame(at: 0.03)
        #expect(runtime.state.active == nil)
        #expect(runtime.state.writes == 0)
        #expect(runtime.pasteTarget == nil)
    }

    @Test("A claimed press precedes focus, preserves selection and reports actual glyphs")
    func inputPress() throws {
        struct Model { var edit = TextEdit("abc"); var other = TextEdit("other"); var presses: [InputPress] = [] }
        var initial = Model()
        initial.edit.setSelection(anchor: 1, focus: 3)
        let runtime = Runtime(state: initial, viewport: Vec2(240, 100), pixelScale: 1) { _, _ in
            col().size(240, 100).children([
                textInput(key: "other", \Model.other).size(200, 32).autofocus(true),
                textInput(key: "i", \Model.edit).font(TextStyle(size: 20).lh(26)).size(200, 50)
                    .onInputPress { state, press, _ in
                        state.presses.append(press)
                        return !press.mods.alt
                    }
            ])
        }
        _ = runtime.frame(at: 0)
        let rect = try #require(runtime.element(byKey: "i")?.rect)
        let mods = Mods(shift: true, cmd: true)
        let inside = Vec2(rect[0] + 1, rect[1] + 10)
        let blank = Vec2(rect[0] + 170, rect[1] + 10)
        runtime.pointerDown(at: inside, mods: mods, at: 0.01)
        runtime.pointerUp(at: inside, mods: mods, at: 0.02)
        let first = try #require(runtime.state.presses.first)
        #expect(first.offset == 0 && first.glyphOffset == 0)
        #expect(first.mods == mods && first.clicks == 1 && !first.touch)
        #expect(first.point.window == inside)
        #expect(first.pointer.x == 1 && first.pointer.y == 10)
        runtime.touchDown(id: 9, at: blank, time: 0.04)
        #expect(runtime.state.presses.count == 1)
        runtime.touchUp(id: 9, at: blank, time: 0.05)
        #expect(runtime.state.presses.count == 2)
        let second = try #require(runtime.state.presses.last)
        #expect(second.offset == 3 && second.glyphOffset == nil && second.touch)
        #expect(runtime.focusedKey == "other")
        #expect(runtime.state.edit.selectedUTF8Range == 1..<3)
        runtime.pointerDown(at: inside, mods: Mods(alt: true), at: 0.1)
        runtime.pointerUp(at: inside, mods: Mods(alt: true), at: 0.11)
        #expect(runtime.focusedKey == "i")
        #expect(runtime.state.edit.cursor == 0 && !runtime.state.edit.hasSelection)
    }

    @Test("Secure presses never reveal byte locations")
    func secureInputPress() throws {
        struct Model { var edit = TextEdit("secret"); var press: InputPress? }
        let runtime = Runtime(state: Model(), viewport: Vec2(200, 60)) { _, _ in
            textInput(key: "i", \Model.edit).size(200, 60).secure().revealed()
                .onInputPress { state, press, _ in state.press = press; return true }
        }
        _ = runtime.frame(at: 0)
        runtime.pointerDown(at: Vec2(4, 10), at: 0.01)
        let press = try #require(runtime.state.press)
        #expect(press.offset == nil && press.glyphOffset == nil)
    }

    @Test("Double-click whitespace follows the nearest override and stays on its line")
    func trailingSpace() throws {
        let runtime = Runtime(state: (), viewport: Vec2(200, 120)) { _, _ in
            el().size(200, 120).trailingSpaceOnDoubleClick(false).children([
                text("first ").key("one").selectable(),
                text("second ").key("two").selectable().trailingSpaceOnDoubleClick()
            ])
        }
        _ = runtime.frame(at: 0)
        let one = try #require(runtime.flatNodes.first { $0.key == "one" })
        let two = try #require(runtime.flatNodes.first { $0.key == "two" })
        #expect(!runtime.trailingSpaceOnDoubleClickFor(one.index))
        #expect(runtime.trailingSpaceOnDoubleClickFor(two.index))
        #expect(SelectionMath.withTrailingSpaceIf(in: "one \t\ntwo", range: (0, 3), enabled: true).1 == 5)
        #expect(SelectionMath.withTrailingSpaceIf(in: "one \t\ntwo", range: (0, 3), enabled: false).1 == 3)
        #expect(SelectionMath.withTrailingSpaceIf(in: "one \t\ntwo", range: (3, 4), enabled: true).1 == 4)
    }

    @Test("Disabling a field menu preserves caret placement while suppressing popup hooks")
    func fieldMenus() throws {
        struct Model { var edit = TextEdit("hello"); var menus = 0 }
        for disabled in [true, false] {
            let runtime = Runtime(state: Model(), viewport: Vec2(200, 60)) { _, _ in
                let field = textInput(key: "i", \Model.edit).sizeFull().fieldMenu({ state, _, _ in
                    state.menus += 1
                    return PopupMenu().item("custom", "Custom")
                }, onPick: { _, _, _, _ in })
                return disabled ? field.withoutFieldMenu() : field
            }
            _ = runtime.frame(at: 0)
            let point = Vec2(1, 10)
            runtime.secondaryDown(at: point, at: 0.01)
            runtime.secondaryUp(at: point, at: 0.02)
            _ = runtime.frame(at: 0.03)
            #expect(runtime.focusedKey == "i")
            #expect(runtime.state.edit.cursor == 0)
            #expect(runtime.state.menus == (disabled ? 0 : 1))
            let pointerMenu = runtime.takePopup()
            #expect((pointerMenu == nil) == disabled)
            if !disabled { try runtime.resolvePopup(nil) }
            _ = runtime.keyDown(KeyEvent(key: .f(10), mods: Mods(shift: true)), at: 0.04)
            #expect(runtime.state.menus == (disabled ? 0 : 2))
            _ = runtime.frame(at: 0.05)
            let keyboardMenu = runtime.takePopup()
            #expect((keyboardMenu == nil) == disabled)
            if !disabled { try runtime.resolvePopup(nil) }
        }
    }

    @Test("An empty custom field menu commits its builder without falling back to a native menu")
    func emptyFieldMenu() {
        struct Model { var edit = TextEdit("hello"); var builds = 0; var picks = 0 }
        let runtime = Runtime(state: Model(), viewport: Vec2(200, 60)) { _, _ in
            textInput(key: "field", \Model.edit).sizeFull().fieldMenu({ state, _, _ in
                state.builds += 1
                return PopupMenu()
            }, onPick: { state, _, _, _ in state.picks += 1 })
        }
        _ = runtime.frame(at: 0)
        runtime.secondaryDown(at: Vec2(1, 10), at: 0.01)
        runtime.secondaryUp(at: Vec2(1, 10), at: 0.02)
        _ = runtime.frame(at: 0.03)
        #expect(runtime.state.builds == 1)
        #expect(runtime.focusedKey == "field" && runtime.state.edit.cursor == 0)
        #expect(runtime.takePopup() == nil)
        _ = runtime.keyDown(KeyEvent(key: .f(10), mods: Mods(shift: true)), at: 0.04)
        _ = runtime.frame(at: 0.05)
        #expect(runtime.state.builds == 2 && runtime.state.picks == 0)
        #expect(runtime.takePopup() == nil)
    }
}

import Testing
@testable import Rune

@MainActor
@Suite("Per-runtime keyboard conventions")
struct KeyPlatformParityTests {
    @Test("Transactions expose platform and resolve bindings without changing host defaults")
    func chords() {
        struct Model { var platform: KeyPlatform?; var chord = false; var binding = false }
        let chord = Chord(parsing: "mod+k")!
        let binding = Keybind<Void>.new("mod+k").on(.windows, "alt+k")
        let runtime = Runtime(state: Model(), viewport: Vec2(200, 80)) { _, _ in
            el().sizeFull().key("target").focusable().autofocus().onKey { state, event, tx in
                state.platform = tx.keyPlatform()
                state.chord = chord.matchesTx(event, tx)
                state.binding = binding.matchesTx(event, tx)
                return true
            }
        }
        #expect(Tx().keyPlatform() == .current)
        #expect(runtime.keyPlatform == .current)
        _ = runtime.frame(at: 0)
        let ctrl = KeyEvent(key: .text("k"), mods: Mods(ctrl: true))
        let logo = KeyEvent(key: .text("k"), mods: Mods(logo: true))
        for platform in [KeyPlatform.linux, .mac, .windows] {
            runtime.setKeyPlatform(platform)
            _ = runtime.keyDown(ctrl, at: 0.01)
            #expect(runtime.state.platform == platform)
            #expect(runtime.state.chord == (platform != .mac))
            #expect(runtime.state.binding == (platform == .linux))
            _ = runtime.keyDown(logo, at: 0.02)
            #expect(runtime.state.chord == (platform == .mac))
            #expect(runtime.state.binding == (platform == .mac))
            _ = runtime.keyDown(KeyEvent(key: .text("k"), mods: Mods(alt: true)), at: 0.03)
            #expect(runtime.state.binding == (platform == .windows))
            #expect(chord.matches(ctrl) == (KeyPlatform.current != .mac))
        }
    }

    @Test("Platform-aware fields handle Control bindings, option words, selection, copy and redo")
    func editing() {
        struct Model { var edit = TextEdit("hello world") }
        let runtime = Runtime(state: Model(), viewport: Vec2(300, 50)) { _, _ in
            textInput(key: "i", \Model.edit).sizeFull().autofocus(true)
        }
        _ = runtime.frame(at: 0)
        var t: Double = 0
        func press(_ key: Key, _ mods: Mods) {
            t += 0.1
            _ = runtime.keyDown(KeyEvent(key: key, mods: mods), at: t)
        }
        let ctrl = Mods(ctrl: true), logo = Mods(logo: true)
        runtime.setKeyPlatform(.mac)
        press(.text("a"), ctrl)
        #expect(runtime.state.edit.cursor == 0)
        press(.arrowRight, Mods(alt: true))
        #expect(runtime.state.edit.cursor == 5)
        press(.arrowRight, ctrl)
        #expect(runtime.state.edit.cursor == 6)
        press(.arrowRight, logo)
        #expect(runtime.state.edit.cursor == 11)
        press(.text("a"), logo)
        #expect(runtime.state.edit.selectedText == "hello world")
        press(.text("c"), ctrl)
        #expect(runtime.takeCopyRequest() == nil)
        press(.text("c"), logo)
        #expect(runtime.takeCopyRequest() == "hello world")
        press(.text("x"), logo)
        #expect(runtime.state.edit.text.isEmpty)
        press(.text("z"), logo)
        press(.text("y"), logo)
        #expect(runtime.state.edit.text == "hello world")
        press(.text("Z"), Mods(shift: true, logo: true))
        #expect(runtime.state.edit.text.isEmpty)

        runtime.setKeyPlatform(.linux)
        press(.text("z"), ctrl)
        press(.home, .none)
        press(.arrowRight, ctrl)
        #expect(runtime.state.edit.cursor == 6)
        press(.arrowLeft, ctrl)
        #expect(runtime.state.edit.cursor == 0)
        press(.text("k"), ctrl)
        #expect(runtime.state.edit.text == "hello world")
        press(.command("a"), logo)
        #expect(!runtime.state.edit.hasSelection)
        press(.text("a"), ctrl)
        #expect(runtime.state.edit.selectedUTF8Range == 0..<11)
        press(.text("x"), ctrl)
        press(.text("z"), ctrl)
        press(.text("y"), ctrl)
        #expect(runtime.state.edit.text == "")
    }

    @Test("System shortcut classification keeps modifier combinations distinct from typing")
    func classifier() {
        let ctrlA = KeyEvent(key: .text("a"), mods: Mods(ctrl: true))
        #expect(ctrlA.controlBindingOn(.mac) == "a")
        #expect(ctrlA.controlBindingOn(.linux) == nil)
        #expect(ctrlA.editCommandOn(.linux) == "a")
        #expect(ctrlA.editCommandOn(.mac) == nil)
        let paste = KeyEvent(key: .insert, mods: Mods(shift: true))
        #expect(paste.editCommandOn(.linux) == "v" && paste.editCommandOn(.mac) == nil)
        #expect(KeyEvent(key: .text("v"), mods: Mods(shift: true, ctrl: true)).editCommandOn(.windows) == nil)
        #expect(KeyEvent(key: .text("z"), mods: Mods(shift: true, logo: true)).editCommandOn(.mac) == "z")
        var edit = TextEdit("hello world")
        edit.setCaret(0)
        edit.keyInReadOnlyOn(KeyEvent(key: .arrowRight, mods: Mods(ctrl: true)), platform: .linux)
        #expect(edit.cursor == 6)
        edit.keyInReadOnlyOn(KeyEvent(key: .text("x")), platform: .linux)
        #expect(edit.text == "hello world")
        edit.keyInOn(KeyEvent(key: .text("€"), mods: Mods(ctrl: true, alt: true)), platform: .windows)
        #expect(edit.text == "hello €world")
    }
}

@testable import Rune
import RuneKit
import Testing

@MainActor
struct TextAreaKeyIntegrationTests {
    private struct Composer {
        var draft = TextEdit("Hello", multiline: true)
        var override: Bool? = true
        var blocked: [Key] = []
        var disabled = false
        var events: [String] = []
        var changes: [String] = []
        var submits: [String] = []
        var fallback = 0
    }

    @MainActor
    private final class Driver {
        let rt: Runtime<Composer>
        var time = 0.0

        init(_ app: Composer = Composer()) {
            let kit = Kit.neutral(dark: true)
            rt = Runtime(state: app, viewport: Vec2(360, 210)) { state, _ in
                var area = TextArea(key: "composer", \Composer.draft).rows(3)
                    .onChange { state, text, _ in state.changes.append(text) }
                    .onSubmit { state, text, _ in state.submits.append(text) }
                    .onKeyPreview { state, event, _ in
                        state.events.append("preview")
                        return state.blocked.contains(event.key)
                    }
                    .onKey { state, _, _ in
                        state.events.append("input")
                        return false
                    }
                if let flag = state.override { area = area.returnInsertsNewline(flag) }
                let button = Button<Composer>("Default").onPress { $0.fallback += 1 }.build(kit)
                return col().sizeFull().child(area.disabled(state.disabled).build(kit))
                    .child(button.defaultButton())
            }
            tick()
            rt.update { _, tx in tx.focus("composer-input") }
            tick()
        }

        func tick() {
            time += 1 / 60
            _ = rt.frame(at: time)
        }

        func key(_ key: Key = .enter, mods: Mods = Mods(), repeated: Bool = false) {
            _ = rt.keyDown(KeyEvent(key: key, mods: mods), isRepeat: repeated, at: time)
            tick()
        }
    }

    private var primary: Mods { KeyPlatform.current.isMac ? Mods(cmd: true) : Mods(ctrl: true) }

    @Test func returnRepeatsInsertAndOnlyPrimaryReturnSubmits() {
        let d = Driver()
        d.key()
        d.key(repeated: true)
        #expect(d.rt.state.draft.text == "Hello\n\n")
        #expect(d.rt.state.changes == ["Hello\n", "Hello\n\n"])
        #expect(d.rt.state.submits.isEmpty)
        d.key(mods: primary)
        d.key(mods: primary, repeated: true)
        #expect(d.rt.state.submits == ["Hello\n\n"])
        #expect(d.rt.state.changes.count == 2)
        #expect(d.rt.state.fallback == 0)
    }

    @Test func compositionOwnsBothReturnChordsUntilCommit() {
        let d = Driver()
        _ = d.rt.ime(.preedit(ImePreedit(text: "kanji", cursorUTF8: 0..<5)), at: d.time)
        d.tick()
        #expect(d.rt.state.draft.isComposing)
        d.key()
        d.key(mods: primary)
        #expect(d.rt.state.draft.text == "Hello")
        #expect(d.rt.state.draft.isComposing)
        #expect(d.rt.state.submits.isEmpty && d.rt.state.changes.isEmpty)
        _ = d.rt.ime(.commit("漢字"), at: d.time)
        d.tick()
        #expect(d.rt.state.draft.text == "Hello漢字")
        d.key()
        #expect(d.rt.state.draft.text == "Hello漢字\n")
        #expect(d.rt.state.submits.isEmpty)
    }

    @Test func removingAndReplacingAViewOverrideRetainsTheModelSetting() {
        let d = Driver()
        d.rt.update { state, _ in state.override = nil }
        d.tick()
        d.key()
        #expect(d.rt.state.submits == ["Hello"])
        #expect(!d.rt.state.draft.returnInsertsNewline)
        d.rt.update { state, _ in
            state.draft = TextEdit("Document", multiline: true).withReturnInsertsNewline()
        }
        d.tick()
        d.key()
        #expect(d.rt.state.draft.text == "Document\n")
        d.rt.update { state, _ in state.override = false }
        d.tick()
        d.key()
        #expect(d.rt.state.submits == ["Hello", "Document\n"])
        #expect(d.rt.state.draft.returnInsertsNewline)
    }

    @Test func previewCanInterceptNavigationSubmitAndFocusBeforeTheEditor() {
        var app = Composer(draft: TextEdit("first\nsecond", multiline: true), override: nil)
        app.draft.setSelection(anchor: 2, focus: 2)
        app.blocked = [.arrowUp, .arrowDown, .tab, .enter]
        let d = Driver(app)
        for key: Key in [.arrowUp, .arrowDown, .tab, .enter] { d.key(key) }
        #expect(d.rt.state.events == Array(repeating: "preview", count: 4))
        #expect(d.rt.state.draft.text == "first\nsecond")
        #expect(d.rt.state.draft.cursor == 2)
        #expect(d.rt.state.draft.focused)
        #expect(d.rt.state.submits.isEmpty && d.rt.state.fallback == 0)
        d.key(.text("!"))
        #expect(d.rt.state.events.suffix(2) == ["preview", "input"])
        #expect(d.rt.state.draft.text == "fi!rst\nsecond")
        d.rt.update { state, _ in state.blocked.removeAll() }
        d.tick()
        d.key(.arrowDown)
        #expect(d.rt.state.events.suffix(2) == ["preview", "input"])
        #expect(d.rt.state.draft.cursor > 6)
        d.rt.update { state, _ in
            state.disabled = true
            state.events = []
        }
        d.tick()
        d.key(.text("x"))
        #expect(d.rt.state.events.isEmpty)
        #expect(d.rt.state.draft.text == "fi!rst\nsecond")
    }
}

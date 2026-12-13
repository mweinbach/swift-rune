import Testing
@testable import Rune

@MainActor
@Suite("Window menu shortcut routing")
struct MenuShortcutRoutingTests {
    private struct State {
        var field = TextEdit()
        var events: [String] = []
        var consume = ""
        var obscure = false
        var disableTop = false
    }

    private func runtime() -> Runtime<State> {
        let rt = Runtime(state: State(), viewport: Vec2(600, 360)) { app, _ in
            func hook(_ name: String) -> (inout State, KeyEvent, inout Tx) -> Bool {
                { state, _, tx in
                    state.events.append(name)
                    return state.consume == name
                }
            }
            let first: El<State> = col().key("first").onMenuShortcut(hook("first"))
                .onMenuShortcutFallback(hook("first-fallback"))
                .child(el().key("button").size(80, 24).focusable().label("Button")
                    .onKey(hook("focused")))
                .child(textInput(key: "editor", \State.field).size(160, 24).label("Editor").singleLine())
            let second: El<State> = el().key("last").size(120, 36).inert(app.disableTop)
                .onMenuShortcutHandler(KeyHandler(hook("last")))
                .onMenuShortcutFallbackHandler(KeyHandler(hook("last-fallback")))
            var root: El<State> = col().sizeFull().child(first).child(second)
            if app.obscure {
                let modal: El<State> = col().key("modal").size(180, 110).modal()
                    .child(el().key("inside").size(80, 24).label("Inside").focusable())
                root = root.child(modal)
            }
            return root
        }
        rt.setFullKeyboardAccess(true)
        rt.setSystemReducedMotion(true)
        rt.onKeyCapture = { state, _, _ in
            state.events.append("capture")
            return state.consume == "capture"
        }
        rt.globalOnKey = { state, _, _ in
            state.events.append("app")
            return state.consume == "app"
        }
        rt.frame(at: 0)
        return rt
    }

    @Test func captureControlAndApplicationPrecedeFallback() {
        let rt = runtime()
        let key = KeyEvent(key: .f(9))
        let rows = [
            ("capture", ["capture"]),
            ("first", ["capture", "first"]),
            ("focused", ["capture", "first", "focused"]),
            ("app", ["capture", "first", "focused", "app"]),
            ("first-fallback", ["capture", "first", "focused", "app", "first-fallback"])
        ]
        for (i, row) in rows.enumerated() {
            let now = Double(i + 1) * 0.2
            rt.update(at: now) { state, tx in
                state.events = []
                state.consume = row.0
                tx.focus("button", ring: true)
            }
            rt.frame(at: now)
            #expect(rt.keyDown(key, at: now + 0.01))
            #expect(rt.state.events == row.1)
        }
        rt.update(at: 1.4) { state, _ in state.events = [] }
        rt.frame(at: 1.4)
        _ = rt.keyDown(key, isRepeat: true, at: 1.41)
        #expect(rt.state.events == ["capture", "focused", "app"])
    }

    @Test func lastReachableBarWinsWhenFocusIsOutside() {
        let rt = runtime()
        let event = KeyEvent(key: .f(9))
        rt.update(at: 0.1) { state, tx in
            state.consume = "last-fallback"
            tx.blur()
        }
        rt.frame(at: 0.1)
        #expect(rt.keyDown(event, at: 0.11))
        #expect(rt.state.events == ["capture", "last", "app", "last-fallback"])
        rt.update(at: 0.2) { state, _ in
            state.events = []
            state.disableTop = true
            state.consume = "first"
        }
        rt.frame(at: 0.2)
        #expect(rt.keyDown(event, at: 0.21))
        #expect(rt.state.events == ["capture", "first"])
        rt.update(at: 0.3) { state, tx in
            state.events = []
            state.disableTop = false
            state.obscure = true
            tx.focus("inside", ring: true)
        }
        rt.frame(at: 0.3)
        _ = rt.keyDown(event, at: 0.31)
        #expect(!rt.state.events.contains { $0.contains("first") || $0.contains("last") })
    }

    @Test func compositionSuppressesBothMenuPasses() throws {
        let rt = runtime()
        rt.update(at: 0.04) { state, tx in
            state.consume = "first"
            tx.focus("editor", ring: true)
        }
        rt.frame(at: 0.04)
        _ = rt.ime(.preedit(ImePreedit(text: "か", cursorUTF8: 0..<3)), at: 0.05)
        try #require(rt.isAnyImeComposing)
        _ = rt.keyDown(KeyEvent(key: .f(9)), at: 0.06)
        #expect(!rt.state.events.contains { $0.contains("first") || $0.contains("last") })
    }

    @Test func handlerIdentityAndValueCopiesAreIndependent() {
        let handler = KeyHandler { (_: inout State, _: KeyEvent, _: inout Tx) in true }
        let base: El<State> = el().onMenuShortcutHandler(handler)
        let replacement = base.onMenuShortcutFallbackHandler(handler)
        #expect(base.handlers.menuKeys[.eager] === handler)
        #expect(base.handlers.menuKeys[.fallback] == nil)
        #expect(replacement.handlers.menuKeys[.fallback] === handler)
        #expect(replacement.handlers.menuKeys[.eager] === handler)
    }
}

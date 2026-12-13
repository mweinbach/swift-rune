import Testing
@testable import Rune

@MainActor
@Suite("Menu focus return policy")
struct MenuReturnFocusTests {
    private struct Model {
        var open = false
        var keyboardOnly = false
        var mount = true
    }

    private func fixture(_ state: Model = Model()) -> Runtime<Model> {
        let rt = Runtime(state: state, viewport: Vec2(360, 300)) { state, cx in
            cx.keyboardFocusOnly(state.keyboardOnly)
            var body: El<Model> = col().sizeFull()
                .child(el().key("outside").size(80, 32).focusable())
            if state.mount {
                body = body.child(row().key("options").focusGroup()
                    .child(el().key("first").size(80, 32).focusable())
                    .child(el().key("current").size(80, 32).focusable().focusSelected()))
                    .child(el().key("opt-in").size(80, 32).focusable().focusOnPress())
            }
            if state.open {
                body = body.child(col().key("panel").focusReturn("options")
                    .child(el().key("command").size(80, 32).focusable()))
            }
            return body
        }
        rt.setFullKeyboardAccess(true)
        rt.frame(at: 0)
        return rt
    }

    @Test func returnDoesNotOverrideExplicitFocusOrBlur() {
        var tx = Tx()
        tx.blur()
        tx.returnFocus("first", ring: true)
        #expect(tx.blurFocusRequested)
        #expect(tx.requestedFocusKey == nil)
        tx.focus("current", ring: true)
        tx.returnFocus("first", ring: false)
        #expect(tx.requestedFocusKey == "current")
        #expect(tx.requestedFocusVisible)
        #expect(!tx.focusAskedByReturn)
        #expect(!tx.keyboardFocusOnly())
    }

    @Test func closedPanelReturnsToSelectedDescendant() {
        let rt = fixture(Model(open: true))
        rt.update(at: 0.01) { _, tx in tx.focus("command", ring: true) }
        rt.frame(at: 0.02)
        #expect(rt.focusedKey == "command")
        rt.update(at: 0.03) { state, _ in state.open = false }
        rt.frame(at: 0.04)
        #expect(rt.focusedKey == "current")
        #expect(rt.focusVisible)
    }

    @Test func pointerReturnAndExplicitRequestOnNewlyMountedTarget() {
        for explicit in [false, true] {
            for key in ["first", "opt-in"] {
                let rt = fixture(Model(keyboardOnly: true, mount: false))
                rt.update(at: 0.01) { state, tx in
                    #expect(tx.keyboardFocusOnly())
                    state.mount = true
                    if explicit { tx.focus(key, ring: false) }
                    else { tx.returnFocus(key, ring: false) }
                }
                rt.frame(at: 0.02)
                #expect(rt.focusedKey == (explicit || key == "opt-in" ? key : nil))
            }
        }
    }

    @Test func settlingPreservesEnteredObserverState() {
        struct Hover { var reports: [Bool] = [] }
        let rt = Runtime(state: Hover(), viewport: Vec2(100, 100)) { _, _ in
            col().sizeFull().child(el().key("watch").size(60, 60)
                .onHoverChange { s, inside, _ in s.reports.append(inside) })
        }
        rt.frame(at: 0)
        rt.pointerMove(to: Vec2(20, 20), at: 0.01)
        rt.frame(at: 0.02)
        for i in 1...3 {
            rt.settleAll()
            rt.frame(at: 0.02 + Double(i) * 0.01)
        }
        #expect(rt.state.reports == [true])
        rt.pointerMove(to: Vec2(90, 90), at: 0.1)
        rt.frame(at: 0.11)
        #expect(rt.state.reports == [true, false])
    }

    @Test func secondaryTargetsThroughAnEmptyKeyLayer() {
        let rt = Runtime(state: 0, viewport: Vec2(100, 100)) { _, _ in
            col().sizeFull()
                .child(el().key("target").sizeFull().onSecondaryPress { s, _, _ in s += 1 })
                .child(el().key("commands").absolute(x: 0, y: 0).sizeFull()
                    .keyLayer { _, _, _ in false })
        }
        rt.frame(at: 0)
        rt.secondaryDown(at: Vec2(20, 30), at: 0.01)
        rt.secondaryUp(at: Vec2(20, 30), at: 0.02)
        rt.frame(at: 0.03)
        #expect(rt.state == 1)
    }
}

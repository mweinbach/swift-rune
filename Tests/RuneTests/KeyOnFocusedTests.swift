import Testing
@testable import Rune

@Suite("Focused element key ownership")
struct KeyOnFocusedTests {
    private struct State {
        var visits: [String] = []
        var field = TextEdit()
        mutating func visit(_ name: String, _ tx: Tx) -> Bool {
            visits.append(name + (tx.keyOnFocused() ? "*" : ""))
            return false
        }
    }

    @Test func directPreviewAndKeyOwnTheirTargetButAncestorsAndWindowDoNot() {
        let rt = Runtime<State>(state: State(), viewport: Vec2(180, 110)) { _, _ in
            col().key("parent").size(180, 110)
                .onKeyPreview { state, _, tx in state.visit("outerPreview", tx) }
                .onKey { state, _, tx in state.visit("outerKey", tx) }
                .child(el().key("leaf").focusable().autofocus().size(100, 30)
                    .onKeyPreview { state, _, tx in state.visit("preview", tx) }
                    .onKey { state, _, tx in state.visit("key", tx) })
                .child(textInput(key: "field", \State.field).size(120, 32)
                    .onKeyPreview { state, _, tx in state.visit("inputPreview", tx) }
                    .onInputKey { state, _, tx in state.visit("input", tx) })
        }
        rt.onKeyCapture = { state, _, tx in state.visit("capture", tx) }
        rt.globalOnKey = { state, _, tx in state.visit("window", tx) }
        rt.frame(at: 0)
        #expect(rt.focusedKey == "leaf")
        _ = rt.keyDown(KeyEvent(key: .text("k")), at: 0.01)
        #expect(rt.state.visits == ["capture", "outerPreview", "preview*", "key*", "outerKey", "window"])
        rt.update(at: 0.02) { state, tx in
            state.visits.removeAll()
            tx.focus("field")
        }
        rt.frame(at: 0.02)
        _ = rt.keyDown(KeyEvent(key: .arrowDown), at: 0.03)
        #expect(rt.state.visits.contains("inputPreview"))
        #expect(rt.state.visits.contains("input"))
        #expect(!rt.state.visits.contains { $0.hasSuffix("*") })
        #expect(!Tx().keyOnFocused())
    }

    @Test func keyLayerKnowsWhenItOwnsFocus() {
        let rt = Runtime<State>(state: State(), viewport: Vec2(180, 100)) { _, _ in
            col().key("layer").size(180, 100).focusable().autofocus()
                .keyLayer { state, _, tx in state.visit("layer", tx) }
                .child(el().key("leaf").size(100, 30).focusable())
        }
        rt.frame(at: 0)
        _ = rt.keyDown(KeyEvent(key: .text("k")), at: 0.1)
        #expect(rt.state.visits == ["layer*"])
        rt.update(at: 0.2) { _, tx in tx.focus("leaf") }
        rt.frame(at: 0.2)
        _ = rt.keyDown(KeyEvent(key: .text("j")), at: 0.3)
        #expect(rt.state.visits == ["layer*", "layer"])
    }
}

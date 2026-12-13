import Testing
@testable import Rune

@MainActor
@Suite
struct FocusTargetParityTests {
    private struct Model { var edit = TextEdit("hello") }

    @Test func focusResolvesTheFirstShownEnabledDescendant() {
        let rt = Runtime(state: Model(), viewport: Vec2(320, 260)) { _, _ in
            col()
                .child(el().key("outside").size(10, 10).focusable())
                .child(col().key("pane")
                    .child(el().key("hidden").size(10, 10).opacity(0).focusable())
                    .child(row().disabled().child(el().key("locked").size(10, 10).focusable()))
                    .child(row().key("field").child(textInput(key: "editor", \.edit).size(160, 36)))
                    .child(el().key("button").size(10, 10).focusable()))
                .child(el().key("empty").size(10, 10))
                .child(el().key("after").size(10, 10).focusable())
        }
        _ = rt.frame(at: 0)
        rt.update { _, tx in tx.focus("pane") }
        _ = rt.frame(at: 0.1)
        #expect(rt.focusedKey == "editor")
        rt.update { _, tx in tx.focus("empty") }
        _ = rt.frame(at: 0.2)
        #expect(rt.focusedKey == "editor")
        rt.update { _, tx in tx.focus("outside") }
        _ = rt.frame(at: 0.3)
        #expect(rt.focusedKey == "outside")
        rt.update { _, tx in tx.focusWhenShown("field", ring: true) }
        _ = rt.frame(at: 0.4)
        #expect(rt.focusedKey == "editor" && !rt.focusWhenShownPending)
    }
}

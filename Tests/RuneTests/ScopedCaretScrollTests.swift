import RuneMotion
import Testing
@testable import Rune

@Suite("Viewport-local conditional reveals and caret follow")
struct ScopedCaretScrollTests {
    private struct Model {
        var edit = TextEdit("hello")
        var lead: Float = 40
    }

    private func panes() -> Runtime<Model> {
        Runtime(state: Model(), viewport: Vec2(320, 120)) { state, _ in
            let spring = Spring(duration: 0.4, bounce: 0)
            let left: El<Model> = col().key("left").size(160, 120).scrollY()
                .child(el().key("l0").size(160, state.lead).animateLayout(spring))
                .children((1..<12).map { el().key("l\($0)").size(160, 40) })
            let right: El<Model> = col().key("right").size(160, 120).scrollY()
                .child(el().key("r0").size(160, state.lead).animateLayout(spring))
                .child(textInput(key: "editor", \Model.edit).label("editor").wFull())
                .child(el().key("rTail").size(160, 400))
            return row().size(320, 120).child(left).child(right)
        }
    }

    private func anchor(_ viewport: String, _ key: String) -> ScrollKeep {
        ScrollKeep(path: key, viewport: viewport, was: 5, virtualRow: nil, hold: nil, explicit: true)
    }

    @Test func cancelOneViewportKeepsOtherRequests() {
        var requests = ScrollRequestsState()
        for viewport in ["a", "b"] {
            requests.arriveCapture(anchor(viewport, "caption"))
            requests.arriveReveal(ScrollRevealTarget(scope: nil, key: "row", viewport: viewport,
                                                      center: false, atEnd: false))
        }
        requests.stepCancel(viewport: "b")
        #expect(requests.keeps.map(\.viewport) == ["a"])
        #expect(requests.reveals.map(\.viewport) == ["a"])
    }

    @Test func visibleRevealLeavesACoastUntouchedAndCaretFocusIsLocal() throws {
        let rt = panes()
        _ = rt.frame(at: 0)
        rt.update { _, tx in tx.focus("editor") }
        _ = rt.frame(at: 0.005)
        rt.update { state, _ in state.lead = 64 }
        _ = rt.frame(at: 0.01)
        func path(_ key: String) throws -> String {
            try #require(rt.flatNodes.first { $0.key == key }?.path)
        }
        let left = try path("left")
        let right = try path("right")
        let value = rt.setPreciseScrollY(80, path: left)
        rt.scrollOffsets[left]?.y = value
        rt.slice2State.scrollModes[left] = .momentum(v: 240, hand: ScrollHand())
        // Keep the captured target absent in both panes, as in the Rust
        // fixture. A mounted target actively adjusts the viewport and can
        // legitimately complete a hold before the caret-follow event.
        rt.scrollRequestsState.arriveCapture(anchor(left, "item"))
        rt.scrollRequestsState.arriveCapture(anchor(right, "item"))
        rt.update { _, tx in tx.scrollCenterUnlessVisibleIn("left", "l3") }
        _ = rt.frame(at: 0.01)
        #expect((rt.slice2State.scrollModes[left]?.coast() ?? 0) > 200)
        #expect(rt.scrollRequestsState.keeps.count == 2)
        _ = rt.keyDown(KeyEvent(key: .text("!")), at: 0.01)
        _ = rt.frame(at: 0.01)
        #expect(rt.state.edit.text.contains("!"))
        #expect(rt.scrollRequestsState.keeps.map(\.viewport) == [left])
    }
}

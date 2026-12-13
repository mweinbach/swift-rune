import Testing
@testable import Rune

@Suite struct RetainedRegionAccessibilityTests {
    private struct Model {
        let region = RetainedRegion()
        var number = 0
        var read = false
    }

    @Test func newlyReadAccessibilityTracksLaterActivationAndDeactivation() {
        var views = 0
        let rt = Runtime(state: Model(), viewport: Vec2(220, 40), pixelScale: 1) { state, _ in
            views += 1
            return col().size(220, 40).child(
                el().key("host").size(220, 40).retained(state.region) { model, cx in
                    let suffix = model.read ? String(cx.a11yActive()) : "skip"
                    return text("\(model.number):\(suffix)").key("status")
                }
            )
        }
        func frame() -> String? {
            _ = rt.frame(at: 1.0 / 60)
            return rt.element(byKey: "status")?.text
        }
        func invalidate() {
            rt.updateRetained { model, tx in
                model.number += 1
                model.read = true
                tx.instant()
                model.region.invalidate()
            }
        }
        #expect(frame() == "0:skip")
        #expect(!rt.accessibilityActivity.reads.observed(in: rt.memo))
        invalidate()
        #expect(frame() == "1:false")
        #expect(views == 1 && rt.retainedStats().splices == 1 && rt.retainedStats().fallbacks == 0)
        #expect(rt.accessibilityActivity.reads.observed(in: rt.memo))
        rt.setAccessibilityActive(true)
        #expect(frame() == "1:true")
        #expect(views == 2)
        invalidate()
        #expect(frame() == "2:true")
        #expect(views == 2 && rt.retainedStats().splices == 2 && rt.retainedStats().fallbacks == 0)
        rt.setAccessibilityActive(false)
        #expect(frame() == "2:false")
        #expect(views == 3)
    }
}

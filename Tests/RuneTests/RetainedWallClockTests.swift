import Foundation
import Testing
import RuneMotion
@testable import Rune

@Suite("Wall wake replay across retained subtrees")
struct RetainedWallClockTests {
    @Test func splicedViewSharesTheEarliestDeadlineWithTheParent() throws {
        struct Model {
            let region = RetainedRegion()
            var active = false
        }
        let base = Date(timeIntervalSince1970: 1_768_435_200)
        var roots = 0
        let rt = Runtime(state: Model(), viewport: Vec2(320, 120), pixelScale: 1) { model, cx in
            roots += 1
            cx.wakeAtWallTime(base.addingTimeInterval(120))
            let host = model.region.view("host") { (state: Model, inner: inout Cx<Model>) in
                if state.active {
                    inner.wakeAtWallTime(base.addingTimeInterval(30))
                }
                return text(state.active ? "armed" : "idle").key("value").size(90, 20)
            }.size(100, 30)
            return col().key("root").sizeFull().child(host)
        }
        rt.setWallTime(base)
        _ = rt.frameStep(dt: 0)
        #expect(rt.wakeDeadline() == 120)
        rt.updateRetained { model, tx in
            model.active = true
            model.region.invalidate()
            tx.instant()
        }
        #expect(rt.nextCommitKind() == .retained)
        _ = rt.frameStep(dt: 5)
        #expect(rt.element(byKey: "value")?.text == "armed")
        #expect(roots == 1)
        #expect(rt.wakeDeadline() == 30)
        rt.setViewport(Vec2(321, 121))
        _ = rt.frameStep(dt: 5)
        #expect(rt.wakeDeadline() == 30)
    }

    @Test func animationSourcesExposeTheOriginalOrderingAndTheSwiftPresenter() {
        let names = AnimSource.names(.max)
        #expect(names == ["tracks", "growth", "scroll", "reveal", "loop",
                          "scale-settle", "video", "text-flight", "live", "virtual-fill",
                          "text-fill", "icon-anim", "shader-clock", "caret-pulse", "retained-present"])
        #expect(AnimSource.names(1 << 31).isEmpty)
    }
}

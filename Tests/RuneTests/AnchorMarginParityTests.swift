import Testing
@testable import Rune
import RuneMotion

@Suite("Anchor fit margins")
struct AnchorMarginParityTests {
    private func bounds(_ margin: Float?) -> [Float] {
        let rt = Runtime<Void>(state: (), viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
            var menu: El<Void> = col().key("m").minW(400).h(40)
                .anchoredFit("t", side: .bottom, gap: 2)
            if let margin { menu = menu.anchoredMargin(margin) }
            return col().size(300, 200)
                .child(el().key("t").absolute(x: 0, y: 0).size(40, 0))
                .child(menu)
        }
        _ = rt.frame(at: 0)
        return rt.element(byKey: "m")?.rect ?? []
    }

    @Test func defaultAndCustomMarginControlFitAndOrigin() {
        #expect(bounds(nil) == [8, 8, 284, 40])
        #expect(bounds(8) == bounds(nil))
        #expect(bounds(24) == [24, 24, 252, 40])
        #expect(bounds(0) == [0, 2, 300, 40])
    }

    @Test func bothDefiniteMinimumsClampAndRecoverOnResize() {
        let rt = Runtime<Void>(state: (), viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
            col().wFull().hFull()
                .child(el().key("target").absolute(x: 8, y: 8).size(40, 24))
                .child(col().key("surface").minW(400).minH(300)
                    .anchoredFit("target", side: .bottom, gap: 4))
        }
        _ = rt.frame(at: 0)
        // The main axis keeps half a point of clearance when flipping.
        #expect(rt.element(byKey: "surface")?.rect == [8, 36, 284, 155])
        rt.setViewport(Vec2(700, 500))
        _ = rt.frame(at: 0.1)
        #expect(rt.element(byKey: "surface")?.rect == [8, 36, 400, 300])
    }

    @Test func invalidMarginsHaveStableLayoutAndCanonicalStorage() {
        let root: El<Void> = el().anchored("t", side: .bottom)
        for value in [Float(-4), -0.0, -100] {
            #expect(root.anchoredMargin(value).anchor?.margin.bitPattern == Float.zero.bitPattern)
            #expect(bounds(value) == [0, 2, 300, 40])
        }
        for value in [Float.nan, .infinity, -.infinity] {
            #expect(root.anchoredMargin(value).anchor?.margin == 8)
            #expect(bounds(value) == [8, 8, 284, 40])
        }
        for huge in [Float(1000), .greatestFiniteMagnitude] {
            let rect = bounds(huge)
            #expect(rect.count == 4)
            #expect(rect.allSatisfy { $0.isFinite })
            #expect(rect[2] == 0)
        }
    }
}

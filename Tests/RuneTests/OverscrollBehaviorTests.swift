import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Axis-specific scroll boundaries")
struct OverscrollBehaviorTests {
    private func nested(_ behavior: OverscrollBehavior, contentHeight: Float = 500) -> Runtime<OverscrollBehavior> {
        let rt = Runtime(state: behavior, viewport: Vec2(220, 260)) { state, _ in
            let inner: El<OverscrollBehavior> = col().key("inner").size(200, 160).scrollY()
                .overscrollBehaviorY(state)
                .child(el().size(200, contentHeight).shrink(0))
            return col().key("outer").size(220, 260).scrollY()
                .child(col().size(220, 980).shrink(0).child(inner))
        }
        rt.setWheelGlide(false)
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func verticalWheelChainsOnlyWhenPermitted() {
        for behavior in [OverscrollBehavior.auto, .contain, .none] {
            for height: Float in [120, 500] {
                let rt = nested(behavior, contentHeight: height)
                if height > 160 {
                    rt.update { _, tx in tx.scrollToInstant("inner", x: 0, y: 340) }
                    _ = rt.frame(at: 0.02)
                }
                rt.wheelXY(50, 70, dx: 0, dy: -60, at: 0.5)
                _ = rt.frame(at: 0.51)
                #expect(rt.scrollOffset64(forKey: "outer").y == (behavior == .auto ? 60 : 0))
                #expect(rt.scrollOffset64(forKey: "inner").y == max(0, Double(height) - 160))
            }
        }
    }

    @Test func horizontalNotchesAndDiagonalTrackpadKeepTheirAxis() {
        for behavior in [OverscrollBehavior.auto, .contain, .none] {
            for width: Float in [200, 650] {
                let rt = Runtime(state: (), viewport: Vec2(240, 260)) { _, _ in
                    let strip: El<Void> = row().key("strip").size(240, 150).scrollX()
                        .overscrollBehaviorX(behavior).scrollXWheel()
                        .child(el().size(width, 150).shrink(0))
                    return col().key("outer").size(240, 260).scrollY()
                        .child(col().size(240, 900).shrink(0).child(strip))
                }
                rt.setWheelGlide(false)
                _ = rt.frame(at: 0)
                if width > 240 {
                    rt.update { _, tx in tx.scrollToInstant("strip", x: width - 240, y: 0) }
                    _ = rt.frame(at: 0.03)
                }
                rt.wheelEvent(WheelEvent(dx: 0, dy: -40, precise: false).at(25, 25), now: 0.1)
                _ = rt.frame(at: 0.11)
                #expect(rt.scrollOffset64(forKey: "outer").y == (behavior == .auto ? 40 : 0))
                #expect(rt.scrollOffset64(forKey: "strip").x == max(0, Double(width) - 240))
                rt.setTrackpadMomentum(true)
                rt.wheelEvent(WheelEvent(dx: -20, dy: -4).at(25, 25).phase(.began), now: 0.7)
                if width > 240 && behavior == .contain {
                    #expect(rt.scrollOffset64(forKey: "strip").x > 410)
                } else {
                    #expect(rt.scrollOffset64(forKey: "strip").x == max(0, Double(width) - 240))
                }
                rt.wheelEnded(now: 0.72)
            }
        }
    }

    @Test func phasedTrackpadStopsHereWithOptionalLocalStretch() {
        for behavior in [OverscrollBehavior.contain, .none] {
            let rt = nested(behavior)
            rt.setTrackpadMomentum(true)
            rt.wheelEvent(WheelEvent(dy: 60).at(45, 45).phase(.began), now: 0.05)
            let y = rt.scrollOffset64(forKey: "inner").y
            #expect(behavior == .contain ? y < -10 : y == 0)
            #expect(rt.scrollOffset64(forKey: "outer").y == 0)
            rt.wheelEnded(now: 0.08)
            for i in 1...120 { _ = rt.frame(at: 0.08 + Double(i) / 60) }
            #expect(rt.scrollOffset64(forKey: "inner").y == 0)
        }
    }

    private func plain(_ behavior: OverscrollBehavior) -> Runtime<Void> {
        let rt = Runtime(state: (), viewport: Vec2(200, 200)) { _, _ in
            col().size(200, 200).key("v").scrollXY().overscrollBehavior(behavior)
                .child(el().size(600, 600).shrink(0))
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func clampedTouchReversesImmediatelyAndFlingStopsAtTheWall() {
        for behavior in [OverscrollBehavior.contain, .none] {
            let rt = plain(behavior)
            rt.touchDown(id: 1, at: Vec2(90, 80), time: 0.01)
            rt.touchMove(id: 1, at: Vec2(90, 180), time: 0.1)
            if behavior == .contain {
                #expect(rt.scrollOffset64(forKey: "v").y < -20)
                rt.touchUp(id: 1, at: Vec2(90, 180), time: 0.12, cancelled: true)
                continue
            }
            #expect(rt.scrollOffset64(forKey: "v").y == 0)
            rt.touchMove(id: 1, at: Vec2(90, 150), time: 0.11)
            #expect(rt.scrollOffset64(forKey: "v").y == 30)
            rt.touchMove(id: 1, at: Vec2(90, 95), time: 0.12)
            rt.touchMove(id: 1, at: Vec2(90, 40), time: 0.13)
            rt.touchUp(id: 1, at: Vec2(90, 40), time: 0.135)
            for i in 1...90 {
                _ = rt.frame(at: 0.135 + Double(i) / 60)
                #expect((0...400).contains(rt.scrollOffset64(forKey: "v").y))
            }
            #expect(rt.scrollOffset64(forKey: "v").y == 400)
        }
    }

    @Test func anchorReflowRebasesClampedFingerOnBothAxes() throws {
        for horizontal in [false, true] {
            let rt = plain(.none)
            let index = try #require(rt.flatNodes.firstIndex { $0.key == "v" })
            let path = rt.flatNodes[index].path
            let id = rt.flatNodes[index].nodeId
            let axis = horizontal ? 0 : 1
            rt.slice2State.touchScroll = .dragging(id: id, origin: 0, horizontal: horizontal)
            let pos = rt.shiftScrollAnchor(path: path, horizontal: horizontal, delta: -40)
            #expect(pos[axis] == 0)
            #expect(rt.preciseScrollMax(path: path)[axis] == 360)
            rt.applyTouchEffects(TouchScrollMachine.step(&rt.slice2State.touchScroll,
                .move(id: id, d: -15)), at: 0.04)
            #expect(rt.preciseScrollOffset(path: path)[axis] == 15)
            rt.slice2State.touchScroll = .coasting(id: id, horizontal: horizontal)
            var offset = SIMD2<Double>.zero
            offset[axis] = 390
            rt.storePreciseScrollOffset(offset, path: path)
            let end = rt.shiftScrollAnchor(path: path, horizontal: horizontal, delta: 20)
            #expect(end[axis] == 380)
            #expect(rt.preciseScrollMax(path: path)[axis] == 380)
        }
    }

    @Test func mutatingAnAxisPreservesOtherAxesAndCopies() {
        let first: El<Void> = col().scrollXY().overscrollBehavior(.contain)
        var second = first
        second.setOverscrollBehaviorY(.none)
        #expect(first.overscrollX == .contain && first.overscrollY == .contain)
        #expect(second.overscrollX == .contain && second.overscrollY == .none)
        second.setOverscrollBehaviorX(.auto)
        #expect(second.overscrollX == .auto && second.overscrollY == .none)
        #expect(OverscrollBehavior.contain.stopsChaining && OverscrollBehavior.contain.allowsRubberBand)
        #expect(!OverscrollBehavior.none.allowsRubberBand && !OverscrollBehavior.auto.stopsChaining)
    }
}

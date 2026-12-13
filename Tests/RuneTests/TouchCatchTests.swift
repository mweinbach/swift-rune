import Testing
import RuneMotion
@testable import Rune

@Suite("Catching a moving scroll viewport")
@MainActor
struct TouchCatchTests {
    private struct Model {
        var taps = 0
        var holds = 0
        var pressing: [Bool] = []
        var drags: [DragPhase] = []
        var edges: [DragPhase] = []
        var floating = 0
    }

    private enum Decor { case none, edge, claim, floating }

    private func make(_ style: Decor = .none, horizontal: Bool = false, rtl: Bool = false) -> Runtime<Model> {
        let rt = Runtime(state: Model(), viewport: Vec2(300, 240)) { _, _ in
            let content: El<Model> = el().key("content")
                .size(horizontal ? 2400 : 260, horizontal ? 240 : 2400).shrink(0)
                .onPress { s in s.taps += 1 }
                .onPressingChange { s, down, _ in s.pressing.append(down) }
                .onLongPress { s, _, _ in s.holds += 1 }
                .focusable()
            let viewport: El<Model>
            if horizontal {
                viewport = row().key("list").size(260, 240).dir(rtl ? .rtl : .ltr).scrollX().child(content)
            } else {
                viewport = col().key("list").size(260, 240).scrollY(stickBottom: false).child(content)
            }
            let base: El<Model> = el().key("root").size(300, 240).child(viewport)
            switch style {
            case .none: return base
            case .claim:
                return base.onDrag { s, d, _ in s.drags.append(d.phase) }.claimsDragAxis(true)
                    .onPressingChange { s, down, _ in s.pressing.append(down) }
            case .edge:
                return base.onEdgeDrag(.left, width: 20) { s, d, _ in s.edges.append(d.phase) }
            case .floating:
                return base.child(el().key("thumb").absolute(x: 260, y: 0).size(40, 240).wheelScrolls("list")
                    .onDrag { s, d, _ in s.drags.append(d.phase) })
                    .child(el().key("fab").absolute(x: 180, y: 160).size(60, 60).wheelPassesBelow()
                        .onPress { s in s.floating += 1 })
            }
        }
        _ = rt.frame(at: 0)
        return rt
    }

    private func fling(_ rt: Runtime<Model>, id: UInt64, at time: Double, delta: Vec2 = Vec2(0, -64)) {
        let start = Vec2(130, 130)
        rt.touchDown(id: id, at: start, time: time)
        for i in 1...4 {
            let point = Vec2(start.x + delta.x * Float(i) / 4, start.y + delta.y * Float(i) / 4)
            rt.touchMove(id: id, at: point, time: time + Double(i) * 0.01)
        }
        rt.touchUp(id: id, at: Vec2(start.x + delta.x, start.y + delta.y), time: time + 0.045)
    }

    @Test func fastCatchHaltsWithoutPressingFocusingHoldingOrActivating() throws {
        let rt = make()
        let path = try #require(rt.scrollMaxExtents.keys.first)
        fling(rt, id: 1, at: 0)
        _ = rt.frame(at: 0.06)
        let before = rt.state.pressing
        let offset = rt.preciseScrollOffset(path: path).y
        let focused = rt.focusedKey
        #expect((rt.slice2State.scrollModes[path]?.coast() ?? 0) > 120)
        rt.touchDown(id: 2, at: Vec2(110, 110), time: 0.09)
        #expect(rt.slice2State.scrollModes[path]?.coast() == 0)
        #expect(rt.touchSuppressesActivation && !rt.pressing() && !rt.pointerCaptured)
        #expect(rt.holdDeadline == nil)
        #expect(!rt.commitTouchHold(at: 0.9))
        _ = rt.frame(at: 0.9)
        #expect(abs(rt.preciseScrollOffset(path: path).y - offset) < 0.01)
        rt.touchUp(id: 2, at: Vec2(110, 110), time: 0.92)
        _ = rt.frame(at: 0.95)
        #expect(rt.state.pressing == before)
        #expect(rt.state.holds == 0 && rt.state.taps == 0)
        #expect(rt.focusedKey == focused)
        #expect(!rt.touchSuppressesActivation && !rt.pointerCaptured)
    }

    @Test func slowTailRemainsTappable() throws {
        let rt = make()
        let path = try #require(rt.scrollMaxExtents.keys.first)
        rt.slice2State.scrollModes[path] = ScrollMode.default.toMomentum(119)
        let p = Vec2(100, 90)
        rt.touchDown(id: 1, at: p, time: 0.01)
        #expect(!rt.touchSuppressesActivation)
        rt.touchUp(id: 1, at: p, time: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.pressing == [true, false] && rt.state.taps == 1)
    }

    @Test func catchingElasticReturnResumesOutwardWithoutSnap() throws {
        for horizontal in [false, true] {
            let rt = make(horizontal: horizontal)
            let axis = horizontal ? 0 : 1
            let path = try #require(rt.scrollMaxExtents.keys.first)
            let p = Vec2(80, 80)
            func point(_ travel: Float) -> Vec2 { horizontal ? Vec2(80 + travel, 80) : Vec2(80, 80 + travel) }
            rt.touchDown(id: 1, at: p, time: 0)
            rt.touchMove(id: 1, at: point(96), time: 0.02)
            rt.touchUp(id: 1, at: point(96), time: 0.03, cancelled: true)
            let before = rt.preciseScrollOffset(path: path)[axis]
            #expect(before < -20)
            rt.touchDown(id: 2, at: p, time: 0.04)
            #expect(rt.touchSuppressesActivation)
            rt.touchMove(id: 2, at: point(14), time: 0.05)
            #expect(rt.preciseScrollOffset(path: path)[axis] < before)
            #expect(!rt.pointerCaptured && rt.touchSuppressesActivation)
            rt.touchUp(id: 2, at: point(14), time: 0.08, cancelled: true)
            for i in 1...120 { _ = rt.frame(at: 0.08 + Double(i) / 60) }
            #expect(abs(rt.preciseScrollOffset(path: path)[axis]) < 0.01)
            #expect(rt.state.taps == 0)
        }
    }

    @Test func repeatedFlingAddsHalfPreviousVelocityInBothDirections() throws {
        for (horizontal, rtl) in [(false, false), (true, false), (true, true)] {
            let rt = make(horizontal: horizontal, rtl: rtl)
            let path = try #require(rt.scrollMaxExtents.keys.first)
            let delta = horizontal ? Vec2(rtl ? 64 : -64, 0) : Vec2(0, -64)
            func speed() -> Float {
                if horizontal { return rt.slice2State.scrollHorizontalVelocities[path] ?? 0 }
                return rt.slice2State.scrollModes[path]?.coast() ?? 0
            }
            fling(rt, id: 1, at: 0, delta: delta)
            let first = speed()
            #expect(first > 1000)
            fling(rt, id: 2, at: 0.1, delta: delta)
            #expect(abs(speed() - 1.5 * first) < 1)
            #expect(!rt.pointerCaptured && !rt.pressing())
            let reversed = Vec2(-delta.x, -delta.y)
            fling(rt, id: 3, at: 0.2, delta: reversed)
            #expect(abs(speed() + first) < 1)
            #expect(rt.state.taps == 0)
        }
    }

    @Test func accelerationRequiresRecentFastSameDirectionRelease() {
        let m = CaughtScroll(id: .hash("v"), horizontal: false, velocity: -2400)
        #expect(m.releaseVelocity(-249, down: 0, lift: 0.13) == -249)
        #expect(m.releaseVelocity(-250, down: 0, lift: 0.45) == -1450)
        #expect(m.releaseVelocity(-250, down: 0, lift: 0.451) == -250)
        #expect(m.releaseVelocity(1200, down: 0, lift: 0.2) == 1200)
        #expect(m.releaseVelocity(-7999, down: 0, lift: 0.2) == -8000)
        #expect(m.releaseVelocity(-340, down: 0.01, lift: 0) == -340)
        #expect(m.releaseVelocity(-340, down: 0, lift: .nan) == -340)
    }

    @Test func orthogonalClaimAndEdgeSwipeStillWin() {
        for style in [Decor.claim, .edge] {
            let rt = make(style)
            fling(rt, id: 1, at: 0)
            let origin = style == .edge ? Vec2(6, 100) : Vec2(100, 100)
            rt.touchDown(id: 2, at: origin, time: 0.1)
            #expect(rt.touchSuppressesActivation)
            rt.touchMove(id: 2, at: Vec2(158, 100), time: 0.12)
            rt.touchUp(id: 2, at: Vec2(168, 100), time: 0.14)
            _ = rt.frame(at: 0.15)
            let phases = style == .edge ? rt.state.edges : rt.state.drags
            #expect(phases.first == .down && phases.contains(.move) && phases.last == .up)
            #expect(rt.state.taps == 0 && !rt.pointerCaptured)
            if style == .claim { #expect(rt.state.pressing.suffix(2) == [true, false]) }
        }
    }

    @Test func wheelPassthroughAndScrollbarAreIndependentControls() {
        let rt = make(.floating)
        fling(rt, id: 1, at: 0)
        rt.touchDown(id: 2, at: Vec2(200, 180), time: 0.1)
        #expect(!rt.touchSuppressesActivation)
        rt.touchUp(id: 2, at: Vec2(200, 180), time: 0.11)
        _ = rt.frame(at: 0.12)
        #expect(rt.state.floating == 1)
        fling(rt, id: 3, at: 0.15)
        rt.touchDown(id: 4, at: Vec2(270, 100), time: 0.25)
        rt.touchMove(id: 4, at: Vec2(270, 170), time: 0.27)
        rt.touchUp(id: 4, at: Vec2(270, 170), time: 0.29)
        _ = rt.frame(at: 0.31)
        #expect(rt.state.drags.first == .down && rt.state.drags.last == .up)
        #expect(rt.state.taps == 0)
    }
}

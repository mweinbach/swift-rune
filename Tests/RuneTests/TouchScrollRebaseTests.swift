import Testing
import RuneMotion
@testable import Rune

@Suite("Touch scroll velocity, anchors and changing bounds")
@MainActor
struct TouchScrollRebaseTests {
    private func list(horizontal: Bool = false, reduced: Bool = false) -> Runtime<Float> {
        let rt = Runtime(state: Float(800), viewport: Vec2(300, 200), pixelScale: 1) { length, _ in
            if horizontal {
                return row().key("list").size(300, 200).scrollX().child(el().size(length, 200))
            }
            return col().key("list").size(300, 200).scrollY(stickBottom: false).child(el().size(300, length))
        }
        rt.reducedMotion = reduced
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func onlyMatchingContactsAcceptAnchorShifts() {
        let owner = NodeId.hash("owner")
        var state: TouchScroll? = .held(id: owner, origin: 33, horizontal: false)
        #expect(TouchScroll.holdFor(state, id: owner, horizontal: true) == .none)
        #expect(TouchScroll.holdFor(state, id: owner, horizontal: false) == .active)
        TouchScrollMachine.step(&state, .anchorShift(id: owner, horizontal: true, delta: 101))
        TouchScrollMachine.step(&state, .anchorShift(id: .hash("other"), horizontal: false, delta: 101))
        TouchScrollMachine.step(&state, .anchorShift(id: owner, horizontal: false, delta: 7))
        #expect(state == .held(id: owner, origin: 40, horizontal: false))
        TouchScrollMachine.step(&state, .pan(horizontal: false, across: nil, vertical: (owner, 0)))
        TouchScrollMachine.step(&state, .anchorShift(id: owner, horizontal: false, delta: -12.5))
        #expect(state == .dragging(id: owner, origin: 27.5, horizontal: false))
        TouchScrollMachine.step(&state, .up(id: owner, velocity: 0))
        TouchScrollMachine.step(&state, .anchorShift(id: owner, horizontal: false, delta: 47))
        #expect(state == .coasting(id: owner, horizontal: false))
        #expect(TouchScroll.holdFor(state, id: owner, horizontal: false) == .coasting)
    }

    @Test func releaseFiltersSubMillisecondSpikesAndIgnoresCrossAxisJitter() throws {
        let rt = list()
        rt.touchDown(id: 1, at: Vec2(150, 160), time: 0)
        for i in 1...4 {
            rt.touchMove(id: 1, at: Vec2(150, 160 - Float(8 * i)), time: Double(i) * 0.016)
        }
        rt.touchMove(id: 1, at: Vec2(150, 124), time: 0.0645)
        rt.touchUp(id: 1, at: Vec2(150, 124), time: 0.068)
        let path = try #require(rt.scrollMaxExtents.keys.first)
        let speed = try #require(rt.slice2State.scrollModes[path]).coast()
        #expect(speed > 400 && speed < 900)

        let flick = list()
        flick.touchDown(id: 2, at: Vec2(150, 160), time: 0)
        for i in 1...3 {
            flick.touchMove(id: 2, at: Vec2(150, 160 - Float(24 * i)), time: Double(i) * 0.016)
        }
        flick.touchMove(id: 2, at: Vec2(151, 88), time: 0.053)
        flick.touchUp(id: 2, at: Vec2(151, 88), time: 0.058)
        #expect((flick.slice2State.scrollModes[path]?.coast() ?? 0) > 1000)

        let lateral = list(horizontal: true)
        lateral.touchDown(id: 3, at: Vec2(200, 40), time: 0)
        lateral.touchMove(id: 3, at: Vec2(198, 46), time: 0.010)
        lateral.touchMove(id: 3, at: Vec2(184, 46), time: 0.020)
        lateral.touchUp(id: 3, at: Vec2(184, 46), time: 0.025)
        let xPath = try #require(lateral.scrollMaxExtents.keys.first)
        let xSpeed = try #require(lateral.slice2State.scrollHorizontalVelocities[xPath])
        #expect(abs(xSpeed - 1400) < 50)
    }

    @Test func anAppendedPagePreservesTheHeldOffsetAndMovesFromIt() {
        for horizontal in [false, true] {
            let rt = list(horizontal: horizontal)
            let axis = horizontal ? 0 : 1
            let limit = rt.scrollMax64(forKey: "list")[axis]
            #expect(limit == (horizontal ? 500 : 600))
            rt.update { _, tx in tx.scrollToInstant("list", x: 500, y: 600) }
            _ = rt.frame(at: 0.016)
            func point(_ position: Float) -> Vec2 { horizontal ? Vec2(position, 50) : Vec2(150, position) }
            rt.touchDown(id: 1, at: point(130), time: 1)
            rt.touchMove(id: 1, at: point(100), time: 1.02)
            _ = rt.frame(at: 1.025)
            let before = rt.scrollOffset64(forKey: "list")[axis]
            #expect(abs(before - TouchScrollMachine.rubberBand(limit + 30, max: limit)) < 1e-4)
            rt.update { height, _ in height += 400 }
            _ = rt.frame(at: 1.03)
            #expect(abs(rt.scrollOffset64(forKey: "list")[axis] - before) < 1e-4)
            rt.touchMove(id: 1, at: point(98), time: 1.04)
            #expect(abs(rt.scrollOffset64(forKey: "list")[axis] - (before + 2)) < 1e-4)
            rt.touchUp(id: 1, at: point(98), time: 1.3)
            for i in 1...30 { _ = rt.frame(at: 1.3 + Double(i) / 60) }
            #expect(abs(rt.scrollOffset64(forKey: "list")[axis] - (before + 2)) < 1e-4)
        }
    }

    @Test func prependingAKeyedRowShiftsBothTheVisibleOffsetAndTheHeldOrigin() {
        for start in [0, 200, 500] {
            let rt = Runtime(state: Array(0..<20), viewport: Vec2(300, 300), pixelScale: 1) { rows, _ in
                let list: El<[Int]> = col().key("items").wFull().growth().virtualRowsVersion(rows.count)
                    .virtualRows(count: rows.count, estimatedRowHeight: 40,
                                 key: { values, i in String(values[i]) },
                                 build: { _, _ in el().wFull().h(40) })
                return col().key("list").size(300, 300).scrollY(stickBottom: false).child(list)
            }
            _ = rt.frame(at: 0)
            rt.update { _, tx in tx.scrollToInstant("list", x: 0, y: Float(start)) }
            for i in 1...10 { _ = rt.frame(at: Double(i) / 60) }
            let dy: Float = start == 0 ? 140 : start == 500 ? -120 : -30
            let point = Vec2(150, 150 + dy)
            rt.touchDown(id: 1, at: Vec2(150, 150), time: 1)
            rt.touchMove(id: 1, at: point, time: 1.016)
            _ = rt.frame(at: 1.017)
            let before = TouchScrollMachine.rubberBand(Double(start) - Double(dy), max: 500)
            #expect(abs(rt.scrollOffset64(forKey: "list").y - before) < 1e-4)
            rt.update { rows, tx in rows.insert(-1, at: 0); tx.instant() }
            _ = rt.frame(at: 1.024)
            let expected = TouchScrollMachine.rubberBand(Double(start) - Double(dy) + 40, max: 540)
            #expect(abs(rt.scrollOffset64(forKey: "list").y - expected) < 1e-4)
            rt.touchMove(id: 1, at: point, time: 1.032)
            #expect(abs(rt.scrollOffset64(forKey: "list").y - expected) < 1e-4)
        }
    }

    @Test func aNotchAndAPanPreserveTheWideCameraAndOtherLane() throws {
        for across in [true, false] {
            let rt = Runtime(state: (), viewport: Vec2(200, 200), pixelScale: 1) { _, _ in
                col().sizeFull().key("both").scrollXY().child(el().size(800, 800))
            }
            _ = rt.frame(at: 0)
            let key = try #require(rt.scrollMaxExtents.keys.first)
            let base = 320_000_000.0
            rt.scrollMaxExtents[key] = Vec2(400_000_000, 400_000_000)
            let initial = SIMD2<Double>(base + 0.25, base + 0.75)
            rt.storePreciseScrollOffset(initial, path: key)
            rt.setWheelGlide(false)
            let moved = across ? rt.startOrRetargetWheelNotchX(path: key, dx: -3, at: 0.1)
                : rt.startOrRetargetWheelNotchY(path: key, dy: -3, at: 0.1)
            #expect(moved)
            var expected = initial
            let axis = across ? 0 : 1
            expected[axis] = (initial[axis] + 3).rounded()
            #expect(rt.preciseScrollOffset(path: key) == expected)
            let index = try #require(rt.nodeByPath[key])
            let id = rt.flatNodes[index].nodeId
            rt.slice2State.touchScroll = .dragging(id: id, origin: expected[axis], horizontal: across)
            rt.rememberTouchBounds()
            _ = rt.applyTouchEffects(.one(.pan(id: id, origin: expected[axis], horizontal: across, d: -1.25)), at: 0.12)
            expected[axis] += 1.25
            #expect(rt.preciseScrollOffset(path: key) == expected)
        }
    }

    @Test func shrinkingTheViewportRangePreservesTheFingerUntilRelease() {
        let rt = list()
        rt.update { _, tx in tx.scrollToInstant("list", x: 0, y: 470) }
        _ = rt.frame(at: 0.016)
        rt.touchDown(id: 1, at: Vec2(150, 130), time: 1)
        rt.touchMove(id: 1, at: Vec2(150, 100), time: 1.02)
        _ = rt.frame(at: 1.025)
        rt.update { h, _ in h = 650 }
        _ = rt.frame(at: 1.03)
        rt.touchMove(id: 1, at: Vec2(150, 100), time: 1.04)
        #expect(abs(rt.scrollOffset64(forKey: "list").y - 500) < 1e-4)
        let raw = TrackpadMomentum.invRubberBand(500, max: 450)
        rt.touchMove(id: 1, at: Vec2(150, 102), time: 1.06)
        #expect(abs(rt.scrollOffset64(forKey: "list").y - TouchScrollMachine.rubberBand(raw - 2, max: 450)) < 1e-4)
        rt.touchUp(id: 1, at: Vec2(150, 102), time: 1.4)
        for i in 1...90 { _ = rt.frame(at: 1.4 + Double(i) / 60) }
        #expect(abs(rt.scrollOffset64(forKey: "list").y - 450) < 0.2)
    }

    @Test func reduceMotionPreservesPullToRefreshAndASettleCutRebasesTheFinger() {
        let rt = list(reduced: true)
        rt.touchDown(id: 1, at: Vec2(150, 50), time: 0.1)
        rt.touchMove(id: 1, at: Vec2(150, 150), time: 0.12)
        _ = rt.frame(at: 0.13)
        #expect(abs(rt.scrollOffset64(forKey: "list").y - TouchScrollMachine.rubberBand(-100, max: 600)) < 1e-4)
        rt.touchUp(id: 1, at: Vec2(150, 150), time: 0.15)
        _ = rt.frame(at: 0.16)
        #expect(rt.scrollOffset64(forKey: "list").y == 0)
        rt.update { _, tx in tx.scrollToInstant("list", x: 0, y: 600) }
        _ = rt.frame(at: 0.17)
        rt.touchDown(id: 2, at: Vec2(150, 130), time: 0.2)
        rt.touchMove(id: 2, at: Vec2(150, 100), time: 0.22)
        _ = rt.frame(at: 0.23)
        #expect(abs(rt.scrollOffset64(forKey: "list").y - TouchScrollMachine.rubberBand(630, max: 600)) < 1e-4)
        rt.touchMove(id: 2, at: Vec2(150, 105), time: 0.24)
        rt.settleAll()
        _ = rt.frame(at: 0.25)
        #expect(rt.scrollOffset64(forKey: "list").y == 600)
        rt.touchMove(id: 2, at: Vec2(150, 110), time: 0.26)
        #expect(abs(rt.scrollOffset64(forKey: "list").y - 595) < 1e-4)
    }
}

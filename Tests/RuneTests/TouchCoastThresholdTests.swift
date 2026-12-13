import Foundation
import Testing
import RuneMotion
@testable import Rune

@Suite("Touch coast thresholds and scroll-snap projections")
@MainActor
struct TouchCoastThresholdTests {
    private func viewport(horizontal: Bool = false, rtl: Bool = false, pager: Bool = false) -> Runtime<Int> {
        let height: Float = pager ? 200 : horizontal ? 100 : 300
        let rt = Runtime<Int>(state: 0, viewport: Vec2(300, height)) { _, _ in
            if pager {
                let pages = (0..<5).map { index in
                    El<Int>().key("p\(index)").size(300, 200).shrink(0).scrollSnapAlign(.start)
                }
                return col().key("view").size(300, height).scrollY().scrollSnapType(.yMandatory).children(pages)
            }
            if horizontal {
                return row().key("view").size(300, height).scrollX().dir(rtl ? .rtl : .ltr)
                    .child(el().size(7200, height).shrink(0))
            }
            return col().key("view").size(300, height).scrollY(stickBottom: false)
                .child(el().size(300, 8000).shrink(0))
        }
        _ = rt.frame(at: 0)
        return rt
    }

    private func swipe(_ rt: Runtime<Int>, _ speed: Float, duration: Double,
                       horizontal: Bool = false, id: UInt64 = 1, start: Double = 0) {
        let steps = max(4, Int((duration / 0.01).rounded()))
        let from: Vec2 = horizontal ? Vec2(speed > 0 ? 40 : 260, 50) : Vec2(150, 180)
        let travel = speed * Float(duration)
        func point(_ fraction: Float) -> Vec2 {
            let delta = travel * fraction
            return horizontal ? Vec2(from.x + delta, from.y) : Vec2(from.x, from.y + delta)
        }
        rt.touchDown(id: id, at: from, time: start)
        for i in 1...steps {
            let fraction = Double(i) / Double(steps)
            rt.touchMove(id: id, at: point(Float(fraction)), time: start + duration * fraction)
        }
        rt.touchUp(id: id, at: point(1), time: start + duration + 0.005)
    }

    private func runCoast(_ rt: Runtime<Int>) -> Int {
        var frames = 0
        while frames < 400, rt.stepTouchScrollFrame(at: rt.currentTime + Double(frames + 1) / 60,
                                                     dt: 1.0 / 60, reposition: false) {
            frames += 1
        }
        #expect(rt.slice2State.touchScroll == nil)
        return frames
    }

    @Test func slowLiftsStopWithoutTailDrift() throws {
        #expect(CoastOrigin.minimumTouchFling == 250)
        for v: Float in [0, -249, 249, .nan, .infinity, -.infinity] {
            #expect(CoastOrigin.fingerRelease(v) == 0)
        }
        #expect(CoastOrigin.fingerRelease(-250) == -250)
        #expect(CoastOrigin.fingerRelease(250) == 250)
        for (h, rtl) in [(false, false), (true, false), (true, true)] {
            let rt = viewport(horizontal: h, rtl: rtl)
            let path = try #require(rt.scrollMaxExtents.keys.first)
            let axis = h ? 0 : 1
            rt.storePreciseScrollOffset(h ? [2000, 0] : [0, 2000], path: path)
            var n: UInt64 = 0
            for speed: Float in [200, 220, 240, 249] {
                for sign: Float in [-1, 1] {
                    n += 1
                    let before = rt.preciseScrollOffset(path: path)[axis]
                    swipe(rt, speed * sign, duration: 0.08, horizontal: h, id: n, start: Double(n) / 2)
                    let lift = rt.preciseScrollOffset(path: path)[axis]
                    #expect(abs(lift - before) > 8)
                    #expect(rt.touchVelocity(path, horizontal: h) == 0)
                    #expect(runCoast(rt) == 0)
                    #expect(rt.preciseScrollOffset(path: path)[axis] == lift)
                }
            }
        }
    }

    @Test func deliberateFlingsStopBelowTenOnBothAxes() throws {
        #expect(!CoastOrigin.finger.stopped(-10))
        #expect(CoastOrigin.finger.stopped(-9.99))
        #expect(CoastOrigin.trackpad.stopped(1))
        #expect(!CoastOrigin.trackpad.stopped(-1.01))
        for (h, rtl) in [(false, false), (true, false), (true, true)] {
            for speed: Float in [253, 400, 800, 1500, 3000] {
                let rt = viewport(horizontal: h, rtl: rtl)
                let path = try #require(rt.scrollMaxExtents.keys.first)
                let axis = h ? 0 : 1
                rt.storePreciseScrollOffset(h ? [1000, 0] : [0, 1000], path: path)
                swipe(rt, rtl ? speed : -speed, duration: 0.06, horizontal: h)
                let v = rt.touchVelocity(path, horizontal: h)
                #expect(abs(v - speed) < 2)
                let lift = rt.preciseScrollOffset(path: path)[axis]
                let frames = runCoast(rt)
                let distance = rt.preciseScrollOffset(path: path)[axis] - lift
                let expected = Double(v - 10) / Double(Slice2ScrollConstants.scrollDecay)
                #expect(abs(distance - expected) < abs(expected) * 0.01)
                if v > 0 {
                    let expectedFrames = ceil(log(Double(v) / 10) * 60 / Double(Slice2ScrollConstants.scrollDecay))
                    #expect(abs(Double(frames) - expectedFrames) <= 2)
                }
                #expect(rt.touchVelocity(path, horizontal: h) == 0)
            }
        }
    }

    @Test func slowEdgeLiftsStillReturnFlush() throws {
        for bottom in [true, false] {
            let rt = viewport()
            let path = try #require(rt.scrollMaxExtents.keys.first)
            let edge = bottom ? rt.preciseScrollMax(path: path).y : 0
            rt.storePreciseScrollOffset([0, edge], path: path)
            swipe(rt, bottom ? -120 : 120, duration: 0.4)
            #expect(abs(rt.preciseScrollOffset(path: path).y - edge) > 1)
            #expect(rt.touchVelocity(path, horizontal: false) == 0)
            #expect(runCoast(rt) > 0)
            #expect(rt.preciseScrollOffset(path: path).y == edge)
        }
    }

    @Test func slowRegrabStopsAndFastReversalUsesOnlyTheNewVelocity() throws {
        for speed: Float in [200, 300] {
            let rt = viewport()
            let path = try #require(rt.scrollMaxExtents.keys.first)
            rt.storePreciseScrollOffset([0, 1000], path: path)
            swipe(rt, -3000, duration: 0.06)
            #expect(rt.touchVelocity(path, horizontal: false) > 2500)
            swipe(rt, speed, duration: 0.10, id: 2, start: 0.12)
            let v = rt.touchVelocity(path, horizontal: false)
            if speed == 200 {
                #expect(v == 0)
                #expect(runCoast(rt) == 0)
            } else {
                #expect(abs(v + 300) < 2)
            }
        }
    }

    @Test func pagingUsesNearestPageBelowThresholdAndFlingAboveIt() throws {
        let rt = viewport(pager: true)
        let path = try #require(rt.scrollMaxExtents.keys.first)
        for (i, speed) in [Float(-175), -200, -400].enumerated() {
            let duration = [0.40, 0.65, 0.10][i]
            let start = rt.currentTime
            swipe(rt, speed, duration: duration, id: UInt64(i + 1), start: start)
            for j in 1...120 { _ = rt.frame(at: start + duration + Double(j) / 60) }
            #expect(abs(rt.preciseScrollOffset(path: path).y - Double(i * 200)) < 0.1)
        }
    }

    @Test func snapProjectsToTheCorrectCoastThreshold() throws {
        for dead: Float in [0, 1, -1, .nan, .infinity, -.infinity] {
            #expect(ScrollSnapResolver.flingDistance(dead) == 0)
            #expect(ScrollSnapResolver.flingDistance(dead, stopVelocity: 10) == 0)
        }
        for stop: Float in [-1, .nan, .infinity] {
            #expect(ScrollSnapResolver.flingDistance(300, stopVelocity: stop) == 0)
        }
        for stop: Float in [1, 10] {
            for v: Float in [-700, -10, 10, 700] {
                let expected = Double(v - (v < 0 ? -stop : stop)) / Double(Slice2ScrollConstants.scrollDecay)
                #expect(abs(ScrollSnapResolver.flingDistance(v, stopVelocity: stop) - expected) < 1e-6)
            }
        }
        for origin: CoastOrigin? in [nil, .finger, .trackpad] {
            let rt = viewport(pager: true)
            let path = try #require(rt.scrollMaxExtents.keys.first)
            if let origin {
                let i = try #require(rt.nodeByPath[path])
                rt.slice2State.touchCoastOrigin = origin
                rt.applyTouchEffects(.one(.fling(id: rt.flatNodes[i].nodeId, horizontal: false, velocity: -605)), at: 0)
            } else {
                rt.fling(vy: -605, at: Vec2(150, 100), now: 0)
            }
            for j in 1...180 { _ = rt.frame(at: Double(j) / 60) }
            let expected: Double = origin == .finger ? 200 : 400
            #expect(abs(rt.preciseScrollOffset(path: path).y - expected) < 0.1)
        }
    }

    @Test func preciseTrackpadReleaseBetweenFortyAndTwoHundredFiftyStillCoasts() throws {
        let rt = viewport()
        rt.setTrackpadMomentum(true)
        let path = try #require(rt.scrollMaxExtents.keys.first)
        for i in 0...5 {
            let t = Double(i) / 60
            let phase: GesturePhase = i == 0 ? .began : i == 5 ? .ended : .changed
            rt.wheelEvent(WheelEvent(dx: 0, dy: i == 5 ? 0 : -2, precise: true, phase: phase, x: 150, y: 150), now: t)
            if i < 5 { _ = rt.frame(at: t + 1.0 / 60) }
        }
        let lift = rt.preciseScrollOffset(path: path).y
        let v = rt.touchVelocity(path, horizontal: false)
        #expect(v > 40 && v < 250)
        #expect(rt.slice2State.touchCoastOrigin == .trackpad)
        #expect(runCoast(rt) > 10)
        let predicted = ScrollSnapResolver.flingDistance(v)
        #expect(abs(rt.preciseScrollOffset(path: path).y - lift - predicted) < 0.01 * abs(predicted))
    }
}

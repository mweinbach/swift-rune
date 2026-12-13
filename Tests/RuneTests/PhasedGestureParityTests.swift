import Foundation
import Testing
@testable import Rune
import RuneMotion

@Suite("Canvas gesture capture, cancellation and two-finger delivery")
struct PhasedGestureParityTests {
    private struct Log {
        var magnify: [MagnifyEvent] = []
        var rotate: [RotateEvent] = []
        var wheel: [WheelEvent] = []
        var drag: [Drag] = []
        var edge: [Drag] = []
        var order: [String] = []
        var taps = 0
        var holds = 0
        var captures = true
        var second = false
        var hidden = false
    }

    private func runtime(_ view: @escaping (Log) -> El<Log>) -> Runtime<Log> {
        let rt = Runtime<Log>(state: .init(), viewport: Vec2(400, 360), pixelScale: 1) { s, _ in
            el().size(400, 360).child(view(s))
        }
        rt.dispatchFocus(true, at: 0)
        _ = rt.frame(at: 0)
        return rt
    }

    private func canvas(_ all: Bool = false, edge: Bool = false) -> Runtime<Log> {
        runtime { _ in
            var chart: El<Log> = el().key("chart").absolute(x: 50, y: 50).size(240, 240)
                .onClick { $0.taps += 1 }
                .onSecondaryClick { s, _, _ in s.holds += 1 }
                .onMagnify { s, e, _ in
                    s.order.append("pinch")
                    s.magnify.append(e)
                    return s.captures
                }
            if all {
                chart = chart.onWheel { s, e, _ in
                    s.order.append("pan")
                    s.wheel.append(e)
                    return s.captures
                }.onRotate { s, e, _ in
                    s.order.append("rotate")
                    s.rotate.append(e)
                    return s.captures
                }
            }
            if edge {
                chart = chart.onEdgeDrag(.left, width: 24) { s, drag, _ in s.edge.append(drag) }
            }
            return chart
        }
    }

    private func pair(_ rt: Runtime<Log>, x: Float = 100) {
        rt.touch(id: 1, phase: .started, at: Vec2(x, 150), time: 0)
        rt.touch(id: 2, phase: .started, at: Vec2(x + 100, 150), time: 0.01)
    }

    @Test func cancelledDoesNotEraseEndedOrLegacyCancellation() {
        let wheel = WheelEvent().at(12, 8).phase(.ended).cancelled(true)
            .ticks(3).unroutedDy(12).touch(true).page(true).time(2.5)
        #expect(wheel.phase == .ended && wheel.cancelled)
        #expect(wheel.page && wheel.touch && wheel.time == 2.5)
        #expect(wheel.ticks == 3 && wheel.unroutedDy == 12)
        let pinch = MagnifyEvent(delta: 0.5).at(1, 2).phase(.ended).wheel(true).cancelled(true)
        #expect(pinch.phase == .ended && pinch.wheel && pinch.cancelled)
        let twist = RotateEvent(degrees: 4).at(3, 4).phase(.cancelled)
        #expect(twist.cancelled)
        #expect(!twist.cancelled(false).cancelled)
    }

    @Test func slopAndPinchRatchetingLeaveNoClickOrLongPress() throws {
        let rt = canvas()
        pair(rt)
        rt.touch(id: 2, phase: .moved, at: Vec2(216, 150), time: 0.02)
        #expect(rt.state.magnify.isEmpty)
        rt.touch(id: 2, phase: .moved, at: Vec2(226, 150), time: 0.03)
        let first = rt.state.magnify
        try #require(first.count == 2)
        #expect(first.map(\.phase) == [.began, .changed])
        #expect(first.allSatisfy { $0.x == 113 && $0.y == 100 && !$0.wheel })
        #expect(abs(first[1].delta - Float(126) / 116 + 1) < 0.00001)
        rt.touch(id: 1, phase: .moved, at: Vec2(0, 150), time: 0.04)
        rt.touch(id: 2, phase: .ended, at: Vec2(226, 150), time: 0.05)
        #expect(rt.state.magnify.last?.phase == .ended)
        #expect(rt.state.magnify.last?.x == 63)
        #expect(rt.touching())
        rt.touch(id: 1, phase: .moved, at: Vec2(100, 150), time: 0.06)
        rt.touch(id: 3, phase: .started, at: Vec2(200, 150), time: 0.07)
        rt.touch(id: 3, phase: .moved, at: Vec2(175, 150), time: 0.08)
        rt.touch(id: 1, phase: .ended, at: Vec2(100, 150), time: 0.09)
        rt.touch(id: 3, phase: .ended, at: Vec2(175, 150), time: 0.10)
        _ = rt.frame(at: 1)
        #expect(rt.state.magnify.map(\.phase) == [.began, .changed, .changed, .ended, .began, .changed, .ended])
        #expect(rt.state.taps == 0 && rt.state.holds == 0)
        #expect(!rt.touching())
    }

    @Test func cancellingTracksValidMidpointAndAnExtraFingerIsIgnored() {
        let rt = canvas(true)
        pair(rt)
        rt.touch(id: 3, phase: .started, at: Vec2(150, 170), time: 0.02)
        rt.touch(id: 3, phase: .moved, at: Vec2(100, 310), time: 0.03)
        rt.touch(id: 3, phase: .cancelled, at: Vec2(100, 310), time: 0.04)
        #expect(rt.state.order.isEmpty)
        rt.touch(id: 2, phase: .moved, at: Vec2(240, 150), time: 0.05)
        #expect(rt.state.order == ["pan", "pan", "pinch", "pinch"])
        rt.touch(id: 2, phase: .cancelled, at: Vec2(0, 0), time: 0.06)
        #expect(rt.state.magnify.last?.phase == .ended)
        #expect(rt.state.magnify.last?.cancelled == true)
        #expect(rt.state.magnify.last?.x == 120)
        #expect(rt.state.wheel.last?.cancelled == true)
        #expect(rt.touching())
        rt.touch(id: 1, phase: .ended, at: Vec2(100, 150), time: 0.07)
        #expect(!rt.touching())
        #expect(rt.state.rotate.isEmpty)
    }

    @Test func parallelDragNeverEngagesPinchOrScrollFallback() {
        let rt = canvas(true)
        pair(rt)
        rt.touch(id: 1, phase: .moved, at: Vec2(108, 150), time: 0.02)
        rt.touch(id: 2, phase: .moved, at: Vec2(208, 150), time: 0.03)
        #expect(rt.state.order.isEmpty)
        rt.touch(id: 1, phase: .moved, at: Vec2(120, 150), time: 0.04)
        rt.touch(id: 2, phase: .moved, at: Vec2(220, 150), time: 0.05)
        rt.touch(id: 2, phase: .ended, at: Vec2(220, 150), time: 0.06)
        rt.touch(id: 1, phase: .ended, at: Vec2(120, 150), time: 0.07)
        let events = rt.state.wheel
        #expect(events.map(\.phase) == [.began, .changed, .changed, .ended])
        #expect(events.map(\.dx).reduce(0, +) == 12)
        #expect(events.allSatisfy { $0.touch && $0.precise && !$0.notch && !$0.momentum && !$0.cancelled })
        #expect(rt.state.magnify.isEmpty && rt.state.rotate.isEmpty)
    }

    @Test func noSlopNoPinchAndNoClick() {
        let rt = canvas()
        pair(rt)
        rt.touch(id: 2, phase: .moved, at: Vec2(210, 150), time: 0.02)
        rt.touch(id: 2, phase: .ended, at: Vec2(210, 150), time: 0.03)
        rt.touch(id: 1, phase: .ended, at: Vec2(100, 150), time: 0.04)
        _ = rt.frame(at: 1)
        #expect(rt.state.order.isEmpty)
        #expect(rt.state.holds == 0 && rt.state.taps == 0)
    }

    @Test func independentlyLockedChannelsAndUnphasedWheelZoom() {
        let rt = runtime { _ in
            let left: El<Log> = el().size(150, 250).absolute(x: 10, y: 20)
                .onMagnify { s, e, _ in s.magnify.append(e); return true }
                .onRotate { s, e, _ in s.rotate.append(e); return true }
            let right: El<Log> = el().size(150, 250).absolute(x: 200, y: 20)
                .onMagnify { s, e, _ in s.order.append(e.wheel ? "wheel" : "pinch"); return true }
                .onRotate { s, e, _ in s.order.append("twist"); return true }
            return el().size(400, 360).child(left).child(right)
        }
        #expect(rt.magnifyEvent(MagnifyEvent().at(100, 70).phase(.began)))
        #expect(rt.rotateEvent(RotateEvent().at(240, 70).phase(.began)))
        #expect(rt.pinchWheel(dy: 10, at: Vec2(240, 70)))
        #expect(rt.magnifyEvent(MagnifyEvent(delta: 0.2).at(240, 70)))
        #expect(rt.rotateEvent(RotateEvent(degrees: 5).at(100, 70)))
        #expect(rt.magnifyEvent(MagnifyEvent().at(240, 70).phase(.ended)))
        #expect(rt.rotateEvent(RotateEvent().at(100, 70).phase(.ended)))
        #expect(rt.state.magnify.map(\.x) == [90, 230, 230])
        #expect(rt.state.rotate.isEmpty)
        #expect(rt.state.order == ["twist", "wheel", "twist", "twist"])
        #expect(rt.magnifyEvent(MagnifyEvent(delta: 0.1).at(240, 70)))
        #expect(rt.state.order.last == "pinch")
    }

    @Test func ownerCanDeclineButStreamNeverRetargetsMidGesture() {
        let rt = runtime { s in
            var root: El<Log> = el().size(350, 300).onMagnify { s, e, _ in
                s.order.append("parent")
                return true
            }
            if !s.hidden {
                root = root.child(el().key("child").size(100, 100)
                    .onMagnify { s, e, _ in s.order.append("child"); return s.captures })
            }
            return root
        }
        let p = MagnifyEvent().at(40, 45)
        #expect(rt.magnifyEvent(p.phase(.began)))
        rt.state.captures = false
        #expect(!rt.magnifyEvent(p))
        #expect(!rt.magnifyEvent(p.phase(.ended)))
        #expect(rt.state.order == ["child", "child"])
        #expect(rt.magnifyEvent(p.phase(.began)))
        #expect(rt.magnifyEvent(p))
        #expect(rt.magnifyEvent(p.phase(.ended)))
        #expect(rt.state.order.suffix(4) == ["child", "parent", "parent", "parent"])
        rt.state.captures = true
        #expect(rt.magnifyEvent(p.phase(.began)))
        rt.update { s, _ in s.hidden = true }
        _ = rt.frame(at: 0.01)
        #expect(!rt.magnifyEvent(p))
        #expect(!rt.magnifyEvent(p.phase(.ended)))
        #expect(rt.state.order.last == "child")
    }

    @Test func initialMidpointSelectsOwnerEvenWhenSlopCrossesTheBoundary() {
        let rt = runtime { _ in
            let chart: El<Log> = el().size(160, 250).onMagnify { s, e, _ in
                s.magnify.append(e)
                return true
            }
            return el().size(400, 360).child(chart)
        }
        pair(rt)
        rt.touch(id: 2, phase: .moved, at: Vec2(250, 150), time: 0.03)
        #expect(rt.state.magnify.map(\.x) == [175, 175])
        rt.cancelPointer(at: 0.04)
        #expect(rt.state.magnify.last?.phase == .ended)
        #expect(rt.state.magnify.last?.cancelled == true)
        #expect(!rt.touching())
    }

    @Test func pendingEdgeYieldsAndActiveEdgeKeepsItsFinger() {
        func atSafeEdge() -> Runtime<Log> {
            let rt = canvas(true, edge: true)
            // x = 56 is inside the inset chart but outside a 24 pt
            // window edge until the left safe-area inset is applied.
            let start = Vec2(56, 150)
            #expect(rt.edgeDragCandidates(at: start)[.left] == nil)
            rt.setSafeArea(left: 50)
            _ = rt.frame(at: 0)
            #expect(rt.edgeDragCandidates(at: start)[.left] != nil)
            return rt
        }
        let pending = atSafeEdge()
        pair(pending, x: 56)
        pending.touch(id: 2, phase: .moved, at: Vec2(210, 150), time: 0.02)
        #expect(!pending.state.magnify.isEmpty && pending.state.edge.isEmpty)
        let active = atSafeEdge()
        active.touch(id: 1, phase: .started, at: Vec2(56, 150), time: 0)
        active.touch(id: 1, phase: .moved, at: Vec2(100, 150), time: 0.01)
        active.touch(id: 2, phase: .started, at: Vec2(190, 150), time: 0.02)
        active.touch(id: 2, phase: .moved, at: Vec2(240, 150), time: 0.03)
        active.touch(id: 2, phase: .ended, at: Vec2(240, 150), time: 0.04)
        active.touch(id: 1, phase: .ended, at: Vec2(110, 150), time: 0.05)
        #expect(active.state.order.isEmpty)
        #expect(active.state.edge.first?.phase == .down)
        #expect(active.state.edge.last?.phase == .up)
        #expect(!active.touching())
    }
}

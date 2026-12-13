import Foundation
import Testing
import RuneMotion
@testable import Rune

@Suite("Pointer telemetry through long presses and scroll arbitration")
struct PointerHoldTelemetryTests {
    private struct Log {
        var held: [PointerEvent] = []
        var drags: [Drag] = []
    }

    private let p = Vec2(40, 40)
    private func makeHold() -> Runtime<Log> {
        let rt = Runtime<Log>(state: Log(), viewport: Vec2(200, 200), pixelScale: 1) { _, _ in
            el().key("pad").size(180, 180).longPressDelay(.milliseconds(250))
                .onLongPress { s, event, tx in s.held.append(event); tx.liveOnly() }
                .onLongPressDrag { s, drag, tx in s.drags.append(drag); tx.liveOnly() }
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func stationaryStylusDeliversEachChangedSampleAndPreservesRelease() {
        let rt = makeHold()
        let down = PointerMetrics(pressure: 0.2, tiltX: 3, tiltY: -7, twist: 10)
        let pressure = down.withPressure(0.8)
        let tilt = pressure.withTilt(6, 8)
        let twist = tilt.withTwist(120)
        let shape = twist.withContactSize(4.5, 3).withTangentialPressure(0.35).withBarrel(true)
        let up = shape.withPressure(0)
        rt.pointerDownWith(at: p, kind: .pen, pointerId: 7, metrics: down, at: 0)
        _ = rt.frame(at: 0.25)
        #expect(rt.state.held.map(\.telemetry) == [.pen(7, down)])
        let samples = [down, pressure, tilt, twist, shape]
        for (index, sample) in samples.enumerated() {
            let time = 0.26 + Double(index) * 0.016
            let changed = rt.dispatchPlatformHover(at: p, time: time, telemetry: .pen(7, sample))
            #expect(changed == (index > 0))
            let repeated = rt.dispatchPlatformHover(at: p, time: time + 0.002, telemetry: .pen(7, sample))
            #expect(!repeated)
            rt.pointerMoveWith(to: p, kind: .pen, pointerId: 7, metrics: sample, at: time + 0.005)
        }
        rt.pointerUpWith(at: p, kind: .pen, pointerId: 7, metrics: up, at: 0.4)
        _ = rt.frame(at: 0.4)
        #expect(rt.state.drags.map(\.telemetry) == (samples + [up]).map { .pen(7, $0) })
        #expect(rt.state.drags.map(\.phase) == [.down, .move, .move, .move, .move, .up])
        #expect(rt.state.drags.allSatisfy { !$0.touch && !$0.isCancelled && $0.delta == .zero })
    }

    @Test func escapeUsesHeldSampleAndMouseDoesNotAcquireStylusMetrics() {
        let rt = makeHold()
        let first = PointerMetrics(pressure: 0.25)
        let next = first.withPressure(0.7).withEraser(true)
        rt.pointerDownWith(at: p, kind: .pen, pointerId: 12, metrics: first, at: 0)
        _ = rt.frame(at: 0.25)
        rt.pointerMoveWith(to: p, kind: .pen, pointerId: 12, metrics: next, at: 0.28)
        _ = rt.keyDown(KeyEvent(key: .escape), at: 0.29)
        #expect(rt.state.drags.map(\.telemetry) == [.pen(12, first), .pen(12, next), .pen(12, next)])
        #expect(rt.state.drags.last?.isEscaped == true)
        let mouse = makeHold()
        mouse.pointerDown(at: p, at: 0)
        _ = mouse.frame(at: 0.25)
        mouse.pointerMove(to: p, at: 0.26)
        let q = Vec2(60, 45)
        mouse.pointerMove(to: q, at: 0.27)
        mouse.pointerMove(to: q, at: 0.28)
        mouse.pointerUp(at: q, at: 0.29)
        #expect(mouse.state.drags.map(\.phase) == [.down, .move, .up])
        #expect(mouse.state.drags.allSatisfy { $0.telemetry == .mouse })
    }

    @Test func unscopedHoldPreservesFingerAndSecondContactEndsOnlyItsOwnSession() {
        let rt = makeHold()
        rt.touch(id: 73, phase: .started, at: p, time: 2)
        _ = rt.frame(at: 0.25)
        #expect(rt.state.held.map(\.telemetry) == [.touch(73)])
        rt.touch(id: 73, phase: .moved, at: p, time: 2.27)
        rt.touch(id: 73, phase: .moved, at: Vec2(65, 48), time: 2.29)
        rt.touch(id: 73, phase: .moved, at: Vec2(65, 48), time: 2.31)
        rt.touch(id: 73, phase: .ended, at: Vec2(65, 48), time: 2.33)
        #expect(rt.state.drags.map(\.phase) == [.down, .move, .up])
        #expect(rt.state.drags.allSatisfy { $0.telemetry == .touch(73) && $0.touch })

        let fast = Runtime<Log>(state: Log(), viewport: Vec2(200, 200), pixelScale: 1) { _, _ in
            el().key("pad").size(180, 180).touchDragsAtOnce()
                .onMagnify { _, _, _ in true }
                .onDrag { s, drag, tx in s.drags.append(drag); tx.liveOnly() }
        }
        _ = fast.frame(at: 0)
        let pressure = PointerMetrics(pressure: 0.6)
        fast.touchWithMetrics(id: 0, phase: .started, at: p, time: 4, metrics: pressure)
        fast.touch(id: 99, phase: .started, at: Vec2(140, 80), time: 4.02)
        fast.touch(id: 99, phase: .ended, at: Vec2(140, 80), time: 4.04)
        fast.touch(id: 0, phase: .ended, at: p, time: 4.06)
        #expect(fast.state.drags.map(\.phase) == [.down, .up])
        #expect(fast.state.drags.last?.isCancelled == true)
        #expect(fast.state.drags.allSatisfy { $0.telemetry == .touch(0, pressure) })
    }

    @Test func fingerScrollPansWhileStylusDragRemainsAPointer() {
        var touchControls = false
        let rt = Runtime<Void>(state: (), viewport: Vec2(200, 200), pixelScale: 1) { _, cx in
            touchControls = cx.touchControls()
            return col().key("list").size(200, 200).scrollY().child(el().size(200, 1200))
        }
        _ = rt.frame(at: 0)
        let pen = PointerTelemetry.pen(11, PointerMetrics(pressure: 0.6, tiltX: 10, tiltY: 5))
        let finger = PointerTelemetry.touch(22, PointerMetrics(pressure: 0.5, contactSize: Vec2(14, 14)))
        for (index, channel) in [pen, finger].enumerated() {
            let start = Double(index) * 0.1
            rt.dispatchPlatformPointer(id: channel.id, phase: .started, at: Vec2(100, 160), time: start, telemetry: channel)
            for row in 1...4 {
                rt.dispatchPlatformPointer(id: channel.id, phase: .moved, at: Vec2(100, 160 - 25 * Float(row)),
                                           time: start + Double(row) * 0.01, telemetry: channel)
            }
            rt.dispatchPlatformPointer(id: channel.id, phase: .ended, at: Vec2(100, 60), time: start + 0.05, telemetry: channel)
            _ = rt.frame(at: start + 0.06)
            let y = rt.scrollOffset(forKey: "list").y
            #expect(index == 0 ? y == 0 : y > 40)
            #expect(touchControls == (index == 1))
        }
    }
}

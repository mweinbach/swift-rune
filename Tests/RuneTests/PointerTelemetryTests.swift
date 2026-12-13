import Foundation
import Testing
import RuneMotion
@testable import Rune

@Suite("Pointer metrics and device identity")
struct PointerTelemetryTests {
    @Test func defaultsAndBuilders() {
        let empty = PointerEvent()
        #expect(empty.pointerKind == .mouse && empty.pointerId == 0 && !empty.touch)
        #expect(empty.metrics == nil)
        #expect(PointerMetrics().isEmpty)
        let raw = PointerMetrics()
            .withPressure(3)
            .withTilt(105, -92)
            .withTwist(-45)
            .withContactSize(-3, 4)
            .withTangentialPressure(-4)
            .withBarrel(true)
            .withEraser(true)
        #expect(raw.pressure == 1)
        #expect(raw.tiltX == 90 && raw.tiltY == -90)
        #expect(raw.twist == 315)
        #expect(raw.contactSize == Vec2(0, 4))
        #expect(raw.tangentialPressure == -1)
        #expect(raw.barrel && raw.eraser && !raw.isEmpty)
        #expect(raw.dividingContactSize(by: 2).contactSize == Vec2(0, 2))
        #expect(raw.dividingContactSize(by: .nan) == raw)
        #expect(raw.withContactSize(.nan, 10).contactSize == nil)
        #expect(raw.withTwist(-720).twist.bitPattern == 0)
        #expect(raw.withTwist(-Float.leastNonzeroMagnitude).twist == 0)
        #expect(raw.withPressure(-0.0).pressure?.bitPattern == 0)
        #expect(raw.withTangentialPressure(-0.0).tangentialPressure?.bitPattern == 0)
        var invalid = PointerMetrics()
        invalid.pressure = .infinity
        invalid.tangentialPressure = .nan
        invalid.tiltX = .nan
        invalid.tiltY = .infinity
        invalid.twist = .nan
        invalid.contactSize = Vec2(11, -.infinity)
        #expect(invalid.sanitized().isEmpty)
        #expect(PointerTelemetry.pen(5, invalid).metrics == PointerMetrics())
        #expect(PointerTelemetry(kind: .mouse, id: 8, metrics: raw).metrics == nil)
        let ev = PointerEvent(pointerKind: .pen, pointerId: 7, metrics: raw)
        #expect(ev.pointerId == 7 && !ev.touch)
        #expect(ev.withTouch(false) == ev)
        #expect(ev.withTouch(true).pointerKind == .touch)
        #expect(ev.withTouch(true).withTouch(false) == empty)
        #expect(ev.withMouse() == empty)
        #expect(ev.window().metrics == raw)
    }

    @Test func deviceGeometryAndCalibratedForce() {
        #expect(PointerMetrics.calibratedPressure(2, maximum: 4) == 0.5)
        #expect(PointerMetrics.calibratedPressure(1, maximum: 0) == nil)
        #expect(PointerMetrics.calibratedPressure(.nan, maximum: 1) == nil)
        #expect(PointerMetrics.calibratedPressure(3, maximum: .infinity) == nil)
        let azimuth = PointerMetrics.tilt(altitude: .pi / 4, azimuth: .pi / 2)
        #expect(abs(azimuth.x) < 0.001)
        #expect(abs(azimuth.y - 45) < 0.001)
        let normal = PointerMetrics.tilt(altitude: .pi / 2, azimuth: 0)
        #expect(abs(normal.x) < 0.001 && abs(normal.y) < 0.001)
        let android = PointerMetrics.tilt(tilt: .pi / 4, orientation: 0)
        #expect(abs(android.x) < 0.001)
        #expect(abs(android.y + 45) < 0.001)
        let right = PointerMetrics.tilt(tilt: .pi / 4, orientation: .pi / 2)
        #expect(abs(right.x - 45) < 0.001 && abs(right.y) < 0.001)
        #expect(PointerMetrics.tilt(tilt: .nan, orientation: 0) == .zero)
        #expect(PointerMetrics.tilt(altitude: .pi / 4, azimuth: .infinity) == .zero)
    }

    private struct State {
        var moves: [PointerEvent] = []
        var any: [PointerEvent] = []
        var presses: [PointerEvent] = []
        var drags: [Drag] = []
        var secondary: [PointerEvent] = []
        var taps: [Bool] = []
        var hovered = false
    }

    private func makePad() -> Runtime<State> {
        let rt = Runtime(state: State(), viewport: Vec2(200, 200), pixelScale: 1) { _, _ in
            el().key("pad").size(200, 200).focusable()
                .onHover { state, inside, _ in state.hovered = inside }
                .onPointerMoveLocal { (state: inout State, event: PointerEvent, _: inout Tx) in
                    state.moves.append(event)
                }
                .onAnyPress { state, _, event, _ in state.any.append(event) }
                .onClick { state, tx in
                    if let event = tx.pressPoint() { state.presses.append(event) }
                    state.taps.append(tx.touchTap())
                }
                .onSecondaryPressLocal { (state: inout State, event: PointerEvent, _: inout Tx) in
                    state.secondary.append(event)
                }
                .touchDragsAtOnce()
                .onDrag { state, drag, _ in state.drags.append(drag) }
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func stylusHoverDragAndRelease() {
        let rt = makePad()
        let p = Vec2(40, 40), q = Vec2(80, 60)
        let hover = PointerMetrics(pressure: 0, tiltX: 12, tiltY: -8, twist: 30)
        let down = PointerMetrics(pressure: 0.25, tiltX: 20, tiltY: -10, twist: 45,
                                  contactSize: Vec2(2, 2), barrel: true)
        let mid = PointerMetrics(pressure: 0.85, tiltX: 32, tiltY: 14, twist: 90,
                                 contactSize: Vec2(3.5, 2.5), tangentialPressure: 0.4, eraser: true)
        let up = PointerMetrics(pressure: 0, tiltX: 32, tiltY: 14, twist: 90)
        rt.pointerMoveWith(to: p, kind: .pen, pointerId: 77, metrics: hover, at: 0.1)
        #expect(rt.state.hovered)
        #expect(rt.state.moves.map(\.metrics) == [hover])
        #expect(rt.state.moves.first?.w == 200)
        rt.pointerDownWith(at: p, kind: .pen, pointerId: 77, metrics: down, at: 0.2)
        rt.pointerMoveWith(to: q, kind: .pen, pointerId: 77, metrics: mid, at: 0.3)
        rt.pointerUpWith(at: q, kind: .pen, pointerId: 77, metrics: up, at: 0.4)
        #expect(rt.state.any.map(\.telemetry) == [.pen(77, down)])
        #expect(rt.state.moves.last?.telemetry == .pen(77, mid))
        #expect(rt.state.drags.map(\.phase) == [.down, .move, .up])
        #expect(rt.state.drags.map(\.metrics) == [down, mid, up])
        #expect(rt.state.drags.allSatisfy { $0.pointerKind == .pen && $0.pointerId == 77 && !$0.touch })
        #expect(!rt.touching())
        #expect(rt.currentPointerTelemetry == .mouse)
    }

    @Test func stationaryPressureIsDeliveredOnceAndEscapeKeepsIt() {
        let rt = makePad(), p = Vec2(50, 50)
        let first = PointerMetrics(pressure: 0.2), next = PointerMetrics(pressure: 0.75)
        rt.pointerDownWith(at: p, kind: .pen, pointerId: 5, metrics: first, at: 0.1)
        let changed = rt.dispatchPlatformHover(at: p, time: 0.2, telemetry: .pen(5, next))
        let duplicate = rt.dispatchPlatformHover(at: p, time: 0.3, telemetry: .pen(5, next))
        #expect(changed && !duplicate)
        #expect(rt.state.drags.map { $0.metrics?.pressure } == [0.2, 0.75])
        _ = rt.keyDown(KeyEvent(key: .escape), at: 0.4)
        #expect(rt.state.drags.last?.isEscaped == true)
        #expect(rt.state.drags.last?.telemetry == .pen(5, next))
    }

    @Test func capturedGestureSurvivesOtherPointersAndProjectionLoss() {
        let rt = makePad(), pos = Vec2(40, 40)
        let pen = PointerTelemetry.pen(42, PointerMetrics(pressure: 0.7))
        rt.dispatchPlatformPointer(id: 42, phase: .started, at: pos, time: 0.1, telemetry: pen)
        rt.pointerMoveWith(to: Vec2(80, 80), kind: .pen, pointerId: 22, metrics: .init(pressure: 0), at: 0.2)
        rt.pointerMove(to: Vec2(90, 90), at: 0.3)
        #expect(rt.state.drags.allSatisfy { $0.telemetry == pen })
        let handled = rt.dispatchMappedPhasedPointer(phase: .ended, mapped: nil, time: 0.4, telemetry: pen)
        #expect(handled && !rt.pointerCaptured)
        #expect(rt.state.drags.last?.isCancelled == false)
        #expect(rt.state.drags.last?.phase == .up)
        #expect(rt.state.drags.last?.window == Vec2(90, 90))
        #expect(rt.state.drags.last?.telemetry == pen)
        #expect(rt.state.taps.isEmpty)

        rt.dispatchPlatformPointer(id: 42, phase: .started, at: pos, time: 0.5, telemetry: pen)
        let aborted = rt.dispatchMappedPhasedPointer(phase: .cancelled, mapped: nil, time: 0.6, telemetry: pen)
        #expect(aborted && !rt.pointerCaptured)
        #expect(rt.state.drags.last?.phase == .up)
        #expect(rt.state.drags.last?.isCancelled == true)
        #expect(rt.state.drags.last?.telemetry == pen)
        #expect(rt.state.taps.isEmpty)
    }

    @Test func touchTapPreservesFingerAndFollowingMouseHasNoMetrics() {
        let rt = makePad(), pos = Vec2(40, 40)
        let contact = PointerMetrics(pressure: 0.5, contactSize: Vec2(12, 10))
        rt.touchWithMetrics(id: 17, phase: .started, at: pos, time: 0.1, metrics: contact)
        rt.touchWithMetrics(id: 17, phase: .ended, at: pos, time: 0.2, metrics: contact)
        rt.touch(id: 55, phase: .started, at: pos, time: 1)
        rt.touch(id: 55, phase: .ended, at: pos, time: 1.2)
        rt.pointerDown(at: pos, at: 2)
        rt.pointerUp(at: pos, at: 2.1)
        let samples: [PointerTelemetry] = [.touch(17, contact), .touch(55), .mouse]
        #expect(rt.state.any.map(\.telemetry) == samples)
        #expect(rt.state.presses.map(\.telemetry) == samples)
        #expect(rt.state.taps == [true, true, false])
        #expect(rt.state.drags.map(\.telemetry) == samples.flatMap { [$0, $0] })
    }

    @Test func scopedTelemetryRestoresAfterNestedThrow() {
        enum Done: Error { case end }
        let rt = makePad()
        rt.withPointerTelemetry(.pen(1)) {
            do {
                try rt.withPointerTelemetry(.touch(92)) {
                    #expect(rt.currentPointerTelemetry == .touch(92))
                    throw Done.end
                }
            } catch {}
            #expect(rt.currentPointerTelemetry == .pen(1))
        }
        #expect(rt.pointerTelemetry.active == nil)
    }
}

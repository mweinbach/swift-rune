import Testing
@testable import Rune

/// Upstream `9c5896382` (`layer_shell_machine/pinch_tests.rs`), `0e519728c`
/// (`layer_shell_machine/pointer_tests.rs::shift_keeps_finger_and_continuous_scrolls_vertical_and_turns_wheel_notches`).
@Suite struct Sync3355DesktopLayerShellInputPinchPointerTests {
    // MARK: - pinch_tests.rs

    private func step(_ state: inout LayerShellPinch.State, _ event: LayerShellPinch.Event) -> [LayerShellPinch.Effect] {
        LayerShellPinch.step(state: &state, event: event).array
    }

    @Test func waylandPinchScaleDeltaTelescopesAndIgnoresInvalidValues() throws {
        var prev = 1.0
        let r1 = LayerShellPinch.scaleDelta(prevScale: &prev, scale: 1.5)
        let d1 = try #require(r1)
        #expect(abs(d1 - 0.5) < 1e-12)
        let r2 = LayerShellPinch.scaleDelta(prevScale: &prev, scale: 2.0)
        let d2 = try #require(r2)
        #expect(abs(d2 - (2.0 / 1.5 - 1.0)) < 1e-12)

        // Invalid wire scales must not poison prevScale or emit NaN/Inf.
        for bad in [0.0, -0.25, Double.nan, Double.infinity, -Double.infinity] {
            let r = LayerShellPinch.scaleDelta(prevScale: &prev, scale: bad)
            #expect(r == nil, "bad scale \(bad) must be ignored")
        }
        #expect(prev == 2.0)

        let r3 = LayerShellPinch.scaleDelta(prevScale: &prev, scale: 0.5)
        let d3 = try #require(r3)
        #expect(abs(d3 - (-0.75)) < 1e-12)
        let product = (1.0 + d1) * (1.0 + d2) * (1.0 + d3)
        #expect(abs(product - 0.5) < 1e-12, "deltas must telescope back to cumulative scale")
    }

    @Test func waylandPinchRotationNegatesCwToCcwAndStartsLazily() {
        #expect(LayerShellPinch.rotationDelta(0.0) == nil)
        #expect(LayerShellPinch.rotationDelta(.nan) == nil)
        #expect(LayerShellPinch.rotationDelta(.infinity) == nil)
        #expect(LayerShellPinch.rotationDelta(15.0) == -15.0)
        #expect(LayerShellPinch.rotationDelta(-9.5) == 9.5)

        // A pure pinch with zero rotation never emits Rotate effects.
        var state = LayerShellPinch.State.idle
        let b = step(&state, .begin)
        #expect(b == [.pinch(delta: 0, phase: .began)])
        let u = step(&state, .update(scale: 1.25, rotationCwDeg: 0))
        #expect(u == [.pinch(delta: 0.25, phase: .changed)])
        let e = step(&state, .end(cancelled: false))
        #expect(e == [.pinch(delta: 0, phase: .ended)])

        // Once rotation arrives, Rotate begins lazily, continues as Moved, and ends on End/Reset.
        _ = step(&state, .begin)
        let u1 = step(&state, .update(scale: 1.25, rotationCwDeg: 10))
        #expect(u1 == [.pinch(delta: 0.25, phase: .changed), .rotate(degrees: -10, phase: .began)])
        let u2 = step(&state, .update(scale: 1.25, rotationCwDeg: -4))
        #expect(u2 == [.pinch(delta: 0, phase: .changed), .rotate(degrees: 4, phase: .changed)])
        let end = step(&state, .end(cancelled: true))
        #expect(end == [.pinch(delta: 0, phase: .cancelled), .rotate(degrees: 0, phase: .cancelled)])
        #expect(state == .idle)
    }

    @Test func waylandPinchIdleUpdatesResetAndOverlapBehaveCleanly() {
        var state = LayerShellPinch.State.idle
        let idleUpdate = step(&state, .update(scale: 1.5, rotationCwDeg: 5))
        let idleEnd = step(&state, .end(cancelled: false))
        let idleReset = step(&state, .reset)
        #expect(idleUpdate.isEmpty && idleEnd.isEmpty && idleReset.isEmpty)

        _ = step(&state, .begin)
        _ = step(&state, .update(scale: 1.5, rotationCwDeg: 2))
        let reset = step(&state, .reset)
        #expect(reset == [.pinch(delta: 0, phase: .cancelled), .rotate(degrees: 0, phase: .cancelled)])
        #expect(state == .idle)

        // A second Begin without an intervening End closes the previous gesture first.
        _ = step(&state, .begin)
        let overlap = step(&state, .begin)
        #expect(overlap == [.pinch(delta: 0, phase: .cancelled), .pinch(delta: 0, phase: .began)])
    }

    struct PinchState {
        var zoom: Float = 1
        var angle: Float = 0
        var magnifies: [MagnifyEvent] = []
        var rotates: [RotateEvent] = []
    }

    @Test func waylandPinchStateMachineReachesOnMagnifyAndOnRotate() {
        let rt = Runtime(state: PinchState(), viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
            el().size(300, 200)
                .onMagnify { s, ev, _ in
                    s.zoom *= 1 + ev.delta
                    s.magnifies.append(ev)
                    return true
                }
                .onRotate { s, ev, _ in
                    s.angle += ev.degrees
                    s.rotates.append(ev)
                    return true
                }
        }
        _ = rt.frame(at: 0)
        rt.pointerMove(to: Vec2(140, 90), at: 0)

        var state = LayerShellPinch.State.idle
        let events: [LayerShellPinch.Event] = [
            .begin,
            .update(scale: 1.5, rotationCwDeg: 0),
            .update(scale: 2.0, rotationCwDeg: 12),
            .end(cancelled: false),
        ]
        for ev in events {
            let effects = LayerShellPinch.step(state: &state, event: ev)
            let handled = LayerShellPinch.dispatch(effects, to: rt, at: rt.pointerPosition, now: 0)
            #expect(handled)
        }
        _ = rt.frame(at: 0.016)

        #expect(rt.state.magnifies.count == 4)
        #expect(rt.state.magnifies.allSatisfy { $0.x == 140 && $0.y == 90 })
        #expect(rt.state.magnifies.map(\.phase) == [.began, .changed, .changed, .ended])
        #expect(abs(rt.state.zoom - 2.0) < 1e-5, "telescoped zoom: \(rt.state.zoom)")

        #expect(rt.state.rotates.count == 2)
        #expect(rt.state.rotates.map(\.phase) == [.began, .ended])
        #expect(abs(rt.state.angle - (-12.0)) < 1e-5, "CCW rotation: \(rt.state.angle)")

        #expect(rt.state.magnifies.last?.cancelled == false)
        #expect(rt.state.rotates.last?.cancelled == false)
        for event in [LayerShellPinch.Event.begin, .update(scale: 1.25, rotationCwDeg: 2),
                      LayerShellPinch.gdkEvent(phase: 3, scale: 1.25, angleDeltaDegrees: 0)] {
            let effects = LayerShellPinch.step(state: &state, event: event)
            #expect(LayerShellPinch.dispatch(effects, to: rt, at: rt.pointerPosition, now: 0.02))
        }
        #expect(rt.state.magnifies.last?.phase == .ended && rt.state.magnifies.last?.cancelled == true)
        #expect(rt.state.rotates.last?.phase == .ended && rt.state.rotates.last?.cancelled == true)
    }

    // MARK: - pointer_tests.rs (0e519728c)

    private func expectFrame(
        _ state: inout LayerShellPointer.State,
        _ events: [LayerShellPointer.Event],
        _ expected: LayerShellPointer.WheelInput,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        for event in events { _ = LayerShellPointer.step(state: &state, event: event) }
        let got = LayerShellPointer.step(state: &state, event: .frame(mods: expected.mods, framed: true)).array
        #expect(got == [.wheel(expected)], sourceLocation: sourceLocation)
    }

    @Test func shiftKeepsFingerAndContinuousScrollsVerticalAndTurnsWheelNotches() {
        var state = LayerShellPointer.State.initial
        let shift = Mods(shift: true)
        let gain = Float(LayerShellPointer.fingerPointsPerAxisUnit)

        // Finger vertical swipe with Shift held keeps (0, -24) on Began, Moved and Ended.
        expectFrame(&state, [.axisSource(.finger), .axis(axis: .vertical, value: 2.0)], .init(dx: 0, dy: -2 * gain, ticks: nil, mods: shift, phase: .began, precise: true, notch: false, pinch: true))
        expectFrame(&state, [.axisSource(.finger), .axis(axis: .vertical, value: 1.5)], .init(dx: 0, dy: -1.5 * gain, ticks: nil, mods: shift, phase: .changed, precise: true, notch: false, pinch: true))
        expectFrame(&state, [.axisSource(.finger), .axis(axis: .vertical, value: 1.0), .axisStop(axis: .vertical)], .init(dx: 0, dy: -1 * gain, ticks: nil, mods: shift, phase: .ended, precise: true, notch: false, pinch: true))

        // A sideways finger swipe with Shift stays horizontal, distinct from the vertical one.
        expectFrame(&state, [.axisSource(.finger), .axis(axis: .horizontal, value: 2.0)], .init(dx: -2 * gain, dy: 0, ticks: nil, mods: shift, phase: .began, precise: true, notch: false, pinch: true))
        _ = LayerShellPointer.step(state: &state, event: .reset)

        // Continuous vertical scroll with Shift also stays vertical.
        expectFrame(&state, [.axisSource(.continuous), .axis(axis: .vertical, value: 2.0)], .init(dx: 0, dy: -2 * gain, ticks: nil, mods: shift, phase: .began, precise: true, notch: false, pinch: true))
        _ = LayerShellPointer.step(state: &state, event: .reset)

        // Mouse-wheel notch (value120 = -120) still turns horizontal to (120, 0).
        expectFrame(&state, [.axisSource(.wheel), .axisValue120(axis: .vertical, value120: -120)], .init(dx: LayerShellPointer.wheelLinePoints, dy: 0, ticks: nil, mods: shift, phase: .changed, precise: false, notch: true, pinch: true))

        // Wheel axis-only frame between detents (unphased) still turns horizontal.
        expectFrame(&state, [.axisSource(.wheel), .axis(axis: .vertical, value: 5.0)], .init(dx: -5, dy: 0, ticks: nil, mods: shift, phase: .changed, precise: true, notch: false, pinch: true))
    }

    struct WheelSeen {
        var seen: [WheelEvent] = []
    }

    /// The machine's wheel output reaching `onWheel`: a vertical and a sideways finger swipe with
    /// Shift stay distinguishable (upstream routes them through `wheel_core`).
    @Test func shiftFingerSwipesReachOnWheelWithTheirOwnAxes() {
        let rt = Runtime(state: WheelSeen(), viewport: Vec2(200, 200), pixelScale: 1) { _, _ in
            col().size(200, 200).child(
                col().key("list").size(200, 200).scrollXY()
                    .onWheel { s, ev, _ in s.seen.append(ev); return true }
                    .child(el().size(2000, 2000))
            )
        }
        _ = rt.frame(at: 0)
        rt.pointerMove(to: Vec2(100, 100), at: 0)
        let shift = Mods(shift: true)
        var ptr = LayerShellPointer.State.initial
        func deliver(_ events: [LayerShellPointer.Event]) {
            for event in events { _ = LayerShellPointer.step(state: &ptr, event: event) }
            for case .wheel(let w) in LayerShellPointer.step(state: &ptr, event: .frame(mods: shift, framed: true)) {
                rt.wheel(WheelEvent(dx: w.dx, dy: w.dy, precise: w.precise, notch: w.notch, phase: w.phase, mods: w.mods), at: Vec2(100, 100), now: 0)
            }
        }
        deliver([.axisSource(.finger), .axis(axis: .vertical, value: 2.0)])
        deliver([.axisStop(axis: .vertical)])
        deliver([.axisSource(.finger), .axis(axis: .horizontal, value: 2.0)])
        deliver([.axisStop(axis: .horizontal)])
        _ = rt.frame(at: 1.0 / 60.0)
        #expect(rt.state.seen.count >= 3)
        guard rt.state.seen.count >= 3 else { return }
        #expect(rt.state.seen[0].dx == 0 && rt.state.seen[0].dy == -24 && rt.state.seen[0].mods.shift)
        #expect(rt.state.seen[2].dx == -24 && rt.state.seen[2].dy == 0 && rt.state.seen[2].mods.shift)
    }
}

// Wayland `zwp_pointer_gesture_pinch_v1` cumulative-scale-to-incremental-delta state machine
// (`platform/layer_shell_machine/pinch.rs`, upstream `9c5896382`), used by Wayland layer-shell
// overlays and kept platform-neutral so it is tested on every host. Matches vendored winit's
// `pointer_gestures` backend and macOS `NSEvent.magnification` / `rotation` semantics.

/// `zwp_pointer_gesture_pinch_v1` stream → Rune `onMagnify` / `onRotate` gesture events
/// (`layer_shell_machine::pinch`).
public enum LayerShellPinch {
    /// Active gesture phase for one pinch stream (`pinch::State`).
    public enum State: Sendable, Equatable {
        /// No pinch gesture is in progress.
        case idle
        /// A pinch has begun with cumulative scale `prevScale` (initially `1.0`); `rotated` once
        /// a non-zero rotation has started the paired rotate gesture.
        case active(prevScale: Double, rotated: Bool)

        public static let initial: State = .idle
    }

    /// Wire events from `zwp_pointer_gesture_pinch_v1` plus focus/lifecycle resets (`pinch::Event`).
    public enum Event: Sendable, Equatable {
        case begin
        /// `scale` is cumulative since `begin`; `rotationCwDeg` is the incremental clockwise turn.
        case update(scale: Double, rotationCwDeg: Double)
        case end(cancelled: Bool)
        /// Pointer left the surface, the seat lost pointer capability, or the surface drained while hidden.
        case reset
    }

    /// Incremental gesture events for `onMagnify` and `onRotate` (`pinch::Effect`).
    public enum Effect: Sendable, Equatable {
        case pinch(delta: Double, phase: GesturePhase)
        case rotate(degrees: Float, phase: GesturePhase)
    }

    /// Converts Wayland's cumulative pinch `scale` (relative to `begin`, initially `1.0`) into an
    /// incremental magnification delta `scale / prevScale - 1.0` matching macOS `PinchGesture`
    /// (`newZoom = zoom * (1.0 + delta)`). Rejects non-finite or non-positive scales without
    /// disturbing `prevScale` (`pinch::scale_delta`).
    public static func scaleDelta(prevScale: inout Double, scale: Double) -> Double? {
        guard scale.isFinite, scale > 0 else { return nil }
        let delta = scale / prevScale - 1.0
        guard delta.isFinite else { return nil }
        prevScale = scale
        return delta
    }

    /// Converts Wayland's incremental clockwise rotation in degrees into Rune's counterclockwise
    /// `RotateEvent.degrees` (matching winit's `RotationGesture` and macOS) (`pinch::rotation_delta`).
    public static func rotationDelta(_ rotationCwDeg: Double) -> Float? {
        guard rotationCwDeg.isFinite, rotationCwDeg != 0 else { return nil }
        let ccw = -Float(rotationCwDeg)
        return ccw.isFinite && ccw != 0 ? ccw : nil
    }

    /// Advances `state` for one `zwp_pointer_gesture_pinch_v1` or reset event (`pinch::step`).
    public static func step(state: inout State, event: Event) -> Effects<Effect> {
        var effects = Effects<Effect>.none
        switch event {
        case .begin:
            if case .active(_, let rotated) = state {
                effects.push(.pinch(delta: 0, phase: .cancelled))
                if rotated {
                    effects.push(.rotate(degrees: 0, phase: .cancelled))
                }
            }
            state = .active(prevScale: 1.0, rotated: false)
            effects.push(.pinch(delta: 0, phase: .began))
        case .update(let scale, let rotationCwDeg):
            guard case .active(var prevScale, var rotated) = state else { return effects }
            if let delta = scaleDelta(prevScale: &prevScale, scale: scale) {
                effects.push(.pinch(delta: delta, phase: .changed))
            }
            if let degrees = rotationDelta(rotationCwDeg) {
                let phase: GesturePhase
                if !rotated {
                    rotated = true
                    phase = .began
                } else {
                    phase = .changed
                }
                effects.push(.rotate(degrees: degrees, phase: phase))
            }
            state = .active(prevScale: prevScale, rotated: rotated)
        case .end, .reset:
            guard case .active(_, let rotated) = state else { return effects }
            state = .idle
            let phase: GesturePhase = event == .end(cancelled: false) ? .ended : .cancelled
            effects.push(.pinch(delta: 0, phase: phase))
            if rotated {
                effects.push(.rotate(degrees: 0, phase: phase))
            }
        }
        return effects
    }

    /// Maps a GTK `GdkEventTouchpadPinch` (which GDK's Wayland backend builds from
    /// `zwp_pointer_gesture_pinch_v1` for the surface it targets) onto the wire event: `phase` is
    /// `GdkTouchpadGesturePhase` (0 begin, 1 update, 2 end, 3 cancel), `scale` is cumulative since
    /// begin, and `angleDeltaDegrees` is GDK's incremental `angle_delta` converted to degrees
    /// (positive = clockwise, as on the Wayland wire).
    public static func gdkEvent(phase: Int32, scale: Double, angleDeltaDegrees: Double) -> Event {
        switch phase {
        case 0: return .begin
        case 1: return .update(scale: scale, rotationCwDeg: angleDeltaDegrees)
        case 3: return .end(cancelled: true)
        default: return .end(cancelled: false)
        }
    }

    /// Delivers pinch effects to `runtime` at the current pointer position, mirroring
    /// `overlay/draw/mod.rs`'s `Input::Pinch` / `Input::Rotate` arms (`host_events::magnify` /
    /// `host_events::rotate`). Returns whether any handler consumed an event.
    @discardableResult
    public static func dispatch<S>(
        _ effects: Effects<Effect>,
        to runtime: Runtime<S>,
        at windowPos: Vec2,
        now: Double = 0
    ) -> Bool {
        var handled = false
        for effect in effects {
            switch effect {
            case .pinch(let delta, let phase):
                let ev = MagnifyEvent(delta: Float(delta), phase: phase == .cancelled ? .ended : phase,
                                      cancelled: phase == .cancelled)
                if runtime.magnify(ev, at: windowPos, now: now) { handled = true }
            case .rotate(let degrees, let phase):
                let ev = RotateEvent(degrees: degrees, phase: phase == .cancelled ? .ended : phase,
                                     cancelled: phase == .cancelled)
                if runtime.rotate(ev, at: windowPos, now: now) { handled = true }
            }
        }
        return handled
    }
}

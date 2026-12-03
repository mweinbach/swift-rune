import Foundation
import RuneMotion

// MARK: - Trackpad Momentum (`crates/rune/src/runtime/scroll/trackpad.rs`, upstream 93b148549)
//
// Phased trackpad panning, elastic edge rubber-band, and release momentum for hosts without
// OS-supplied trackpad momentum (Linux and BSDs: Wayland `wl_pointer` finger/continuous scroll
// on both regular windows and layer-shell overlays).
//
// While fingers are on the trackpad (`GesturePhase.began` .. `GesturePhase.ended`), unclaimed
// precise scroll deltas drive Rune's touch-scroll rubber-band and momentum machinery
// (`TouchScrollMachine`, `runtime/scroll/touch.rs`), tracking recent travel in a fixed rolling
// window so lifting in motion coasts with exponential deceleration (`SCROLL_DECAY`), overshoots
// and rebounds cleanly at list ends, and stops dead when the fingers rest before lifting or under
// reduced motion.

/// Pure trackpad pan / rubber-band / release-velocity machine (`scroll/trackpad.rs`).
public enum TrackpadMomentum {
    /// Native desktop hosts without OS-supplied trackpad momentum or edge bounce (Linux and BSDs).
    /// macOS AppKit sends its own momentum phases; Windows precision touchpads and web browsers do
    /// not send phased trackpad scroll pairs here (`trackpad.rs::NATIVE_DEFAULT`).
    public static let nativeDefault: Bool = {
        #if os(Linux) || os(FreeBSD) || os(OpenBSD)
        return true
        #else
        return false
        #endif
    }()

    /// Rolling window (seconds) over which release velocity is measured before finger lift.
    static let velocityWindow: Double = 0.06
    /// Fingers held still this long (seconds) before lifting release with zero momentum, matching
    /// `input/touch_machine.rs::FLING_HOLD`.
    static let flingHold: Double = 0.10
    /// Minimum release speed (points per second) required to engage momentum coasting.
    static let minCoastVelocity: Float = 40.0
    /// Maximum release speed (points per second), matching `TouchEffect.fling`.
    static let maxCoastVelocity: Float = 8000.0
    /// Capacity of the fixed velocity sample buffer.
    static let samples: Int = 16

    /// Rubber-band resistance coefficient and asymptote dimension, matching `TouchEffect.pan`.
    static let rubberCoeff: Double = 0.55
    static let rubberDim: Double = 300.0

    /// Inverse of `TouchEffect.pan`'s rubber-band curve (`edge + over * c / (1 + |over| * c / d)`),
    /// so catching an overscrolled viewport mid-bounce starts panning from its current visual
    /// offset with zero jump (`trackpad.rs::inv_rubber_band`).
    public static func invRubberBand(_ offset: Double, max: Double) -> Double {
        let edge = Swift.min(Swift.max(offset, 0.0), Swift.max(max, 0.0))
        let pulled = offset - edge
        if pulled == 0.0 { return offset }
        let absP = Swift.min(abs(pulled), rubberDim * 0.99)
        let over = absP / (rubberCoeff * (1.0 - absP / rubberDim))
        return edge + (pulled < 0 ? -over : over)
    }

    /// One `(time, cumulative_travel)` sample of a trackpad pan.
    public struct Sample: Sendable, Equatable {
        public var at: Double
        public var pos: Float
    }

    /// Fixed-capacity rolling history of `(time, cumulative_travel)` samples for a trackpad pan.
    /// Resets its anchor when travel reverses direction so a quick back-and-forth flings in the
    /// final direction (`trackpad.rs::VelocityTrack`).
    public struct VelocityTrack: Sendable, Equatable {
        var buf: [Sample]
        var dir: Int8

        /// Starts a velocity history anchored at `(at, pos)`.
        init(at: Double, pos: Float) {
            buf = [Sample(at: at, pos: pos)]
            buf.reserveCapacity(TrackpadMomentum.samples)
            dir = 0
        }

        static func sign(_ delta: Float) -> Int8 { delta > 0 ? 1 : (delta < 0 ? -1 : 0) }

        /// Records a movement of `delta` arriving at `at` reaching cumulative `pos`.
        mutating func record(at: Double, delta: Float, pos: Float) {
            let sign = Self.sign(delta)
            if sign != 0, dir != 0, sign != dir, let anchor = buf.last {
                buf.removeAll(keepingCapacity: true)
                buf.append(anchor)
            }
            if sign != 0 { dir = sign }
            if let last = buf.last, abs(at - last.at) <= 1e-9 {
                buf[buf.count - 1].pos = pos
                return
            }
            if buf.count >= TrackpadMomentum.samples { buf.removeFirst() }
            buf.append(Sample(at: at, pos: pos))
        }

        /// Release speed (points per second) when fingers lift at `now`, or `0` when fingers
        /// rested for at least `flingHold`, moved slower than `minCoastVelocity`, or had no
        /// measurable time span.
        public func releaseVelocity(now: Double) -> Float {
            let n = buf.count
            if n < 2 { return 0 }
            let newest = buf[n - 1]
            if now - newest.at >= TrackpadMomentum.flingHold { return 0 }
            let cutoff = newest.at - TrackpadMomentum.velocityWindow
            var oldestIdx = n - 1
            while oldestIdx > 0 && buf[oldestIdx - 1].at >= cutoff { oldestIdx -= 1 }
            if oldestIdx == n - 1 {
                // Single slow interval between `velocityWindow` and `flingHold`.
                if newest.at - buf[n - 2].at < TrackpadMomentum.flingHold {
                    oldestIdx = n - 2
                } else {
                    return 0
                }
            }
            let oldest = buf[oldestIdx]
            let dt = newest.at - oldest.at
            if dt <= 1e-6 { return 0 }
            let v = (newest.pos - oldest.pos) / Float(dt)
            if !v.isFinite || abs(v) < TrackpadMomentum.minCoastVelocity { return 0 }
            return Swift.min(Swift.max(v, -TrackpadMomentum.maxCoastVelocity), TrackpadMomentum.maxCoastVelocity)
        }
    }

    /// Phase of a synthesized-momentum trackpad pan gesture (`trackpad.rs::State`).
    public enum State: Sendable, Equatable {
        /// No trackpad pan is active.
        case idle
        /// `GesturePhase.began` arrived at `at`, waiting for the first unclaimed non-zero delta
        /// to pick the scroll viewport and axis.
        case armed(at: Double)
        /// Fingers are actively panning viewport `id` along `horizontal` with cumulative `travel`
        /// and rolling velocity history `vel`.
        case panning(id: NodeId, horizontal: Bool, travel: Float, vel: VelocityTrack)

        /// The viewport and axis currently being panned, while fingers are down.
        public var panning: (id: NodeId, horizontal: Bool)? {
            if case .panning(let id, let horizontal, _, _) = self { return (id, horizontal) }
            return nil
        }
    }

    /// Events fed into the trackpad pan state machine (`trackpad.rs::Event`).
    public enum Event: Sendable, Equatable {
        /// Fingers touched down to start a phased trackpad gesture (`GesturePhase.began`).
        case began(now: Double)
        /// An unclaimed precise scroll delta `delta` arrived for viewport `id` on `horizontal`.
        case delta(id: NodeId, horizontal: Bool, delta: Float, now: Double)
        /// Fingers lifted (`GesturePhase.ended` / `.cancelled`).
        case ended(now: Double)
        /// Pointer left, window lost focus, or gesture was cancelled externally.
        case lost
    }

    /// Side effects requested by `step` (`trackpad.rs::Effect`).
    public enum Effect: Sendable, Equatable {
        /// Halt any in-flight coasting momentum (holding an overscrolled viewport where caught).
        case `catch`
        /// Release a caught viewport when the gesture ended without panning so any overscroll settles.
        case releaseCatch
        /// Begin panning viewport `id` on `horizontal` from its current unstretched offset.
        case startPan(id: NodeId, horizontal: Bool)
        /// Apply cumulative `travel` points to viewport `id` on `horizontal` (with rubber-band).
        case pan(id: NodeId, horizontal: Bool, travel: Float)
        /// End panning on viewport `id` and coast/rebound with release `velocity` (points/sec).
        case end(id: NodeId, horizontal: Bool, velocity: Float)
    }

    /// Pure transition function for trackpad pan, rubber-band, and momentum release
    /// (`trackpad.rs::step`).
    @discardableResult
    public static func step(_ state: inout State, _ event: Event) -> Effects<Effect> {
        switch (state, event) {
        case (.idle, .began(let now)):
            state = .armed(at: now)
            return .one(.catch)
        case (.armed(let at), .began(let now)):
            if abs(now - at) > 1e-9 { state = .armed(at: now) }
            return .none
        case (.panning(let id, let horizontal, _, _), .began(let now)):
            state = .armed(at: now)
            return .two(.end(id: id, horizontal: horizontal, velocity: 0), .catch)
        case (.idle, .delta(let id, let horizontal, let delta, let now)):
            var vel = VelocityTrack(at: now, pos: delta)
            vel.dir = VelocityTrack.sign(delta)
            state = .panning(id: id, horizontal: horizontal, travel: delta, vel: vel)
            return .two(.startPan(id: id, horizontal: horizontal), .pan(id: id, horizontal: horizontal, travel: delta))
        case (.armed(let at), .delta(let id, let horizontal, let delta, let now)):
            var vel: VelocityTrack
            if abs(now - at) > 1e-9 {
                vel = VelocityTrack(at: at, pos: 0)
                vel.record(at: now, delta: delta, pos: delta)
            } else {
                vel = VelocityTrack(at: now, pos: delta)
                vel.dir = VelocityTrack.sign(delta)
            }
            state = .panning(id: id, horizontal: horizontal, travel: delta, vel: vel)
            return .two(.startPan(id: id, horizontal: horizontal), .pan(id: id, horizontal: horizontal, travel: delta))
        case (.panning(let cur, let curH, var travel, var vel), .delta(let id, let horizontal, let delta, let now)):
            if cur == id && curH == horizontal {
                travel += delta
                vel.record(at: now, delta: delta, pos: travel)
                state = .panning(id: cur, horizontal: curH, travel: travel, vel: vel)
                return .one(.pan(id: cur, horizontal: curH, travel: travel))
            }
            var next = VelocityTrack(at: now, pos: delta)
            next.dir = VelocityTrack.sign(delta)
            state = .panning(id: id, horizontal: horizontal, travel: delta, vel: next)
            var effects = Effects<Effect>.none
            effects.push(.end(id: cur, horizontal: curH, velocity: 0))
            effects.push(.startPan(id: id, horizontal: horizontal))
            effects.push(.pan(id: id, horizontal: horizontal, travel: delta))
            return effects
        case (.idle, .ended), (.idle, .lost):
            return .none
        case (.armed, .ended), (.armed, .lost):
            state = .idle
            return .one(.releaseCatch)
        case (.panning(let id, let horizontal, _, let vel), .ended(let now)):
            let velocity = vel.releaseVelocity(now: now)
            state = .idle
            return .one(.end(id: id, horizontal: horizontal, velocity: velocity))
        case (.panning(let id, let horizontal, _, _), .lost):
            state = .idle
            return .one(.end(id: id, horizontal: horizontal, velocity: 0))
        }
    }
}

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
    /// Sixteen fixed slots are sufficient for the 60ms velocity window at
    /// 240Hz. Retain the peak across sub-six-point reversals so a noisy
    /// lift cannot accidentally launch momentum in the opposite direction.
    public struct VelocityTrack: Sendable, Equatable {
        private var times = SIMD16<Double>.zero
        private var positions = SIMD16<Float>.zero
        private var peak: Float = 0
        private var head: UInt8 = 0
        private var count: UInt8 = 0
        private var peakAge: UInt8 = 0
        private var direction: Int8 = 0

        init(at: Double, pos: Float, direction: Int8 = 0) {
            guard at.isFinite, pos.isFinite else { return }
            push(at: at, pos: pos)
            peak = pos
            peakAge = direction == 0 ? 0 : 1
            self.direction = direction
        }

        static func sign(_ delta: Float) -> Int8 { delta > 0 ? 1 : (delta < 0 ? -1 : 0) }

        @inline(__always)
        private func back(_ k: Int) -> Int { (Int(head) - 1 - k) & 15 }

        private mutating func push(at: Double, pos: Float) {
            times[Int(head)] = at
            positions[Int(head)] = pos
            head = (head + 1) & 15
            count = min(count + 1, UInt8(TrackpadMomentum.samples))
        }

        mutating func record(at: Double, delta: Float, pos: Float) {
            guard at.isFinite, delta.isFinite, pos.isFinite else { return }
            let last = back(0)
            guard count == 0 || at >= times[last] - 1e-9 else { return }
            if count == 0 || at - times[last] >= TrackpadMomentum.flingHold {
                self = Self(at: at, pos: pos, direction: Self.sign(delta))
                return
            }
            var pullback = false
            if direction == 0 {
                direction = Self.sign(delta)
                if direction != 0 {
                    peak = pos
                    peakAge = 1
                }
            } else {
                let shift = (Double(pos) - Double(peak)) * Double(direction)
                if shift >= 0 {
                    peak = pos
                    peakAge = 1
                } else if shift <= -6 {
                    count = min(count, max(peakAge, 1))
                    direction = -direction
                    peak = pos
                    peakAge = 1
                } else {
                    pullback = true
                }
            }
            if at - times[last] <= 1e-9 {
                positions[last] = pos
            } else {
                push(at: at, pos: pos)
                if pullback { peakAge = min(count, peakAge + 1) }
            }
        }

        /// Center the fit relative to the newest sample before computing
        /// covariance. This preserves tiny deltas in large host-clock epochs.
        public func releaseVelocity(now: Double) -> Float {
            guard now.isFinite, count >= 2 else { return 0 }
            let t = times[back(0)]
            guard now - t < TrackpadMomentum.flingHold else { return 0 }
            var n = 1
            while n < Int(count) && t - times[back(n)] <= TrackpadMomentum.velocityWindow { n += 1 }
            if n == 1 {
                guard t - times[back(1)] < TrackpadMomentum.flingHold else { return 0 }
                n = 2
            }
            let span = t - times[back(n - 1)]
            guard span.isFinite, span > 1e-6 else { return 0 }
            let x = Double(positions[back(0)])
            var sumT = 0.0, sumX = 0.0
            for k in 0..<n {
                let i = back(k)
                sumT += times[i] - t
                sumX += Double(positions[i]) - x
            }
            let invN = 1.0 / Double(n)
            let meanT = sumT * invN, meanX = sumX * invN
            var variance = 0.0, covariance = 0.0
            for k in 0..<n {
                let i = back(k)
                let dt = (times[i] - t) - meanT
                let dx = (Double(positions[i]) - x) - meanX
                variance += dt * dt
                covariance += dt * dx
            }
            guard variance.isFinite, variance > 1e-13 else { return 0 }
            let slope = covariance / variance
            guard slope.isFinite, abs(slope) >= Double(TrackpadMomentum.minCoastVelocity) else { return 0 }
            let cap = Double(TrackpadMomentum.maxCoastVelocity)
            return Float(min(max(slope, -cap), cap))
        }
    }

    /// Phase of a synthesized-momentum trackpad pan gesture.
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
            let vel = VelocityTrack(at: now, pos: delta, direction: VelocityTrack.sign(delta))
            state = .panning(id: id, horizontal: horizontal, travel: delta, vel: vel)
            return .two(.startPan(id: id, horizontal: horizontal), .pan(id: id, horizontal: horizontal, travel: delta))
        case (.armed(let at), .delta(let id, let horizontal, let delta, let now)):
            var vel: VelocityTrack
            if now - at > 1e-9 {
                vel = VelocityTrack(at: at, pos: 0)
                vel.record(at: now, delta: delta, pos: delta)
            } else {
                vel = VelocityTrack(at: now, pos: delta, direction: VelocityTrack.sign(delta))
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
            let next = VelocityTrack(at: now, pos: delta, direction: VelocityTrack.sign(delta))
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

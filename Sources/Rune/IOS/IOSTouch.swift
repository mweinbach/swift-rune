// Pure UIKit `UITouch` phase mapping, coordinate sanitization, and active-finger tracking
// (`crates/rune/src/platform/ios/touch.rs`, upstream ca92ffe61).
//
// Compiled on every platform so host unit tests verify touch translation, deduplication, and
// background cancellation without a device or simulator.

/// UIKit `UITouch` conversions used by `RuneIOSView`.
public enum IOSTouch {
    /// `UITouchPhaseBegan` (0).
    public static let phaseBegan = 0
    /// `UITouchPhaseMoved` (1).
    public static let phaseMoved = 1
    /// `UITouchPhaseStationary` (2): the finger did not move; skipped to avoid redundant moves.
    public static let phaseStationary = 2
    /// `UITouchPhaseEnded` (3).
    public static let phaseEnded = 3
    /// `UITouchPhaseCancelled` (4).
    public static let phaseCancelled = 4

    /// Maximum simultaneous active touches tracked by one view (iPad supports up to 11).
    public static let maxActiveTouches = 16

    /// Maps UIKit's `UITouchPhase` raw integer to a Rune `TouchPhase`. Stationary and
    /// hover/region phases return `nil`.
    public static func phase(fromRaw raw: Int) -> TouchPhase? {
        switch raw {
        case phaseBegan: return .started
        case phaseMoved: return .moved
        case phaseEnded: return .ended
        case phaseCancelled: return .cancelled
        default: return nil
        }
    }

    /// Converts a live `UITouch` object address into a stable Rune touch identifier. UIKit
    /// reuses the same `UITouch` object for the entire lifetime of one finger contact.
    @inlinable
    public static func touchID(fromPointer pointer: UInt) -> UInt64 {
        UInt64(pointer)
    }

    /// Sanitizes a UIKit `CGPoint` in logical view points. Rejects non-finite coordinates.
    @inlinable
    public static func sanitizePoint(_ x: Float, _ y: Float) -> SIMD2<Float>? {
        x.isFinite && y.isFinite ? SIMD2(x, y) : nil
    }

    /// Sanitizes a `UITouch.timestamp` (seconds since boot).
    @inlinable
    public static func sanitizeTimestamp(_ seconds: Double) -> Double {
        seconds.isFinite && seconds >= 0 ? seconds : 0
    }
}

/// Tracks active finger contacts so stray moves/ends are dropped and every live contact can be
/// cleanly cancelled when the view detaches or the app enters the background (`TouchTracker`).
public struct IOSTouchTracker: Sendable, Equatable {
    private var active: [UInt64] = []

    public init() {}

    /// Records one touch transition and returns `true` when it should be forwarded to Rune.
    public mutating func record(_ id: UInt64, _ phase: TouchPhase) -> Bool {
        switch phase {
        case .started:
            guard !active.contains(id), active.count < IOSTouch.maxActiveTouches else { return false }
            active.append(id)
            return true
        case .moved:
            return active.contains(id)
        case .ended, .cancelled:
            guard let index = active.firstIndex(of: id) else { return false }
            // `Vec::swap_remove`.
            active.swapAt(index, active.count - 1)
            active.removeLast()
            return true
        }
    }

    /// Drains every currently active touch ID in registration order so the host can emit
    /// `.cancelled` for each finger when backgrounded or detached.
    public mutating func cancelAll() -> [UInt64] {
        defer { active.removeAll() }
        return active
    }

    /// Number of currently active fingers.
    public var activeCount: Int { active.count }
}

/// A UIKit sample taken while the underlying UITouch is valid. The runtime
/// never keeps a UITouch (or an event's temporary coalesced touch objects).
public struct IOSTouchTelemetry: Sendable, Equatable {
    public var rawType: Int
    public var force: Double
    public var maxForce: Double
    public var altitudeRadians: Double?
    public var azimuthRadians: Double?
    public var rollRadians: Double?
    public var majorRadius: Double

    public init(
        rawType: Int = 0, force: Double = 0, maxForce: Double = 0,
        altitudeRadians: Double? = nil, azimuthRadians: Double? = nil,
        rollRadians: Double? = nil, majorRadius: Double = 0
    ) {
        self.rawType = rawType
        self.force = force
        self.maxForce = maxForce
        self.altitudeRadians = altitudeRadians
        self.azimuthRadians = azimuthRadians
        self.rollRadians = rollRadians
        self.majorRadius = majorRadius
    }

    public var kind: PointerKind {
        switch rawType {
        case 2: return .pen
        case 3: return .mouse
        default: return .touch
        }
    }

    internal func sample(id: UInt64) -> PointerTelemetry {
        if kind == .mouse { return .init(id: id) }
        var metrics = PointerMetrics(pressure: PointerMetrics.calibratedPressure(force, maximum: maxForce))
        if let altitudeRadians, let azimuthRadians {
            let tilt = PointerMetrics.tilt(altitude: Float(altitudeRadians), azimuth: Float(azimuthRadians))
            metrics = metrics.withTilt(tilt.x, tilt.y)
        }
        if let rollRadians, rollRadians.isFinite {
            metrics = metrics.withTwist(Float(rollRadians) * 180 / .pi)
        }
        if majorRadius.isFinite, majorRadius > 0 {
            let diameter = Float(majorRadius * 2)
            metrics = metrics.withContactSize(diameter, diameter)
        }
        return .init(kind: kind, id: id, metrics: kind == .pen || !metrics.isEmpty ? metrics : nil)
    }
}

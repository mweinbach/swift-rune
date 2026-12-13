/// Why a redraw was unable to acquire or present a drawable.
public enum FrameSkip: String, Hashable, Sendable, Codable {
    case timeout
    case covered
    case surface

    public init(_ missed: SurfaceMissed) {
        switch missed {
        case .timeout: self = .timeout
        case .occluded: self = .covered
        case .outdated, .unconfigured: self = .surface
        }
    }
}

/// Per-attempt state restored when a nested redraw scope exits.
public struct SavedAttempt: Sendable {
    let observation: (enabled: Bool, epoch: UInt64)?
    let cache: FrameCacheCounts?
    let gpuStats: FrameGpuStats?
}

/// Dispatches after the runtime latch belong to the next frame. A skip
/// drops all input, an unchanged frame consumes only its own input.
struct FrameInputLatency {
    private var latched = false
    private var current: Double?
    private var next: Double?

    mutating func note(_ at: Double) {
        if latched { next = at } else { current = at }
    }

    mutating func latch() {
        if let next { current = next }
        next = nil
        latched = true
    }

    mutating func drawn(at: Double) -> Duration? {
        defer { unchanged() }
        guard let current, at.isFinite, current.isFinite else { return nil }
        let length = max(0, at - current)
        if let nanos = Int64(exactly: (length * 1_000_000_000).rounded()) {
            return .nanoseconds(nanos)
        }
        return length < Double(Int64.max) ? .seconds(length) : .seconds(Int64.max)
    }

    mutating func unchanged() {
        latched = false
        current = next
        next = nil
    }
}

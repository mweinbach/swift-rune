import Foundation

/// A thread-safe gate shared by observers and the monitor. A frame samples
/// the enabled bit and epoch together, so a toggle cannot split a stage.
public final class FrameGate: @unchecked Sendable {
    private let lock = NSLock()
    private var bits: UInt64

    public init(enabled: Bool) { bits = enabled ? 1 : 0 }
    public convenience init(_ enabled: Bool) { self.init(enabled: enabled) }

    public var enabled: Bool { state().enabled }

    public func state() -> (enabled: Bool, epoch: UInt64) {
        lock.lock()
        let raw = bits
        lock.unlock()
        return (raw & 1 != 0, raw >> 1)
    }

    public func setEnabled(_ enabled: Bool) {
        lock.lock()
        if (bits & 1 != 0) != enabled {
            bits = (((bits >> 1) &+ 1) << 1) | (enabled ? 1 : 0)
        }
        lock.unlock()
    }
}

/// Lifecycle event delivered to `App.onFrameObservationWhen`.
public enum FrameObservation: Equatable, Sendable {
    case stage(FrameStageEvent)
    case fastPaths(FrameFastPaths)
    case encoded(FrameEncoded)
    /// A completed hardware timestamp correlated by frame sequence.
    case gpuTime(CompletedGpuTime)
    /// Adapter, driver and swapchain metadata for this window.
    case gpuMeta(GpuMeta)
    /// A nested host interrupted exclusive UI-thread attribution.
    case interrupted
}

/// The final content rectangle of a programmatic window frame request,
/// including requests replaced by newer ones before they could settle.
public struct FrameLanded: Equatable, Sendable {
    public var frame: [Float]
    public var superseded: Bool

    public init(frame: [Float], superseded: Bool) {
        precondition(frame.count == 4, "FrameLanded expects [x, y, width, height]")
        self.frame = frame
        self.superseded = superseded
    }
}

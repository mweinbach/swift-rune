import Foundation

/// Lifecycle events emitted for GPU startup and first present (`crates/rune/src/render/gpu_events.rs`).
public enum GpuEvent: Sendable, Equatable {
    case starting
    case drew
}

/// Opaque handle returned by `onGpu(_:)` so callers/tests can unregister a listener.
public struct GpuEventListenerToken: Hashable, Sendable {
    fileprivate let id: UInt64
}

/// Global GPU startup/present event bus matching `gpu_events::{on_gpu, starting, presented}`.
public enum GpuEvents {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var pending = false
        var nextID: UInt64 = 1
        var listeners: [(id: UInt64, cb: @Sendable (GpuEvent) -> Void)] = []
    }

    private static let state = State()

    /// Registers a listener for GPU lifecycle events.
    @discardableResult
    public static func onGpu(_ listener: @escaping @Sendable (GpuEvent) -> Void) -> GpuEventListenerToken {
        state.lock.lock()
        let id = state.nextID
        state.nextID &+= 1
        state.listeners.append((id: id, cb: listener))
        state.lock.unlock()
        return GpuEventListenerToken(id: id)
    }

    /// Removes a previously registered listener.
    public static func removeListener(_ token: GpuEventListenerToken) {
        let removed = state.lock.withLock {
            state.listeners.firstIndex { $0.id == token.id }.map { state.listeners.remove(at: $0) }
        }
        // A captured owner can unregister another listener in deinit.
        withExtendedLifetime(removed) {}
    }

    /// Signals that GPU initialization / warm-up is starting and marks the next present as the first draw.
    public static func starting() {
        state.lock.lock()
        state.pending = true
        let snapshot = state.listeners.map(\.cb)
        state.lock.unlock()
        for cb in snapshot {
            cb(.starting)
        }
    }

    /// Signals that a frame (or warmup clear) was presented; emits `.drew` once per `starting()`.
    public static func presented() {
        state.lock.lock()
        let shouldEmit = state.pending
        state.pending = false
        let snapshot = shouldEmit ? state.listeners.map(\.cb) : []
        state.lock.unlock()
        for cb in snapshot {
            cb(.drew)
        }
    }

    /// Clears pending flag and registered listeners (for deterministic unit tests).
    public static func resetForTesting() {
        let removed = state.lock.withLock {
            state.pending = false
            let all = state.listeners
            state.listeners = []
            return all
        }
        withExtendedLifetime(removed) {}
    }
}

/// Top-level convenience matching `render::on_gpu`.
@discardableResult
public func onGpu(_ listener: @escaping @Sendable (GpuEvent) -> Void) -> GpuEventListenerToken {
    GpuEvents.onGpu(listener)
}

/// Separate from first presentation. A headless render or a CPU-only
/// launch must leave this slot empty, even if it draws successfully.
final class GpuReadyInstant: @unchecked Sendable {
    private let lock = NSLock()
    private var instant: Double?

    var value: Double? { lock.withLock { instant } }

    @discardableResult
    func record(drawsSurfaces: Bool, backend: GpuBackend, now: () -> Double) -> Bool {
        // A software adapter with a real presentation backend (for example
        // DX12 WARP) has that backend here. A CPU-only renderer has none.
        guard drawsSurfaces, backend != .software, backend != .auto else { return false }
        return lock.withLock {
            guard instant == nil else { return false }
            instant = now()
            return true
        }
    }
}

private let firstSurfaceGPU = GpuReadyInstant()

extension GpuEvents {
    static func recordReady(drawsSurfaces: Bool = true, backend: GpuBackend) {
        firstSurfaceGPU.record(drawsSurfaces: drawsSurfaces, backend: backend) {
            RuneExecutionContext.hostUptime
        }
    }
}

/// Monotonic host uptime, in seconds, of the first GPU device opened for
/// presentation or surface warm-up. Returns nil during CPU-only startup and
/// headless rendering. Device loss and recreation leave the value intact.
public func gpuReadyInstant() -> Double? { firstSurfaceGPU.value }

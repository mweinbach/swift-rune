import Foundation

// MARK: - Terminal GPU Failure Latch (`crates/rune/src/render/loss_latch.rs` & `loss_latch/terminal.rs`)

/// Maximum UTF-8 byte length stored for a latched GPU failure reason.
public let GPU_LOSS_MAX_REASON_BYTES: Int = 512

/// Classification of the first failure recorded by `GpuLossLatch`.
public enum GpuFailureKind: String, Sendable, Equatable, Hashable, Codable {
    case deviceLost
    case deviceRemoved
    case uncapturedError
    case initFailed
    case surfaceFailed
}

/// Explicit state machine for a `GpuLossPolicy.terminal` failure latch.
public enum GpuLossLatchState: Sendable, Equatable {
    case armed
    case detached
    case failed(kind: GpuFailureKind, message: String)
}

/// Inputs to `GpuLossLatchMachine.step`.
public enum GpuLossLatchEvent: Sendable, Equatable {
    case deviceLost(destroyed: Bool, message: String)
    case failure(kind: GpuFailureKind, message: String)
    case detach
    case rearm
}

/// Side effect emitted once when `GpuLossLatchState` first enters `.failed`.
public enum GpuLossLatchEffect: Sendable, Equatable {
    case wake
}

/// Explicit lifecycle state tracking whether a frame's surface texture is currently alive so
/// surface/GPU teardown NEVER runs while a surface drawable/texture is outstanding.
public enum FrameTeardownState: Sendable, Equatable {
    case idle
    case textureAlive
    case textureAlivePendingTeardown

    public var hasLiveTexture: Bool {
        self != .idle
    }

    public mutating func step(_ event: FrameTeardownEvent) -> [FrameTeardownEffect] {
        GpuLossLatchMachine.stepFrameTeardown(state: &self, event: event)
    }
}

public enum FrameTeardownEvent: Sendable, Equatable {
    case textureAcquired
    case lossNoticed
    case textureReleased
}

public enum FrameTeardownEffect: Sendable, Equatable {
    case teardownNow
}

/// Pure transitions and helpers for `GpuLossLatch` and `FrameTeardownState`.
public enum GpuLossLatchMachine {
    /// Whether a frame's acquired drawable/surface texture should be presented after submit.
    public static func shouldPresentAfterSubmit(gpuLost: Bool, terminalFailed: Bool) -> Bool {
        !gpuLost && !terminalFailed
    }

    /// Truncates `message` to at most `GPU_LOSS_MAX_REASON_BYTES` (512) UTF-8 bytes on a valid
    /// UTF-8 scalar boundary, substituting a sensible default if empty/whitespace.
    public static func truncateReason(_ message: String, kind: GpuFailureKind) -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            switch kind {
            case .deviceLost: return "the GPU device was lost"
            case .deviceRemoved: return "the GPU device was removed"
            case .uncapturedError: return "an uncaptured GPU error occurred"
            case .initFailed: return "GPU initialization failed"
            case .surfaceFailed: return "GPU surface configuration failed"
            }
        }
        let utf8 = Array(trimmed.utf8)
        if utf8.count <= GPU_LOSS_MAX_REASON_BYTES {
            return trimmed
        }
        let suffix = "..."
        let budget = GPU_LOSS_MAX_REASON_BYTES - suffix.utf8.count
        var out = ""
        out.reserveCapacity(GPU_LOSS_MAX_REASON_BYTES)
        var bytesUsed = 0
        for scalar in trimmed.unicodeScalars {
            let scalarLen = scalar.utf8.count
            if bytesUsed + scalarLen > budget { break }
            out.unicodeScalars.append(scalar)
            bytesUsed += scalarLen
        }
        out.append(suffix)
        return out
    }

    public static func step(state: inout GpuLossLatchState, event: GpuLossLatchEvent) -> [GpuLossLatchEffect] {
        switch (state, event) {
        case (.failed, _):
            return []
        case (.detached, .deviceLost(destroyed: true, _)):
            return []
        case (.detached, .rearm):
            state = .armed
            return []
        case (.detached, .detach):
            return []
        case let (.detached, .deviceLost(destroyed: false, message)):
            state = .failed(kind: .deviceLost, message: truncateReason(message, kind: .deviceLost))
            return [.wake]
        case let (.detached, .failure(kind, message)):
            state = .failed(kind: kind, message: truncateReason(message, kind: kind))
            return [.wake]
        case (.armed, .detach):
            state = .detached
            return []
        case (.armed, .rearm):
            return []
        case let (.armed, .deviceLost(_, message)):
            state = .failed(kind: .deviceLost, message: truncateReason(message, kind: .deviceLost))
            return [.wake]
        case let (.armed, .failure(kind, message)):
            state = .failed(kind: kind, message: truncateReason(message, kind: kind))
            return [.wake]
        }
    }

    public static func stepFrameTeardown(
        state: inout FrameTeardownState,
        event: FrameTeardownEvent
    ) -> [FrameTeardownEffect] {
        switch (state, event) {
        case (.idle, .textureAcquired):
            state = .textureAlive
            return []
        case (.idle, .lossNoticed):
            return [.teardownNow]
        case (.textureAlive, .lossNoticed):
            state = .textureAlivePendingTeardown
            return []
        case (.textureAlivePendingTeardown, .lossNoticed):
            return []
        case (.textureAlive, .textureReleased):
            state = .idle
            return []
        case (.textureAlivePendingTeardown, .textureReleased):
            state = .idle
            return [.teardownNow]
        case (.idle, .textureReleased):
            return []
        case (.textureAlive, .textureAcquired), (.textureAlivePendingTeardown, .textureAcquired):
            return []
        }
    }
}

/// Identifier for a wake hook registered on `GpuLossLatch`. `WakeId(rawValue: 0)` means the hook
/// fired immediately because the latch was already failed.
public struct GpuLossWakeId: Sendable, Equatable, Hashable {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public static let immediate = GpuLossWakeId(rawValue: 0)
}

/// RAII guard that unregisters its wake hook from `GpuLossLatch` on `deinit` or `cancel()`.
public final class GpuLossWakeGuard: @unchecked Sendable {
    private let lock = NSLock()
    private weak var latch: GpuLossLatch?
    private var id: GpuLossWakeId

    internal init(latch: GpuLossLatch?, id: GpuLossWakeId) {
        self.latch = latch
        self.id = id
    }

    public func cancel() {
        let target: (GpuLossLatch, GpuLossWakeId)? = lock.withLock {
            guard let l = latch, id.rawValue != 0 else { return nil }
            let captured = (l, id)
            latch = nil
            id = .immediate
            return captured
        }
        if let (l, wakeId) = target {
            _ = l.removeWake(wakeId)
        }
    }

    deinit {
        cancel()
    }
}

/// Thread-safe, shareable terminal GPU failure latch (`crates/rune/src/render/loss_latch.rs`).
public final class GpuLossLatch: @unchecked Sendable {
    public typealias WakeHook = @Sendable (String) -> Void

    private let stateLock = NSLock()
    private let wakeLock = NSLock()
    private var failedFlag: Bool = false
    private var state: GpuLossLatchState = .armed
    private var nextWakeId: UInt64 = 1
    private var wakes: [(id: UInt64, hook: WakeHook)] = []

    public init() {}

    /// Fast check: true once any terminal failure has latched.
    public var isFailed: Bool {
        stateLock.withLock { failedFlag }
    }

    /// Returns the latched first failure reason, or `nil` while healthy.
    public var reason: String? {
        stateLock.withLock {
            guard case let .failed(_, message) = state else { return nil }
            return message
        }
    }

    /// Returns the latched first failure kind, or `nil` while healthy.
    public var kind: GpuFailureKind? {
        stateLock.withLock {
            guard case let .failed(kind, _) = state else { return nil }
            return kind
        }
    }

    /// Number of wake hooks currently retained on this latch.
    public var wakeCount: Int {
        wakeLock.withLock { wakes.count }
    }

    /// Registers a one-shot hook called with the first failure reason when the latch trips.
    /// If already failed, invokes `wake` immediately once without retaining it and returns `.immediate`.
    @discardableResult
    public func addWake(_ wake: @escaping WakeHook) -> GpuLossWakeId {
        let immediateReason: String?
        let id: GpuLossWakeId
        wakeLock.lock()
        if let reason = self.reason {
            wakeLock.unlock()
            immediateReason = reason
            id = .immediate
        } else {
            let assigned = nextWakeId
            nextWakeId = nextWakeId &+ 1
            if nextWakeId == 0 { nextWakeId = 1 }
            wakes.append((assigned, wake))
            wakeLock.unlock()
            immediateReason = nil
            id = GpuLossWakeId(rawValue: assigned)
        }
        if let immediateReason {
            wake(immediateReason)
        }
        return id
    }

    /// Registers a one-shot hook and returns an RAII guard that removes it on deinit/cancel.
    public func addWakeGuard(_ wake: @escaping WakeHook) -> GpuLossWakeGuard {
        let id = addWake(wake)
        return GpuLossWakeGuard(latch: id.rawValue == 0 ? nil : self, id: id)
    }

    /// Removes a previously registered wake hook by `id`. Drops the closure outside the lock.
    @discardableResult
    public func removeWake(_ id: GpuLossWakeId) -> Bool {
        guard id.rawValue != 0 else { return false }
        let removed: WakeHook? = wakeLock.withLock {
            guard let idx = wakes.firstIndex(where: { $0.id == id.rawValue }) else { return nil }
            return wakes.remove(at: idx).hook
        }
        return removed != nil
    }

    /// Records a `device_lost` callback event. Returns `true` if the latch is now failed.
    @discardableResult
    public func recordDeviceLost(destroyed: Bool, message: String) -> Bool {
        apply(.deviceLost(destroyed: destroyed, message: message))
    }

    /// Records a non-destroy-callback failure. Always returns `true`.
    @discardableResult
    public func recordFailure(kind: GpuFailureKind, message: String) -> Bool {
        apply(.failure(kind: kind, message: message))
    }

    /// Marks the active device intentionally detached before a clean close/quit drop.
    public func detach() {
        _ = apply(.detach)
    }

    /// Re-arms the latch after a fresh healthy device is attached following a clean detach.
    public func rearm() {
        _ = apply(.rearm)
    }

    private func apply(_ event: GpuLossLatchEvent) -> Bool {
        let (effects, failedReason): ([GpuLossLatchEffect], String?) = stateLock.withLock {
            let fx = GpuLossLatchMachine.step(state: &state, event: event)
            if case let .failed(_, msg) = state {
                failedFlag = true
                return (fx, msg)
            }
            return (fx, nil)
        }
        for effect in effects where effect == .wake {
            if let reason = failedReason {
                let toFire: [WakeHook] = wakeLock.withLock {
                    let list = wakes.map(\.hook)
                    wakes.removeAll()
                    return list
                }
                for hook in toFire {
                    hook(reason)
                }
            }
        }
        return failedReason != nil
    }
}

/// One window's or overlay's view of a `GpuLossPolicy.terminal` latch (`loss_latch/terminal.rs`).
public final class TerminalLoss: @unchecked Sendable {
    public static let defaultLostReason = "the GPU device was lost"

    private let lock = NSLock()
    private var policy: GpuLossPolicy
    private var latchStorage: GpuLossLatch?
    private var wakeGuard: GpuLossWakeGuard?
    private var enteredStorage: Bool = false
    private var frameTeardown: FrameTeardownState = .idle
    private var lostReasonText: String = TerminalLoss.defaultLostReason

    public init(policy: GpuLossPolicy = .recover, latch: GpuLossLatch? = nil) {
        self.policy = policy
        switch policy {
        case .terminal:
            self.latchStorage = latch ?? GpuLossLatch()
        case .recover:
            self.latchStorage = nil
        }
    }

    @discardableResult
    public func withLostReason(_ reason: String) -> TerminalLoss {
        lock.withLock { lostReasonText = reason }
        return self
    }

    public func setLatch(_ latch: GpuLossLatch?) {
        let oldGuard: GpuLossWakeGuard? = lock.withLock {
            let g = wakeGuard
            wakeGuard = nil
            policy = latch != nil ? .terminal : .recover
            latchStorage = latch
            return g
        }
        oldGuard?.cancel()
    }

    public var isTerminal: Bool { lock.withLock { policy == .terminal } }
    public var latch: GpuLossLatch? { lock.withLock { latchStorage } }
    public var isFailed: Bool { latch?.isFailed ?? false }
    public var reason: String? { latch?.reason }
    public var hasLiveTexture: Bool { lock.withLock { frameTeardown.hasLiveTexture } }
    public var hasEntered: Bool { lock.withLock { enteredStorage } }

    /// Records that terminal teardown ran, returning whether it had already entered.
    @discardableResult
    public func enter() -> Bool {
        lock.withLock {
            let prev = enteredStorage
            enteredStorage = true
            return prev
        }
    }

    public func noteTextureAcquired() {
        lock.withLock { _ = frameTeardown.step(.textureAcquired) }
    }

    /// The frame's drawable/texture was presented or dropped. Returns `true` when deferred
    /// teardown must run now.
    @discardableResult
    public func textureReleased() -> Bool {
        lock.withLock {
            frameTeardown.step(.textureReleased).contains(.teardownNow)
        }
    }

    /// A latched failure was noticed. Returns `true` when teardown can run immediately; `false`
    /// when it must wait for the live drawable/texture to release.
    @discardableResult
    public func lossNoticed() -> Bool {
        lock.withLock {
            frameTeardown.step(.lossNoticed).contains(.teardownNow)
        }
    }

    public func connectWake(_ wake: @escaping GpuLossLatch.WakeHook) {
        let (oldGuard, currentLatch): (GpuLossWakeGuard?, GpuLossLatch?) = lock.withLock {
            let g = wakeGuard
            wakeGuard = nil
            return (g, latchStorage)
        }
        oldGuard?.cancel()
        guard let currentLatch else { return }
        let guardObj = currentLatch.addWakeGuard(wake)
        lock.withLock { wakeGuard = guardObj }
    }

    public func disconnectWake() {
        let oldGuard: GpuLossWakeGuard? = lock.withLock {
            let g = wakeGuard
            wakeGuard = nil
            return g
        }
        oldGuard?.cancel()
    }

    /// Samples a `GpuDeviceTracker` for loss and records it on the terminal latch.
    @discardableResult
    public func sample(tracker: GpuDeviceTracker?) -> Bool {
        guard let latch = self.latch else { return false }
        if let tracker, tracker.isLost, !latch.isFailed {
            let why = tracker.lossReason ?? lock.withLock { lostReasonText }
            _ = latch.recordDeviceLost(destroyed: false, message: why)
        }
        return latch.isFailed
    }

    /// Records a failure on the latch and marks `tracker` lost only for real device loss/removal.
    public func record(tracker: GpuDeviceTracker?, kind: GpuFailureKind, reason: String) {
        if (kind == .deviceLost || kind == .deviceRemoved), let tracker {
            tracker.markLost(reason: reason, removed: kind == .deviceRemoved)
        }
        _ = latch?.recordFailure(kind: kind, message: reason)
    }

    public func prepareCleanDrop() {
        if let latch = self.latch, !latch.isFailed {
            latch.detach()
        }
    }
}

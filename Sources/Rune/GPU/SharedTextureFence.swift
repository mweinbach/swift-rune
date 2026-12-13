import Foundation

/// Only work referencing the texture when the fence was taken can delay
/// reuse. Later readers of unrelated slots on that page remain independent.
public enum SharedTextureFence: Equatable, Sendable {
    case idle
    case submission(UInt64)
    case pendingEncode(baseSerial: UInt64, slots: [Slot])

    /// One recording can refer to several textures and submit after another
    /// recording. Each fence follows this exact recording through either submit
    /// or cancellation. A completed command retires its slot as well.
    public final class Slot: Equatable, @unchecked Sendable {
        private let lock = NSLock()
        private var value: UInt64 = 0

        public static func == (lhs: Slot, rhs: Slot) -> Bool { lhs === rhs }
        var serial: UInt64 { lock.withLock { value } }
        func stamp(_ serial: UInt64) { lock.withLock { if value == 0 { value = serial } } }
        func finish() { lock.withLock { value = .max } }
    }

    /// Resolve the captured encoders in place. A fence with no available
    /// serial source can instead use the individual completion callbacks.
    mutating func advance(signaled: UInt64?, idle: Bool) -> Bool {
        if idle { self = .idle; return true }
        switch self {
        case .idle: return true
        case .submission(let serial):
            guard let signaled, signaled >= serial else { return false }
        case .pendingEncode(let base, let slots):
            var high = base
            var open: [Slot] = []
            for slot in slots {
                let serial = slot.serial
                if serial == .max { continue }
                if serial == 0 || signaled == nil { open.append(slot) }
                else { high = max(high, serial) }
            }
            if !open.isEmpty {
                self = .pendingEncode(baseSerial: high, slots: open)
                return false
            }
            if high > (signaled ?? 0) {
                self = .submission(high)
                return false
            }
        }
        self = .idle
        return true
    }
}

private final class SharedTextureWaitCounter: @unchecked Sendable {
    static let shared = SharedTextureWaitCounter()
    private let lock = NSLock()
    private var value: UInt64 = 0
    func read() -> UInt64 { lock.withLock { value } }
    func increment() { lock.withLock { value &+= 1 } }
}

/// Number of actual shared-texture retirement waits, excluding nonblocking polls.
public func metalSharedTextureWaits() -> UInt64 { SharedTextureWaitCounter.shared.read() }
func noteSharedTextureWait() { SharedTextureWaitCounter.shared.increment() }

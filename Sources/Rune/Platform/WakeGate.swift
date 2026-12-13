import Foundation

/// Coalesces repeated app-wake calls onto one in-flight event-loop wake until the UI thread clears
/// it before draining pending queues (`crates/rune/src/window/wake.rs::WakeGate`, `#2968`).
///
/// Both producer (`wake` / `waker`) and consumer (`clear`) synchronize through the gate's lock,
/// establishing a total order:
/// - A producer whose transition (`false -> true`) precedes `clear()` synchronizes its prior queue
///   writes with the consumer's drain (zero lost wakes).
/// - The first producer after `clear()` sees `false` and posts a fresh event-loop wake.
public final class WakeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: Bool = false

    public init() {}

    /// Returns whether a coalesced wake is currently in flight (sent and not yet cleared).
    public var isPending: Bool {
        lock.withLock { pending }
    }

    /// Clears the in-flight wake flag **before** draining pending app queues or calling `poll`.
    public func clear() {
        lock.withLock { pending = false }
    }

    /// Observe and clear in one operation so a simultaneous producer cannot
    /// lose its offscreen wake between an isPending check and a clear.
    internal func takePending() -> Bool {
        lock.withLock {
            defer { pending = false }
            return pending
        }
    }

    /// Coalesces a wake onto one in-flight send per `clear()` cycle.
    ///
    /// `send` is invoked outside the lock so re-entrant `clear()` / `isPending` calls never deadlock.
    /// If `send` returns `false` (for example, an event-loop proxy rejected the event), resets the
    /// pending flag so a later retry is not wedged.
    public func wake(_ send: () -> Bool) {
        let shouldSend = lock.withLock { () -> Bool in
            if pending { return false }
            pending = true
            return true
        }
        if shouldSend && !send() {
            lock.withLock { pending = false }
        }
    }

    /// Builds a `Waker` backed by this `WakeGate` that invokes `send` at most once per `clear()` cycle.
    public func waker(_ send: @escaping @Sendable () -> Bool) -> Waker {
        Waker { [self] in
            self.wake(send)
        }
    }

    /// Builds a `@Sendable () -> Void` callback backed by this `WakeGate`.
    public func makeCallback(_ send: @escaping @Sendable () -> Bool) -> @Sendable () -> Void {
        { [self] in
            self.wake(send)
        }
    }
}

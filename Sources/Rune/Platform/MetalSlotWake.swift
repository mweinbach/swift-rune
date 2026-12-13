import Foundation

/// A retry belongs to the exact surface generation and acquisition attempt
/// that observed backpressure. Keeping the original target also preserves
/// display-link timing when another completion wakes the event loop.
struct PendingSlotRetry: Equatable, Sendable {
    let target: Double?
    let urgent: Bool
    let generation: UInt64
    let ticket: UInt64
}

/// Only this latch crosses onto the GPU completion queue. Run callbacks
/// outside its lock because the owner can synchronously detach or rebind.
private final class SlotWakeLatch: @unchecked Sendable {
    private let lock = NSLock()
    private var ticket: UInt64
    private var delivered: UInt64 = 0
    private let send: @Sendable (UInt64) -> Void

    init(ticket: UInt64, send: @escaping @Sendable (UInt64) -> Void) {
        self.ticket = ticket
        self.send = send
    }

    var active: UInt64 { lock.withLock { ticket } }
    func set(_ value: UInt64) { lock.withLock { ticket = value } }

    func fire(_ armed: UInt64) {
        let ready = lock.withLock {
            guard armed != 0, ticket == armed, delivered != armed else { return false }
            delivered = armed
            return true
        }
        if ready { send(armed) }
    }
}

struct ArmedSlotWake: Sendable {
    let ticket: UInt64
    fileprivate let callback: @Sendable (UInt64) -> Void
    func fire() { callback(ticket) }
}

struct SlotWakeBinding: Sendable {
    fileprivate let latch: SlotWakeLatch
    var activeTicket: UInt64 { latch.active }
    func arm() -> ArmedSlotWake {
        ArmedSlotWake(ticket: activeTicket, callback: latch.fire)
    }
}

/// Single-owner state with a thread-safe callback for GPU completions.
/// Detaching invalidates even closures already retained by the old surface.
final class MetalSlotWake {
    private var current: SlotWakeLatch?
    private let send: @Sendable (UInt64) -> Void
    private(set) var generation: UInt64 = 0
    private(set) var ticket: UInt64 = 0
    private var nextGeneration: UInt64 = 1
    private var nextTicket: UInt64 = 1
    private var retry: PendingSlotRetry?
    private var activeRetry: PendingSlotRetry?

    init(send: @escaping @Sendable (UInt64) -> Void) { self.send = send }
    deinit { current?.set(0) }

    private static func take(_ value: inout UInt64) -> UInt64 {
        let ticket = value
        value &+= 1
        if value == 0 { value = 1 }
        return ticket
    }

    var isWaiting: Bool { retry != nil }

    private func advance() {
        guard let current else { ticket = 0; return }
        ticket = Self.take(&nextTicket)
        current.set(ticket)
    }

    @discardableResult
    func bind() -> SlotWakeBinding {
        current?.set(0)
        generation = Self.take(&nextGeneration)
        ticket = Self.take(&nextTicket)
        retry = nil
        activeRetry = nil
        let latch = SlotWakeLatch(ticket: ticket, send: send)
        current = latch
        return SlotWakeBinding(latch: latch)
    }

    func detach() {
        current?.set(0)
        current = nil
        generation = 0
        ticket = 0
        retry = nil
        activeRetry = nil
    }

    func noteSlotBusy(target: Double?, urgent: Bool) {
        guard generation != 0, ticket != 0 else { return }
        retry = PendingSlotRetry(target: target, urgent: urgent, generation: generation, ticket: ticket)
    }

    func noteAcquired() { clearRetry() }

    func clearRetry() {
        retry = nil
        activeRetry = nil
        if generation != 0 { advance() }
    }

    func takeWake(_ ticket: UInt64) -> PendingSlotRetry? {
        guard ticket != 0, generation != 0, ticket == self.ticket else { return nil }
        let pending = retry
        retry = nil
        advance()
        guard pending?.generation == generation, pending?.ticket == ticket else { return nil }
        return pending
    }

    func stageActiveRetry(_ value: PendingSlotRetry) {
        if generation == value.generation { activeRetry = value }
    }

    func takeActiveRetry() -> PendingSlotRetry? {
        defer { activeRetry = nil }
        return activeRetry
    }

    func clearActiveRetry() { activeRetry = nil }
}

/// CAMetalLayer.nextDrawable() may block the UI thread when all its
/// drawable slots are occupied. Track only this owner's outstanding
/// drawables and arm a single wake at the point the pool becomes full.
final class MetalDrawableSlots: @unchecked Sendable {
    private let lock = NSLock()
    private var inFlight = 0
    private var waiter: (limit: Int, wake: ArmedSlotWake)?

    func reserve(limit: Int, binding: SlotWakeBinding) -> MetalDrawableLease? {
        lock.withLock {
            let capacity = max(1, limit)
            guard inFlight < capacity else {
                waiter = (capacity, binding.arm())
                return nil
            }
            inFlight += 1
            waiter = nil
            return MetalDrawableLease(owner: self)
        }
    }

    fileprivate func release() {
        let ready: ArmedSlotWake? = lock.withLock {
            inFlight -= 1
            guard let waiter, inFlight < waiter.limit else { return nil }
            self.waiter = nil
            return waiter.wake
        }
        ready?.fire()
    }
}

/// Submission failure and drawable completion can race. Either path is
/// allowed to release the slot. Dropped command buffers must release it too.
final class MetalDrawableLease: @unchecked Sendable {
    private let lock = NSLock()
    private var owner: MetalDrawableSlots?

    fileprivate init(owner: MetalDrawableSlots) { self.owner = owner }

    func release() {
        let slots: MetalDrawableSlots? = lock.withLock {
            defer { owner = nil }
            return owner
        }
        slots?.release()
    }

    deinit { release() }
}

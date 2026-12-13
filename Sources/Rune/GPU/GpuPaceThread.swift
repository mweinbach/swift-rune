import Foundation

/// Serialized by the queue's pacing lock. The former waiter is returned to
/// the caller so shutdown and wake callbacks happen outside that lock.
enum GpuPaceThreadState<Waiter> {
    case stopped
    case running(Waiter)

    enum Event {
        case spawned(Waiter)
        case idleTimeout
        case close
    }

    var waiter: Waiter? {
        if case let .running(value) = self { return value }
        return nil
    }

    func isRunning(where predicate: (Waiter) -> Bool) -> Bool {
        if case let .running(value) = self { return predicate(value) }
        return false
    }

    @discardableResult
    mutating func step(_ event: Event) -> Waiter? {
        let old = waiter
        switch event {
        case .spawned(let value): self = .running(value)
        case .idleTimeout, .close: self = .stopped
        }
        return old
    }
}

extension GpuPaceThreadState: Sendable where Waiter: Sendable {}
extension GpuPaceThreadState: Equatable where Waiter: Equatable {}

#if !os(WASI)
/// A wake may belong to one acquisition ticket. Snapshot the ticket when a
/// waiter is armed, even when the host changes it before the wake is sent.
public struct GpuPaceWake: Sendable {
    enum Armed: Sendable, CustomDebugStringConvertible {
        case plain(@Sendable () -> Void)
        case ticketed(UInt64, @Sendable (UInt64) -> Void)

        func callAsFunction() {
            switch self {
            case .plain(let wake): wake()
            case .ticketed(let ticket, let wake): wake(ticket)
            }
        }

        var debugDescription: String {
            switch self {
            case .plain: "ArmedPaceWake.plain"
            case .ticketed(let value, _): "ArmedPaceWake.ticketed(ticket: \(value))"
            }
        }
    }
    private let capture: @Sendable () -> Armed

    public init(_ wake: @escaping @Sendable () -> Void) {
        capture = { .plain(wake) }
    }

    public init(ticket: @escaping @Sendable () -> UInt64, wake: @escaping @Sendable (UInt64) -> Void) {
        capture = { .ticketed(ticket(), wake) }
    }

    func arm() -> Armed { capture() }
}

/// A single short-lived waiter per submission queue. Metal completion
/// handlers notify the condition directly. A completed serial may still
/// have earlier, unfinished work, so only the reaped prefix can wake a host.
final class GpuPaceWaiter: @unchecked Sendable {
    typealias Reap = @Sendable () -> UInt64
    private struct Target {
        var value: UInt64
        var wake: GpuPaceWake.Armed?
    }

    private let condition = NSCondition()
    private var state: GpuPaceThreadState<UInt64> = .stopped
    private var generation: UInt64 = 0
    private var progress: UInt64 = 0
    private var targets: [UInt64: Target] = [:]
    private var closed = false
    private let idleInterval: TimeInterval

    init(idleInterval: TimeInterval = 15) {
        self.idleInterval = idleInterval
    }

    var active: Bool { condition.withLock { state.waiter != nil } }

    func arm(surfaceID: UInt64, target: UInt64, wake: GpuPaceWake?, reap: @escaping Reap) {
        let armed = wake?.arm()
        var displaced: GpuPaceWake.Armed?
        var spawn: UInt64?
        condition.withLock {
            guard !closed else { return }
            if let old = targets[surfaceID] {
                displaced = old.wake
                targets[surfaceID] = Target(value: min(target, old.value), wake: armed ?? old.wake)
            } else {
                targets[surfaceID] = Target(value: target, wake: armed)
            }
            if state.waiter == nil {
                generation &+= 1
                state.step(.spawned(generation))
                spawn = generation
            }
            progress &+= 1
            condition.broadcast()
        }
        withExtendedLifetime(displaced) {}
        if let spawn {
            let worker = Thread { [self] in run(spawn, reap: reap) }
            worker.name = "rune-metal-pace"
            worker.start()
        }
    }

    func cancel(surfaceID: UInt64) {
        let removed = condition.withLock { targets.removeValue(forKey: surfaceID) }
        withExtendedLifetime(removed) {}
    }

    func close() {
        var removed: [UInt64: Target] = [:]
        condition.withLock {
            closed = true
            state.step(.close)
            swap(&targets, &removed)
            condition.broadcast()
        }
        withExtendedLifetime(removed) {}
    }

    func notify() {
        condition.withLock {
            progress &+= 1
            condition.broadcast()
        }
    }

    /// Completion and registration can race the initial read. Check the
    /// progress counter under the lock before sleeping to avoid a lost wake.
    func wait(for target: UInt64, timeout: TimeInterval?, reap: Reap) -> Bool {
        let deadline = timeout.map { Date(timeIntervalSinceNow: max(0, $0)) } ?? .distantFuture
        while true {
            let before = condition.withLock { progress }
            if reap() >= target { return true }
            if deadline.timeIntervalSinceNow <= 0 { return false }
            let stop = condition.withLock {
                if progress == before && !closed {
                    _ = condition.wait(until: min(deadline, Date(timeIntervalSinceNow: 0.05)))
                }
                return closed
            }
            if stop { return false }
        }
    }

    private func run(_ id: UInt64, reap: Reap) {
        while true {
            condition.lock()
            let deadline = Date(timeIntervalSinceNow: idleInterval)
            while targets.isEmpty && !closed {
                if !condition.wait(until: deadline) && targets.isEmpty {
                    if state.waiter == id { state.step(.idleTimeout) }
                    condition.unlock()
                    return
                }
            }
            guard !closed && state.waiter == id else {
                condition.unlock()
                return
            }
            let before = progress
            condition.unlock()

            let done = reap()
            var ready: [Target] = []
            condition.lock()
            if !closed && state.waiter == id {
                let ids = targets.compactMap { $0.value.value <= done ? $0.key : nil }
                for key in ids {
                    if let target = targets.removeValue(forKey: key) { ready.append(target) }
                }
                if ready.isEmpty && before == progress {
                    _ = condition.wait(until: Date(timeIntervalSinceNow: 0.05))
                }
            }
            condition.unlock()
            for target in ready { target.wake?() }
        }
    }
}
#endif

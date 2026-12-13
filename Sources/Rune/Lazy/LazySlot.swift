import Foundation

/// A single lock orders worker replies, direct replies, cancellation and timeouts.
/// Keep user callbacks and the final release of their captures outside that lock.
private final class LazyMailbox<Value, Failure> {
    typealias Reply = (LazyAttempt, LazyOutcome<Value, Failure>)
    private let lock = NSLock()
    private var active: LazyAttempt?
    private var pending: Reply?
    private var waker: Waker?

    init(waker: Waker?) { self.waker = waker }

    func setWaker(_ next: Waker?) {
        let previous = lock.withLock {
            defer { waker = next }
            return waker
        }
        withExtendedLifetime(previous) {}
    }

    func arm(_ attempt: LazyAttempt?) {
        let stale = lock.withLock {
            active = attempt
            defer { pending = nil }
            return pending
        }
        withExtendedLifetime(stale) {}
    }

    func isCurrent(_ attempt: LazyAttempt) -> Bool {
        lock.withLock { active == attempt }
    }

    func claim(_ attempt: LazyAttempt) -> Bool {
        lock.withLock {
            guard active == attempt else { return false }
            active = nil
            return true
        }
    }

    func submit(_ attempt: LazyAttempt, _ outcome: LazyOutcome<Value, Failure>) -> Bool {
        let (accepted, wake): (Bool, Waker?) = lock.withLock {
            guard active == attempt else { return (false, nil) }
            active = nil
            pending = (attempt, outcome)
            return (true, waker)
        }
        wake?.wake()
        return accepted
    }

    func take(expiring attempt: LazyAttempt?) -> (reply: Reply?, expired: Bool) {
        lock.withLock {
            if let reply = pending {
                pending = nil
                return (reply, false)
            }
            if let attempt, active == attempt {
                active = nil
                return (nil, true)
            }
            return (nil, false)
        }
    }

    func wake() {
        let callback = lock.withLock { waker }
        callback?.wake()
    }
}

/// A one-shot reply for one attempt, safe to send to a worker for Sendable
/// values. Copies compete for the same reply. Only the first can wake the slot.
public struct LazyCompleter<Value, Failure> {
    public let attempt: LazyAttempt
    private let armed: Bool
    private let mailbox: LazyMailbox<Value, Failure>

    fileprivate init(_ attempt: LazyAttempt, mailbox: LazyMailbox<Value, Failure>) {
        self.attempt = attempt
        self.mailbox = mailbox
        self.armed = mailbox.isCurrent(attempt)
    }

    public var isCurrent: Bool { armed && mailbox.isCurrent(attempt) }

    @discardableResult
    public func complete(_ result: LazyOutcome<Value, Failure>) -> Bool {
        armed && mailbox.submit(attempt, result)
    }

    @discardableResult
    public func resolve(_ value: Value) -> Bool { complete(.success(value)) }

    @discardableResult
    public func reject(_ error: Failure) -> Bool { complete(.failure(error)) }
}

extension LazyCompleter: @unchecked Sendable where Value: Sendable, Failure: Sendable {}

/// A reusable loading slot. The owner drives it on the application's clock.
/// Give a worker a completer and call poll(at:) after a wake or timer.
public final class LazySlot<Value, Failure> {
    private enum Phase {
        case settled
        case loading(LazyAttempt, deadline: Double?, retries: UInt32)
        case backoff(until: Double, retries: UInt32)
    }
    private var phase = Phase.settled
    private let mailbox: LazyMailbox<Value, Failure>
    private var generation: UInt64 = 0

    public private(set) var state: LazyState<Value, LazyError<Failure>> = .idle
    public var options: LazyOptions

    public init(_ options: LazyOptions = .init(), waker: Waker? = nil) {
        self.options = options
        mailbox = LazyMailbox(waker: waker)
    }

    deinit {
        mailbox.arm(nil)
        mailbox.setWaker(nil)
    }

    public func setWaker(_ waker: Waker) { mailbox.setWaker(waker) }
    public func clearWaker() { mailbox.setWaker(nil) }
    public func setOptions(_ options: LazyOptions) { self.options = options }

    public var isIdle: Bool { state.isIdle }
    public var isLoading: Bool { state.isLoading }
    public var isReady: Bool { state.isReady }
    public var isFailed: Bool { state.isFailed }
    public var value: Value? { state.value }
    public var error: LazyError<Failure>? { state.error }

    @discardableResult
    public func withValue<Output>(_ update: (inout Value) throws -> Output) rethrows -> Output? {
        try state.withReadyValue(update)
    }

    public var activeAttempt: LazyAttempt? {
        if case .loading(let attempt, _, _) = phase { return attempt }
        return nil
    }
    public var nextWakeAt: Double? {
        switch phase {
        case .loading(_, let deadline, _): deadline
        case .backoff(let due, _): due
        case .settled: nil
        }
    }
    public var retriesUsed: UInt32 {
        switch phase {
        case .loading(_, _, let count), .backoff(_, let count): count
        case .settled: 0
        }
    }
    public var isWaitingRetry: Bool {
        if case .backoff = phase { return true }
        return false
    }

    public func load(at now: Double) -> LazyStep { isIdle ? start(at: now, retries: 0) : .init() }
    public func retry(at now: Double) -> LazyStep { isReady ? .init() : start(at: now, retries: 0) }
    public func reload(at now: Double) -> LazyStep { start(at: now, retries: 0) }

    public func reset() -> LazyStep {
        guard !isIdle else { return .init() }
        return settle(.idle, wake: false)
    }

    public func completer(_ attempt: LazyAttempt) -> LazyCompleter<Value, Failure> {
        LazyCompleter(attempt, mailbox: mailbox)
    }

    public func complete(_ attempt: LazyAttempt, _ result: LazyOutcome<Value, Failure>, at now: Double) -> LazyStep {
        guard activeAttempt == attempt, mailbox.claim(attempt) else { return .init() }
        return apply(result, at: now, wake: true)
    }
    public func resolve(_ attempt: LazyAttempt, _ value: Value) -> LazyStep {
        complete(attempt, .success(value), at: 0)
    }
    public func fail(_ attempt: LazyAttempt, _ error: Failure, at now: Double) -> LazyStep {
        complete(attempt, .failure(error), at: now)
    }

    /// A queued worker response wins over the deadline, even on a late poll.
    public func poll(at now: Double) -> LazyStep {
        let due = now.isFinite && (nextWakeAt.map { now >= $0 } ?? false)
        let result = mailbox.take(expiring: due ? activeAttempt : nil)
        if let (attempt, outcome) = result.reply, activeAttempt == attempt {
            return apply(outcome, at: now, wake: false)
        }
        guard due else { return .init() }
        if result.expired { return failOrRetry(.timedOut, at: now, wake: true) }
        if isWaitingRetry { return start(at: now, retries: retriesUsed) }
        return .init()
    }

    internal static func nextAttempt(after previous: UInt64) -> LazyAttempt {
        LazyAttempt(previous == .max ? 1 : previous + 1)
    }

    private static func due(at now: Double, after span: Duration) -> Double? {
        let parts = max(.zero, span).components
        let seconds = Double(parts.seconds) + Double(parts.attoseconds) * 1e-18
        let deadline = now + seconds
        return deadline.isFinite ? deadline : nil
    }

    private func start(at now: Double, retries: UInt32) -> LazyStep {
        let changed = !isLoading
        let hadTimer = nextWakeAt != nil
        let attempt = Self.nextAttempt(after: generation)
        generation = attempt.rawValue
        let deadline = options.deadline.flatMap { Self.due(at: now, after: $0) }
        mailbox.arm(attempt)
        phase = .loading(attempt, deadline: deadline, retries: retries)
        state = .loading
        var effects: Effects<LazyEffect> = .one(.startLoad(attempt))
        if let deadline { effects.push(.wakeAt(deadline)) }
        else if hadTimer { effects.push(.cancelWake) }
        return .init(changed: changed, effects: effects)
    }

    private func apply(_ result: LazyOutcome<Value, Failure>, at now: Double, wake: Bool) -> LazyStep {
        switch result {
        case .success(let value): settle(.ready(value), wake: wake)
        case .failure(let error): failOrRetry(.load(error), at: now, wake: wake)
        }
    }

    private func failOrRetry(_ error: LazyError<Failure>, at now: Double, wake: Bool) -> LazyStep {
        guard retriesUsed < options.maxRetries else { return settle(.failed(error), wake: wake) }
        let count = retriesUsed + 1
        let backoff = options.backoffFor(count)
        guard backoff > .zero, let due = Self.due(at: now, after: backoff) else {
            return start(at: now, retries: count)
        }
        phase = .backoff(until: due, retries: count)
        return .init(effects: .one(.wakeAt(due)))
    }

    private func settle(_ next: LazyState<Value, LazyError<Failure>>, wake: Bool) -> LazyStep {
        let hadTimer = nextWakeAt != nil
        mailbox.arm(nil)
        phase = .settled
        state = next
        if wake { mailbox.wake() }
        return .init(changed: true, effects: hadTimer ? .one(.cancelWake) : .none)
    }
}

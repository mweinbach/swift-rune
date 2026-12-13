/// A token identifies a single attempt within one slot. Zero is never active.
public struct LazyAttempt: RawRepresentable, Sendable, Hashable, Comparable {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public init(_ value: UInt64) { self.init(rawValue: value) }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Deadlines and retries are evaluated on the supplied logical clock in seconds.
public struct LazyOptions: Sendable, Equatable {
    public static let defaultDeadline: Duration = .seconds(30)
    public static let defaultInitialBackoff: Duration = .milliseconds(250)
    public static let defaultMaxBackoff: Duration = .seconds(8)

    public var deadline: Duration?
    public var maxRetries: UInt32
    public var initialBackoff: Duration
    public var maxBackoff: Duration

    public init(
        deadline: Duration? = Self.defaultDeadline,
        maxRetries: UInt32 = 0,
        initialBackoff: Duration = Self.defaultInitialBackoff,
        maxBackoff: Duration = Self.defaultMaxBackoff
    ) {
        self.deadline = deadline
        self.maxRetries = maxRetries
        self.initialBackoff = initialBackoff
        self.maxBackoff = maxBackoff
    }

    public func withDeadline(_ deadline: Duration?) -> Self {
        var next = self
        next.deadline = deadline
        return next
    }

    public func withMaxRetries(_ maxRetries: UInt32) -> Self {
        var next = self
        next.maxRetries = maxRetries
        return next
    }

    public func withBackoff(_ initial: Duration, max: Duration) -> Self {
        var next = self
        next.initialBackoff = initial
        next.maxBackoff = max
        return next
    }

    /// Retry one uses the initial delay. Compare before doubling to avoid
    /// overflowing Duration, even for a retry index near UInt32.max.
    public func backoffFor(_ retryIndex: UInt32) -> Duration {
        guard retryIndex != 0, initialBackoff > .zero, maxBackoff > .zero else { return .zero }
        var delay = min(initialBackoff, maxBackoff)
        for _ in 1..<retryIndex {
            if delay >= maxBackoff - delay { return maxBackoff }
            delay += delay
        }
        return delay
    }
}

/// The four lifecycle states share Rune's existing Attempt representation.
public typealias LazyState<Value, Failure> = Attempt<Value, Failure>

extension Attempt {
    public var asReady: Value? { value }
    public var asFailed: Err? { error }

    /// Applies a mutation only to a ready value.
    @discardableResult
    public mutating func withReadyValue<Output>(_ update: (inout Value) throws -> Output) rethrows -> Output? {
        guard case .ready(var ready) = self else { return nil }
        self = .idle
        defer { self = .ready(ready) }
        return try update(&ready)
    }
}

public enum LazyError<Failure>: CustomStringConvertible {
    case load(Failure)
    case timedOut

    public var isTimeout: Bool {
        if case .timedOut = self { return true }
        return false
    }
    public var asLoad: Failure? {
        if case .load(let error) = self { return error }
        return nil
    }
    public func intoLoad() -> Failure? { asLoad }
    public var description: String {
        switch self {
        case .load(let reason): String(describing: reason)
        case .timedOut: "lazy load timed out"
        }
    }
}
extension LazyError: Equatable where Failure: Equatable {}
extension LazyError: Sendable where Failure: Sendable {}
extension LazyError: Error where Failure: Error {}

/// A load can return an application-specific failure, including a String.
public enum LazyOutcome<Value, Failure> {
    case success(Value)
    case failure(Failure)
}
extension LazyOutcome: Sendable where Value: Sendable, Failure: Sendable {}
extension LazyOutcome: Equatable where Value: Equatable, Failure: Equatable {}
extension LazyOutcome where Failure: Error {
    public init(_ result: Result<Value, Failure>) {
        switch result {
        case .success(let value): self = .success(value)
        case .failure(let error): self = .failure(error)
        }
    }
}

public enum LazyEffect: Sendable, Equatable {
    case startLoad(LazyAttempt)
    case wakeAt(Double)
    case cancelWake
}

/// Effects always need processing. Retrying can start another request while
/// the view remains in the loading state and changed is false.
public struct LazyStep: Sendable, Equatable {
    public var changed: Bool
    public var effects: Effects<LazyEffect>

    public init(changed: Bool = false, effects: Effects<LazyEffect> = .none) {
        self.changed = changed
        self.effects = effects
    }

    public var startedAttempt: LazyAttempt? {
        var value: LazyAttempt?
        for case .startLoad(let attempt) in effects { value = attempt }
        return value
    }
    public var wakeAt: Double? {
        var value: Double?
        for case .wakeAt(let deadline) in effects { value = deadline }
        return value
    }
    public var cancelsWake: Bool { effects.contains(.cancelWake) }

    public func forEachEffect(_ apply: (LazyEffect) throws -> Void) rethrows {
        for effect in effects { try apply(effect) }
    }
}

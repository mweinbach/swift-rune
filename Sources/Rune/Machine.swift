import Foundation

/// Explicit async/load lifecycle state (`rune::Attempt`).
public enum Attempt<Value, Err> {
    case idle
    case loading
    case ready(Value)
    case failed(Err)

    public var isIdle: Bool {
        if case .idle = self { return true }
        return false
    }

    public var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    public var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }

    public var value: Value? {
        if case .ready(let v) = self { return v }
        return nil
    }

    public var error: Err? {
        if case .failed(let e) = self { return e }
        return nil
    }

    public func map<T>(_ transform: (Value) -> T) -> Attempt<T, Err> {
        switch self {
        case .idle: return .idle
        case .loading: return .loading
        case .ready(let v): return .ready(transform(v))
        case .failed(let e): return .failed(e)
        }
    }

    public func mapError<NewErr>(_ transform: (Err) -> NewErr) -> Attempt<Value, NewErr> {
        switch self {
        case .idle: return .idle
        case .loading: return .loading
        case .ready(let v): return .ready(v)
        case .failed(let e): return .failed(transform(e))
        }
    }
}

extension Attempt: Sendable where Value: Sendable, Err: Sendable {}
extension Attempt: Equatable where Value: Equatable, Err: Equatable {}

/// Fencing token issued by `Seq` so answers to earlier requests never match later states (`rune::machine::Attempt`).
public struct AttemptToken: Sendable, Equatable, Hashable, Comparable {
    public let rawValue: UInt64

    public init(_ rawValue: UInt64 = 0) {
        self.rawValue = rawValue
    }

    public static func < (lhs: AttemptToken, rhs: AttemptToken) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Monotonic sequence counter for discarding stale async completions (`rune::Seq`).
public struct Seq: Sendable, Equatable, Hashable {
    public private(set) var current: UInt64 = 0

    public init() {}

    /// Advances the counter and returns the new token.
    public mutating func next() -> UInt64 {
        current &+= 1
        return current
    }

    /// Advances the counter and returns a typed `AttemptToken`.
    public mutating func nextAttempt() -> AttemptToken {
        AttemptToken(next())
    }

    /// Current typed fencing token.
    public var currentAttempt: AttemptToken {
        AttemptToken(current)
    }

    /// True only if `token` matches the most recently issued request.
    public func isCurrent(_ token: UInt64) -> Bool {
        token != 0 && token == current
    }

    /// True only if `token` matches the most recently issued request.
    public func isCurrent(_ token: AttemptToken) -> Bool {
        isCurrent(token.rawValue)
    }

    /// Invalidates any in-flight token without starting a new request.
    public mutating func cancel() {
        current &+= 1
    }
}

/// Small-buffer side-effect accumulator returned from pure state reducers (`rune::Effects<E>`).
/// Stores 0, 1, or 2 effects inline without heap allocation.
public struct Effects<E>: Sequence {
    @usableFromInline
    internal enum Storage {
        case zero
        case one(E)
        case two(E, E)
        case many([E])
    }

    @usableFromInline
    internal var storage: Storage = .zero

    public init() {}

    public static var none: Effects<E> { Effects() }

    public static func one(_ effect: E) -> Effects<E> {
        var out = Effects<E>()
        out.storage = .one(effect)
        return out
    }

    public static func two(_ first: E, _ second: E) -> Effects<E> {
        var out = Effects<E>()
        out.storage = .two(first, second)
        return out
    }

    public mutating func push(_ effect: E) {
        switch storage {
        case .zero:
            storage = .one(effect)
        case .one(let a):
            storage = .two(a, effect)
        case .two(let a, let b):
            storage = .many([a, b, effect])
        case .many(var arr):
            // Drop the enum's ownership before append so a uniquely held
            // buffer grows in place instead of copying after every push.
            storage = .zero
            arr.append(effect)
            storage = .many(arr)
        }
    }

    public mutating func append<S: Sequence>(contentsOf other: S) where S.Element == E {
        for item in other {
            push(item)
        }
    }

    public var isEmpty: Bool {
        count == 0
    }

    public var count: Int {
        switch storage {
        case .zero: return 0
        case .one: return 1
        case .two: return 2
        case .many(let arr): return arr.count
        }
    }

    public var array: [E] {
        switch storage {
        case .zero: return []
        case .one(let a): return [a]
        case .two(let a, let b): return [a, b]
        case .many(let arr): return arr
        }
    }

    /// Clear the list, optionally retaining a spilled buffer for the next transition.
    public mutating func removeAll(keepingCapacity: Bool = false) {
        if keepingCapacity, case .many(var items) = storage {
            storage = .zero
            items.removeAll(keepingCapacity: true)
            storage = .many(items)
        } else {
            storage = .zero
        }
    }

    /// Removes and returns all collected effects in insertion order (`Effects::drain`).
    public mutating func drain() -> [E] {
        let items = array
        storage = .zero
        return items
    }

    public struct Iterator: IteratorProtocol, Sequence {
        @usableFromInline
        internal let storage: Storage
        @usableFromInline
        internal var index = 0

        @inlinable
        internal init(_ storage: Storage) {
            self.storage = storage
        }

        @inlinable
        public mutating func next() -> E? {
            let element: E
            switch storage {
            case .zero:
                return nil
            case .one(let first):
                guard index == 0 else { return nil }
                element = first
            case .two(let first, let second):
                guard index < 2 else { return nil }
                element = index == 0 ? first : second
            case .many(let elements):
                guard index < elements.count else { return nil }
                element = elements[index]
            }
            index += 1
            return .some(element)
        }
    }

    @inlinable
    public func makeIterator() -> Iterator {
        Iterator(storage)
    }
}

extension Effects.Storage: Sendable where E: Sendable {}
extension Effects.Iterator: Sendable where E: Sendable {}
extension Effects: Sendable where E: Sendable {}
extension Effects: Equatable where E: Equatable {
    public static func == (lhs: Effects<E>, rhs: Effects<E>) -> Bool {
        lhs.array == rhs.array
    }
}
extension Effects: Hashable where E: Hashable {
    public func hash(into hasher: inout Hasher) {
        hasher.combine(array)
    }
}

/// Thread-safe coalescing wake callback used by `Live` and background tasks to request a frame.
public final class Waker: @unchecked Sendable {
    private let lock = NSLock()
    private var callback: (@Sendable () -> Void)?

    public init(_ callback: (@Sendable () -> Void)? = nil) {
        self.callback = callback
    }

    public func setCallback(_ cb: @escaping @Sendable () -> Void) {
        // The old closure may release an object whose deinitializer
        // wakes this same handle. Drop its captures outside the lock.
        let previous = lock.withLock {
            let previous = callback
            callback = cb
            return previous
        }
        withExtendedLifetime(previous) {}
    }

    public func wake() {
        lock.lock()
        let cb = callback
        lock.unlock()
        cb?()
    }
}

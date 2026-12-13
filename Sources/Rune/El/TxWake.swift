import Foundation

/// An application-owned timer identifier, scoped to the runtime receiving the transaction.
/// Reusing an identifier replaces its pending wake. Different windows can use identical keys.
public struct WakeKey: RawRepresentable, Hashable, Comparable, Sendable {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public init(_ id: UInt64 = 0) { self.init(rawValue: id) }
    public func raw() -> UInt64 { rawValue }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// The last operation requested for one timer.
public enum KeyedWakeKind: Equatable, Sendable {
    case at(Double)
    case after(Double)
    case atWall(Date)
    case cancel

    internal func deadline(from clock: Double) -> Double? {
        switch self {
        case .at(let due): return due
        case .after(let delay): return Tx.normalizedWakeDeadline(clock + delay, clock: clock)
        case .atWall, .cancel: return nil
        }
    }

    internal func delay(from clock: Double) -> Double? {
        switch self {
        case .at(let due): return Tx.wakeDelay(due: due, clock: clock)
        case .after(let delay): return delay
        case .atWall, .cancel: return nil
        }
    }
}

public struct KeyedWakeRequest: Equatable, Sendable {
    public var key: WakeKey
    public var kind: KeyedWakeKind {
        didSet { exactMS = nil }
    }
    // Preserve the input integer through coalescing, even for dates that
    // Foundation cannot represent to the millisecond.
    private var exactMS: Int64?
    var wallDeadline: Duration? {
        if let exactMS { return .milliseconds(exactMS) }
        if case let .atWall(at) = kind { return WallTime.sinceEpoch(at) }
        return nil
    }

    init(key: WakeKey, unixMS: Int64) {
        self.key = key
        self.kind = .atWall(WallTime.date(.milliseconds(unixMS)))
        self.exactMS = unixMS
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.key == rhs.key && lhs.kind == rhs.kind
    }

    public init(key: WakeKey, kind: KeyedWakeKind) {
        self.key = key
        self.kind = kind
    }
}

internal extension Array where Element == KeyedWakeRequest {
    mutating func record(_ request: KeyedWakeRequest) {
        if let index = firstIndex(where: { $0.key == request.key }) {
            self[index] = request
        } else {
            append(request)
        }
    }
}

extension Tx {
    internal static let keyedWakesKey = "keyedWakes"

    internal var keyedWakes: [KeyedWakeRequest] {
        get { runtimeActions[Self.keyedWakesKey] as? [KeyedWakeRequest] ?? [] }
        set { runtimeActions[Self.keyedWakesKey] = newValue }
    }

    // Preserve the absolute bit pattern, including deadlines closer than one nanosecond.
    // Rust's std::time::Duration represents at most UInt64.max whole seconds.
    internal static func normalizedWakeDeadline(_ due: Double, clock: Double) -> Double? {
        guard due.isFinite else { return nil }
        guard due > 0 else { return 0 }
        let base = clock.isFinite ? max(0, clock) : 0
        return due < Double(UInt64.max) ? due : base + maxWakeDelaySeconds
    }

    /// Arms or replaces an absolute deadline on the logical app clock. A non-finite value disarms.
    public mutating func wakeAtKey(_ key: WakeKey, _ due: Double, file: StaticString = #fileID, line: UInt = #line) {
        let kind = Self.normalizedWakeDeadline(due, clock: clock).map(KeyedWakeKind.at) ?? .cancel
        if let log = LiveFrameLog.current, let delay = kind.delay(from: clock) {
            log.waker(wait: delay, file: file, line: line)
        }
        keyedWakes.record(KeyedWakeRequest(key: key, kind: kind))
    }

    /// Debounces a timer relative to the clock when this transaction is applied.
    public mutating func wakeAfterKey(_ key: WakeKey, _ seconds: Double, file: StaticString = #fileID, line: UInt = #line) {
        guard seconds.isFinite else { cancelWake(key); return }
        LiveFrameLog.current?.waker(wait: max(0, seconds), file: file, line: line)
        keyedWakes.record(.init(key: key, kind: .after(max(0, seconds))))
    }

    public mutating func wakeAfterKey(_ key: WakeKey, _ duration: Duration, file: StaticString = #fileID, line: UInt = #line) {
        wakeAfterKey(key, Self.seconds(duration), file: file, line: line)
    }

    public mutating func wakeAfter(_ duration: Duration, file: StaticString = #fileID, line: UInt = #line) {
        wakeAfter(Self.seconds(duration), file: file, line: line)
    }

    private static func seconds(_ duration: Duration) -> Double {
        let value = duration.components
        return Double(value.seconds) + Double(value.attoseconds) / 1e18
    }

    /// Cancels just this timer. Anonymous wakes and timers with other keys are unaffected.
    public mutating func cancelWake(_ key: WakeKey) {
        keyedWakes.record(.init(key: key, kind: .cancel))
    }

    internal func hasImmediateWake(at now: Double) -> Bool {
        if wakeAfterSeconds == 0 || wallWakes.contains(where: { $0 <= wallNow }) { return true }
        return keyedWakes.contains {
            if let deadline = $0.wallDeadline { return deadline <= wallNow }
            return ($0.kind.deadline(from: now) ?? .infinity) <= now
        }
    }

    internal var hasArmingWakes: Bool {
        wakeAfterSeconds != nil || !wallWakes.isEmpty || keyedWakes.contains { $0.kind != .cancel }
    }
}

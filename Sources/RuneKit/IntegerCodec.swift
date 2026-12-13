import Foundation

public typealias Int64Codec = IntegerCodec<Int64>
public typealias UInt64Codec = IntegerCodec<UInt64>
public typealias Uint64Codec = UInt64Codec

/// Exact ASCII integer editing across the complete width of a signed or unsigned
/// integer. Only the optional accessibility bridge passes through Double.
public struct IntegerCodec<Value: FixedWidthInteger & Sendable>: NumberFieldCodec, Equatable, Sendable {
    private var minimum: Value?
    private var maximum: Value?
    private var increment: Value = 1
    public private(set) var pageSteps: Int64 = 10
    public private(set) var allowsEmpty = true

    public init() {}
    private var lower: Value { minimum ?? .min }
    private var upper: Value { maximum ?? .max }
    private func clamp(_ n: Value) -> Value { Swift.max(lower, Swift.min(upper, n)) }
    private func with(_ f: (inout Self) -> Void) -> Self { var c = self; f(&c); return c }

    public func min(_ value: Value) -> Self {
        with { c in
            c.minimum = value
            if let maximum, maximum < value { c.maximum = value }
        }
    }
    public func max(_ value: Value) -> Self {
        with { c in
            c.maximum = value
            if let minimum, minimum > value { c.minimum = value }
        }
    }
    public func range(_ bounds: ClosedRange<Value>) -> Self {
        with { $0.minimum = bounds.lowerBound; $0.maximum = bounds.upperBound }
    }
    public func step(_ value: Value) -> Self { with { $0.increment = Swift.max(1, value) } }
    public func pageSteps(_ steps: Int64) -> Self { with { $0.pageSteps = Swift.max(1, steps) } }
    public func allowEmpty(_ allow: Bool) -> Self { with { $0.allowsEmpty = allow } }

    private enum Parsed {
        case empty, sign(negative: Bool), value(Value), overflow(negative: Bool), invalid
    }

    private func classified(_ text: String) -> Parsed {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = s.utf8.first else { return .empty }
        let negative = first == 45
        let body = s.utf8.dropFirst(first == 43 || negative ? 1 : 0)
        guard !body.isEmpty else { return .sign(negative: negative) }
        guard body.allSatisfy({ (48...57).contains($0) }) else { return .invalid }
        if let value = Value(s) { return .value(value) }
        if negative && !Value.isSigned && body.allSatisfy({ $0 == 48 }) { return .value(0) }
        return .overflow(negative: negative)
    }

    public func parse(_ text: String) -> Value? {
        guard case let .value(value) = classified(text) else { return nil }
        return value
    }
    public func format(_ value: Value) -> String { String(value) }

    public func parseDraft(_ text: String) -> CodecDraft {
        switch classified(text) {
        case .empty: return .empty
        case let .sign(negative): return negative && !Value.isSigned ? .invalid : .intermediate
        case let .value(n) where lower <= n && n <= upper: return .valid(format(n))
        default: return .invalid
        }
    }

    public func commit(_ text: String, previous: String?) -> String? {
        switch classified(text) {
        case .empty where allowsEmpty: return nil
        case let .value(n): return format(clamp(n))
        case let .overflow(negative): return format(negative ? lower : upper)
        default: return previous.map { parse($0).map { format(clamp($0)) } ?? $0 }
        }
    }

    public func step(_ current: String?, steps: Int64) -> String? {
        let base = current.flatMap(parse) ?? 0
        let ascending = steps >= 0
        let limit = ascending ? Value.max : Value.min
        // The distance between two Int64 values can require all 64 unsigned
        // bits. Compare magnitudes before performing the signed wrapping add.
        let distance = Value.Magnitude(truncatingIfNeeded: ascending ? limit &- base : base &- limit)
        guard let count = Value.Magnitude(exactly: steps.magnitude) else { return format(clamp(limit)) }
        let (amount, overflow) = increment.magnitude.multipliedReportingOverflow(by: count)
        guard !overflow, amount <= distance else { return format(clamp(limit)) }
        let delta = Value(truncatingIfNeeded: amount)
        return format(clamp(ascending ? base &+ delta : base &- delta))
    }

    public func atMin(_ current: String?) -> Bool { current.flatMap(parse).map { $0 <= lower } ?? false }
    public func atMax(_ current: String?) -> Bool { current.flatMap(parse).map { $0 >= upper } ?? false }
    public func toDouble(_ text: String) -> Double? { parse(text).map { Double($0) } }
    public var numericRange: ClosedRange<Double>? {
        guard let minimum, let maximum else { return nil }
        return Double(minimum)...Double(maximum)
    }
    public var numericStep: Double? { Double(increment) }
    public func fromDouble(_ value: Double) -> String? {
        guard value.isFinite else { return nil }
        let rounded = value.rounded()
        if rounded <= Double(Value.min) { return format(lower) }
        if rounded >= Double(Value.max) { return format(upper) }
        return format(clamp(Value(rounded)))
    }
}

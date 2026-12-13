import Foundation

/// A signed 128-bit amount represented as a magnitude so minimum is printable.
/// The package supports macOS 14 and iOS 17, which lack Swift.Int128. Only
/// multiplication by a single word, addition and decimal conversion are needed.
private struct ScaledAmount: Sendable, Equatable, Comparable {
    let negative: Bool
    let high: UInt64
    let low: UInt64

    static let zero = Self(negative: false, high: 0, low: 0)
    static let one = Self(negative: false, high: 0, low: 1)
    static let minimum = Self(negative: true, high: 1 << 63, low: 0)
    static let maximum = Self(negative: false, high: UInt64.max >> 1, low: .max)

    private init(negative: Bool, high: UInt64, low: UInt64) {
        self.negative = negative && (high != 0 || low != 0)
        self.high = high
        self.low = low
    }

    private var fits: Bool { high < (1 << 63) || self == .minimum }
    private static func limit(_ negative: Bool) -> Self { negative ? .minimum : .maximum }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.negative != rhs.negative { return lhs.negative }
        let a = (lhs.high, lhs.low), b = (rhs.high, rhs.low)
        return lhs.negative ? a > b : a < b
    }

    /// Return magnitude * factor + carry, detecting overflow before truncation.
    private func multiplied(_ factor: UInt64, plus carry: UInt64 = 0, negative: Bool) -> Self? {
        let product = low.multipliedFullWidth(by: factor)
        let (lo, wrap) = product.low.addingReportingOverflow(carry)
        let (hi, overflow) = high.multipliedReportingOverflow(by: factor)
        let (sum, carried) = hi.addingReportingOverflow(product.high)
        let (upper, final) = sum.addingReportingOverflow(wrap ? 1 : 0)
        guard !overflow && !carried && !final else { return nil }
        let result = Self(negative: negative, high: upper, low: lo)
        return result.fits ? result : nil
    }

    init?(digits: some Sequence<UInt8>, negative: Bool, roundUp: Bool = false) {
        var value = Self.zero
        for byte in digits {
            guard let next = value.multiplied(10, plus: UInt64(byte - 48), negative: negative) else { return nil }
            value = next
        }
        if roundUp {
            guard let rounded = value.multiplied(1, plus: 1, negative: negative) else { return nil }
            value = rounded
        }
        self = value
    }

    init(clamping number: some BinaryInteger) {
        let negative = number < 0
        self = Self(digits: String(number.magnitude).utf8, negative: negative) ?? Self.limit(negative)
    }

    func advancing(by steps: Int64, increment: Self) -> Self {
        let delta = increment.multiplied(steps.magnitude, negative: steps < 0) ?? Self.limit(steps < 0)
        if negative == delta.negative {
            let (lo, carry) = low.addingReportingOverflow(delta.low)
            let (hi, overflow) = high.addingReportingOverflow(delta.high)
            let (upper, final) = hi.addingReportingOverflow(carry ? 1 : 0)
            let result = Self(negative: negative, high: upper, low: lo)
            return overflow || final || !result.fits ? Self.limit(negative) : result
        }
        let (a, b) = (high, low) >= (delta.high, delta.low) ? (self, delta) : (delta, self)
        let (lo, borrow) = a.low.subtractingReportingOverflow(b.low)
        return Self(negative: a.negative, high: a.high - b.high - (borrow ? 1 : 0), low: lo)
    }

    var digits: String {
        if high == 0 { return String(low) }
        var high = self.high, low = self.low
        var reversed: [UInt8] = []
        repeat {
            let upper = high.quotientAndRemainder(dividingBy: 10)
            let lower = UInt64(10).dividingFullWidth((high: upper.remainder, low: low))
            reversed.append(UInt8(lower.remainder) + 48)
            high = upper.quotient
            low = lower.quotient
        } while high != 0 || low != 0
        return String(decoding: reversed.reversed(), as: UTF8.self)
    }

    var signedDigits: String { negative ? "-" + digits : digits }
}

/// Exact signed fixed-point editing with up to eighteen fractional places.
/// Excess precision stays invalid while typing and rounds half away from zero
/// on commit. Bounds and increments are expressed in the smallest units.
public struct FixedDecimalCodec: NumberFieldCodec, Sendable, Equatable {
    public let scale: UInt8
    private var minimum: ScaledAmount?
    private var maximum: ScaledAmount?
    private var increment = ScaledAmount.one
    private var separators = NumberSeparators()
    private var fixed = false
    public private(set) var allowsEmpty = true
    public private(set) var pageSteps: Int64 = 10

    public init(_ scale: UInt8) { self.scale = min(18, scale) }
    public init(scale: UInt8) { self.init(scale) }

    private var lower: ScaledAmount { minimum ?? .minimum }
    private var upper: ScaledAmount { maximum ?? .maximum }
    private func clamp(_ n: ScaledAmount) -> ScaledAmount { max(lower, min(upper, n)) }
    private func with(_ f: (inout Self) -> Void) -> Self { var c = self; f(&c); return c }

    public func minScaled(_ value: some BinaryInteger) -> Self {
        let limit = ScaledAmount(clamping: value)
        return with { c in
            c.minimum = limit
            if let maximum, maximum < limit { c.maximum = limit }
        }
    }
    public func maxScaled(_ value: some BinaryInteger) -> Self {
        let limit = ScaledAmount(clamping: value)
        return with { c in
            c.maximum = limit
            if let minimum, minimum > limit { c.minimum = limit }
        }
    }
    public func rangeScaled<T: BinaryInteger>(_ range: ClosedRange<T>) -> Self {
        with {
            $0.minimum = ScaledAmount(clamping: range.lowerBound)
            $0.maximum = ScaledAmount(clamping: range.upperBound)
        }
    }
    public func stepScaled(_ value: some BinaryInteger) -> Self {
        with { $0.increment = value > 0 ? ScaledAmount(clamping: value) : .one }
    }
    public func pageSteps(_ steps: Int64) -> Self { with { $0.pageSteps = max(1, steps) } }
    public func fixedDecimals(_ on: Bool = true) -> Self { with { $0.fixed = on } }
    public func allowEmpty(_ allow: Bool) -> Self { with { $0.allowsEmpty = allow } }
    public func decimalSeparator(_ char: Character) -> Self { with { $0.separators.primary = NumberSeparators.sanitized(char) } }
    public func alternateDecimalSeparator(_ char: Character) -> Self { with { $0.separators.setAlternate(char) } }

    private enum Parsed {
        case empty, signOrDot, trailingDot(ScaledAmount), exact(ScaledAmount), rounded(ScaledAmount)
        case overflow(negative: Bool), invalid

        var exact: ScaledAmount? {
            if case let .exact(value) = self { return value }
            return nil
        }
        var rounded: ScaledAmount? {
            switch self {
            case let .exact(value), let .rounded(value), let .trailingDot(value): return value
            default: return nil
            }
        }
    }

    private func classify(_ text: String) -> Parsed {
        let ascii = separators.ascii(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let first = ascii.utf8.first else { return .empty }
        let negative = first == 45
        let body = ascii.utf8.dropFirst(first == 43 || negative ? 1 : 0)
        if body.isEmpty { return .signOrDot }
        if body.elementsEqual([46]) { return scale == 0 ? .invalid : .signOrDot }
        let parts = body.split(separator: 46, maxSplits: 1, omittingEmptySubsequences: false)
        let whole = parts[0]
        let fraction = parts.count > 1 ? parts[1] : body.suffix(0)
        guard whole.allSatisfy({ (48...57).contains($0) }),
              fraction.allSatisfy({ (48...57).contains($0) }) else { return .invalid }
        let places = Int(scale)
        let extra = fraction.dropFirst(places)
        let significant = whole.drop { $0 == 48 }
        // Keep even a gigantic invalid paste bounded during decimal conversion.
        guard significant.count + places <= 39 else { return .overflow(negative: negative) }
        var digits = Array(significant)
        digits.append(contentsOf: fraction.prefix(places))
        if fraction.count < places {
            digits.append(contentsOf: repeatElement(48, count: places - fraction.count))
        }
        let roundUp = (extra.first ?? 48) >= 53
        guard let amount = ScaledAmount(digits: digits, negative: negative, roundUp: roundUp) else {
            return .overflow(negative: negative)
        }
        if parts.count > 1 && fraction.isEmpty { return .trailingDot(amount) }
        return extra.isEmpty ? .exact(amount) : .rounded(amount)
    }

    public func parseScaled64(_ text: String) -> Int64? { classify(text).exact.flatMap { Int64($0.signedDigits) } }
    public func parseScaledRounded64(_ text: String) -> Int64? { classify(text).rounded.flatMap { Int64($0.signedDigits) } }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    public func parseScaled(_ text: String) -> Int128? { classify(text).exact.flatMap { Int128($0.signedDigits) } }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    public func parseScaledRounded(_ text: String) -> Int128? { classify(text).rounded.flatMap { Int128($0.signedDigits) } }

    public func formatScaled(_ value: some BinaryInteger) -> String { format(ScaledAmount(clamping: value)) }

    private func format(_ value: ScaledAmount, separator: Character? = nil) -> String {
        guard scale != 0 else { return value.signedDigits }
        var digits = value.digits
        let places = Int(scale)
        let padding = max(0, places + 1 - digits.utf8.count)
        if padding > 0 { digits = String(repeating: "0", count: padding) + digits }
        let sign = value.negative ? "-" : ""
        let whole = digits.dropLast(places)
        var fraction = digits.suffix(places)
        if !fixed { while fraction.last == "0" { fraction.removeLast() } }
        let prefix = sign + whole
        if fraction.isEmpty { return prefix }
        return prefix + String(separator ?? separators.primary) + fraction
    }

    public func parseDraft(_ text: String) -> CodecDraft {
        switch classify(text) {
        case .empty: return .empty
        case .signOrDot: return .intermediate
        case .trailingDot: return scale == 0 ? .invalid : .intermediate
        case let .exact(value) where lower <= value && value <= upper: return .valid(format(value))
        default: return .invalid
        }
    }

    public func commit(_ text: String, previous: String?) -> String? {
        switch classify(text) {
        case .empty where allowsEmpty: return nil
        case let .exact(value), let .rounded(value), let .trailingDot(value): return format(clamp(value))
        case let .overflow(negative): return format(negative ? lower : upper)
        default: return previous.map { classify($0).rounded.map { format(clamp($0)) } ?? $0 }
        }
    }

    public func step(_ current: String?, steps: Int64) -> String? {
        let base = current.flatMap { classify($0).rounded } ?? .zero
        return format(clamp(base.advancing(by: steps, increment: increment)))
    }
    public func atMin(_ current: String?) -> Bool { current.flatMap { classify($0).rounded }.map { $0 <= lower } ?? false }
    public func atMax(_ current: String?) -> Bool { current.flatMap { classify($0).rounded }.map { $0 >= upper } ?? false }
    private func number(_ amount: ScaledAmount) -> Double? { Double(format(amount, separator: ".")) }
    public func toDouble(_ text: String) -> Double? { classify(text).rounded.flatMap(number).map(numberNormalizeZero) }
    public var numericRange: ClosedRange<Double>? {
        guard let minimum, let maximum, let a = number(minimum), let b = number(maximum) else { return nil }
        return a...b
    }
    public var numericStep: Double? { number(increment) }
    public func fromDouble(_ value: Double) -> String? {
        guard value.isFinite else { return nil }
        return commit(String(format: "%.*f", Int(scale), value), previous: nil)
    }
}

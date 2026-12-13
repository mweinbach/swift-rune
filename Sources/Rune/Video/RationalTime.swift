/// A signed timeline index. Negative values represent pre-roll.
public struct FrameIndex: Sendable, Hashable, Comparable, ExpressibleByIntegerLiteral, CustomStringConvertible {
    public let rawValue: Int64
    public static let zero = Self(0)

    public init(_ frame: Int64) { rawValue = frame }
    public init(integerLiteral value: Int64) { self.init(value) }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    public var description: String { String(rawValue) }
    public var isNonNegative: Bool { rawValue >= 0 }
    public func clampNonNegative() -> Self { max(.zero, self) }
    public func next() -> Self { saturatingAdd(1) }
    public func prev() -> Self { saturatingSub(1) }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    public func diff(_ other: Self) -> Int128 { Int128(rawValue) - Int128(other.rawValue) }

    public func checkedAdd(_ delta: Int64) -> Self? {
        let (result, overflow) = rawValue.addingReportingOverflow(delta)
        return overflow ? nil : Self(result)
    }

    public func checkedSub(_ delta: Int64) -> Self? {
        let (result, overflow) = rawValue.subtractingReportingOverflow(delta)
        return overflow ? nil : Self(result)
    }

    public func saturatingAdd(_ delta: Int64) -> Self {
        checkedAdd(delta) ?? Self(delta < 0 ? .min : .max)
    }

    public func saturatingSub(_ delta: Int64) -> Self {
        checkedSub(delta) ?? Self(delta > 0 ? .min : .max)
    }
}

internal func mediaGCD<T: UnsignedInteger>(_ a: T, _ b: T) -> T {
    var a = a, b = b
    while b != 0 { (a, b) = (b, a % b) }
    return a
}

/// Exact frames per second. The ratio is always reduced and strictly positive.
public struct FrameRate: Sendable, Hashable, Comparable, CustomStringConvertible {
    public let num: UInt32
    public let den: UInt32
    public static let ntsc23_976 = Self(24_000, 1_001)!
    public static let ntsc29_97 = Self(30_000, 1_001)!
    public static let ntsc59_94 = Self(60_000, 1_001)!
    public static let fps24 = Self(24)!
    public static let fps25 = Self(25)!
    public static let fps30 = Self(30)!
    public static let fps50 = Self(50)!
    public static let fps60 = Self(60)!
    public static let fps120 = Self(120)!

    public init?(_ num: UInt32, _ den: UInt32 = 1) {
        guard num != 0, den != 0 else { return nil }
        let gcd = mediaGCD(num, den)
        self.num = num / gcd
        self.den = den / gcd
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        UInt64(lhs.num) * UInt64(rhs.den) < UInt64(rhs.num) * UInt64(lhs.den)
    }

    public var description: String {
        den == 1 ? "\(num) fps" : "\(num)/\(den) fps"
    }

    public var framesPerSecond: Double { Double(num) / Double(den) }
}

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
extension FrameRate {
    public var frameDurationRational: RationalTime { frameTime(1) }
    public var frameDuration: Duration { frameDurationRational.toDurationRound()! }

    public func frameTime(_ frame: FrameIndex) -> RationalTime {
        RationalTime(Int128(frame.rawValue) * Int128(den), UInt128(num))!
    }

    /// Floor, including for negative timestamps, with saturation at the index limits.
    public func frameAtTime(_ time: RationalTime) -> FrameIndex {
        let negative = time.num < 0
        let limit = FrameIndex(negative ? .min : .max)
        let (whole, fraction) = time.num.magnitude.quotientAndRemainder(dividingBy: time.den)
        let (base, overflow) = whole.multipliedReportingOverflow(by: UInt128(num))
        guard !overflow else { return limit }
        // Split off whole seconds so the fractional product can use full-width
        // division even when the denominator is close to UInt128.max.
        let (extra, remainder) = time.den.dividingFullWidth(fraction.multipliedFullWidth(by: UInt128(num)))
        let (ticks, carried) = base.addingReportingOverflow(extra)
        guard !carried else { return limit }
        let (frames, partial) = ticks.quotientAndRemainder(dividingBy: UInt128(den))
        guard let count = Int64(exactly: frames) else { return limit }
        if !negative { return FrameIndex(count) }
        return FrameIndex(-count - (partial == 0 && remainder == 0 ? 0 : 1))
    }

    public func frameAtDuration(_ time: Duration) -> FrameIndex {
        frameAtTime(RationalTime(time))
    }

    public func frameAtAudioSamples(_ samples: UInt64, sampleRate: UInt32) -> FrameIndex? {
        RationalTime(audioSamples: samples, sampleRate: sampleRate).map(frameAtTime)
    }
}

/// Exact signed time in seconds. Reduction makes equal times interchangeable as dictionary keys.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public struct RationalTime: Sendable, Hashable, Comparable, CustomStringConvertible {
    public let num: Int128
    public let den: UInt128
    public static let zero = Self(0, 1)!

    public init?(_ num: Int128, _ den: UInt128) {
        guard den > 0 else { return nil }
        let gcd = mediaGCD(num.magnitude, den)
        let magnitude = num.magnitude / gcd
        self.num = Int128(bitPattern: num < 0 ? 0 &- magnitude : magnitude)
        self.den = den / gcd
    }

    public static func seconds(_ value: Int64) -> Self { Self(Int128(value), 1)! }
    public static func milliseconds(_ value: Int64) -> Self { Self(Int128(value), 1_000)! }
    public static func microseconds(_ value: Int64) -> Self { Self(Int128(value), 1_000_000)! }
    public static func nanoseconds(_ value: Int128) -> Self { Self(value, 1_000_000_000)! }

    public init(_ duration: Duration) {
        // The integer seconds in Duration.components would overflow on
        // valid timestamps in the upper half of the UInt64 time range.
        self = Self(duration.attoseconds, 1_000_000_000_000_000_000)!
    }

    public init?(audioSamples: UInt64, sampleRate: UInt32) {
        self.init(Int128(audioSamples), UInt128(sampleRate))
    }

    public init(audioPosition: AudioPosition) {
        self = Self(audioSamples: audioPosition.heardFrames, sampleRate: audioPosition.sampleRate) ?? .zero
    }

    public var description: String { den == 1 ? "\(num)s" : "\(num)/\(den)s" }
    public var isZero: Bool { num == 0 }
    public var isNegative: Bool { num < 0 }
    public var seconds: Double { Double(num) / Double(den) }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        if (lhs.num < 0) != (rhs.num < 0) { return lhs.num < 0 }
        let l = lhs.num.magnitude.multipliedFullWidth(by: rhs.den)
        let r = rhs.num.magnitude.multipliedFullWidth(by: lhs.den)
        return lhs.num < 0 ? l > r : l < r
    }

    public func checkedNeg() -> Self? { num == .min ? nil : Self(-num, den) }
    public func absDiff(_ other: Self) -> Self? {
        self >= other ? checkedSub(other) : other.checkedSub(self)
    }

    public func checkedAdd(_ other: Self) -> Self? { combine(other, subtract: false) }
    public func checkedSub(_ other: Self) -> Self? { combine(other, subtract: true) }

    private func combine(_ other: Self, subtract: Bool) -> Self? {
        // The checked clock contract requires both signed scale factors to
        // fit, even when one of the numerators to be scaled is zero.
        let gcd = mediaGCD(den, other.den)
        guard let left = Int128(exactly: other.den / gcd),
              let right = Int128(exactly: den / gcd) else { return nil }
        let (common, overflow) = den.multipliedReportingOverflow(by: UInt128(left))
        let (a, aOverflow) = num.multipliedReportingOverflow(by: left)
        let (b, bOverflow) = other.num.multipliedReportingOverflow(by: right)
        guard !overflow, !aOverflow, !bOverflow else { return nil }
        let (result, failed) = subtract ? a.subtractingReportingOverflow(b) : a.addingReportingOverflow(b)
        return failed ? nil : Self(result, common)
    }

    public func toDurationFloor() -> Duration? { duration(rounded: .down) }
    public func toDurationCeil() -> Duration? { duration(rounded: .up) }
    public func toDurationRound() -> Duration? { duration(rounded: .toNearestOrAwayFromZero) }

    private func duration(rounded rule: FloatingPointRoundingRule) -> Duration? {
        guard num >= 0 else { return nil }
        let (whole, remainder) = num.magnitude.quotientAndRemainder(dividingBy: den)
        guard let seconds = UInt64(exactly: whole) else { return nil }
        var (nanos, fraction) = den.dividingFullWidth(remainder.multipliedFullWidth(by: 1_000_000_000))
        if (rule == .up && fraction != 0) || (rule == .toNearestOrAwayFromZero && fraction >= den - fraction) {
            nanos += 1
        }
        if seconds == .max && nanos == 1_000_000_000 { return nil }
        return .seconds(seconds) + .nanoseconds(Int64(nanos))
    }
}

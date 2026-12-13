/// Monotonic instants in Rune use seconds. Stage totals are stored in whole
/// nanoseconds, so adjacent timestamps share the same rounded boundary.
@inline(__always)
func monitorNanos(_ seconds: Double) -> UInt64 {
    guard seconds > 0 else { return 0 }
    let value = (seconds * 1e9).rounded()
    return value < Double(UInt64.max) ? UInt64(value) : .max
}

@inline(__always)
func elapsedNanos(_ start: Double, _ end: Double) -> UInt64 {
    guard end > start else { return 0 }
    if start >= 0 && end < 18_446_744_073 {
        return monitorNanos(end) - monitorNanos(start)
    }
    return monitorNanos(end - start)
}

extension Duration {
    var monitorSeconds: Double {
        let (s, a) = components
        return Double(s) + Double(a) * 1e-18
    }

    var monitorNanoseconds: UInt64 {
        guard self > .zero else { return 0 }
        let (s, a) = components
        let (whole, overflow) = UInt64(s).multipliedReportingOverflow(by: 1_000_000_000)
        return overflow ? .max : whole.addingClamped(UInt64(a / 1_000_000_000))
    }

    var monitorMicroseconds: UInt64 {
        guard self > .zero else { return 0 }
        let (s, a) = components
        let (whole, overflow) = UInt64(s).multipliedReportingOverflow(by: 1_000_000)
        return overflow ? .max : whole.addingClamped(UInt64(a / 1_000_000_000_000))
    }
}

extension FixedWidthInteger where Self: UnsignedInteger {
    @inline(__always)
    func addingClamped(_ value: Self) -> Self {
        self + Swift.min(Self.max - self, value)
    }

    @inline(__always)
    func subtractingClamped(_ value: Self) -> Self {
        self - Swift.min(self, value)
    }
}

/// Rolling statistics sum up to 1,000 full-width counters. Two words keep
/// exact totals on platforms predating Swift's native 128-bit integers.
struct MonitorSum: Sendable, Comparable {
    private(set) var high: UInt64 = 0
    private(set) var low: UInt64 = 0

    init(high: UInt64 = 0, low: UInt64 = 0) {
        self.high = high
        self.low = low
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.high == rhs.high ? lhs.low < rhs.low : lhs.high < rhs.high
    }

    mutating func add(_ value: UInt64) {
        let (next, carry) = low.addingReportingOverflow(value)
        low = next
        if carry { high += 1 }
    }

    mutating func subtract(_ value: UInt64) {
        let (next, borrow) = low.subtractingReportingOverflow(value)
        low = next
        if borrow {
            if high == 0 { low = 0 } else { high -= 1 }
        }
    }

    func mean(count: Int) -> UInt64 {
        guard count > 0 else { return 0 }
        let divisor = UInt64(count)
        return high >= divisor ? .max : divisor.dividingFullWidth((high, low)).quotient
    }

    var asDouble: Double { Double(high) * 0x1p64 + Double(low) }
}

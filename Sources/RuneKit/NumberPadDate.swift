#if !RuneKitCoreOnly || RuneKitNumberPad
/// A fixed-width keypad draft. Digits are always in the displayed order.
/// Completion is separate from submission so a program can accept either event.
public protocol PadEntryBuffer<Value>: Sendable, Equatable {
    associatedtype Value: Sendable & Equatable
    var len: Int { get }
    var isComplete: Bool { get }
    var value: Value? { get }
    func disabledDigit(_ digit: UInt8) -> Bool
    func formattedWith(_ placeholder: Character) -> String
    mutating func apply(_ key: PadKey) -> PadEntryOutcome<Value>
}

public extension PadEntryBuffer {
    var isEmpty: Bool { len == 0 }
    var disabledDigits: [Bool] { (UInt8(0)...9).map(disabledDigit) }
    func formatted() -> String { formattedWith("_") }

    @discardableResult
    mutating func pushDigit(_ digit: UInt8) -> PadEntryOutcome<Value> { apply(.digit(digit)) }
    @discardableResult
    mutating func popDigit() -> PadEntryOutcome<Value> { apply(.backspace) }
    @discardableResult
    mutating func clear() -> PadEntryOutcome<Value> { apply(.clear) }
}

func boundedPadValue<Value: Comparable>(_ value: Value?, _ lower: Value?, _ upper: Value?) -> Value? {
    guard let value else { return nil }
    if let lower, value < lower { return nil }
    if let upper, value > upper { return nil }
    return value
}

/// A prefix of a zero-padded decimal slot describes one contiguous integer range.
func padSlot(_ digits: [UInt8], _ start: Int, _ width: Int = 2) -> ClosedRange<Int> {
    var prefix = 0
    var scale = 1
    for i in start..<(start + width) {
        if i < digits.count { prefix = prefix * 10 + Int(digits[i]) }
        else { scale *= 10 }
    }
    let lo = prefix * scale
    return lo...(lo + scale - 1)
}

func padGroups(_ digits: [UInt8], _ widths: [Int], _ separator: String, _ placeholder: Character) -> String {
    var text = ""
    var index = 0
    for width in widths {
        if index > 0 { text += separator }
        for _ in 0..<width {
            text.append(index < digits.count ? Character(UnicodeScalar(48 + digits[index])) : placeholder)
            index += 1
        }
    }
    return text
}

/// Eight-slot Gregorian input with prefix feasibility across the entire permitted
/// date interval, including years entered after the month and day.
public struct DatePadBuffer: PadEntryBuffer {
    public let order: DateOrder
    public private(set) var digits: [UInt8] = []
    private var lower: DateValue?
    private var upper: DateValue?

    public init(_ order: DateOrder = .ymd) { self.order = order }

    public static func fromValue(_ order: DateOrder, _ date: DateValue?) -> Self {
        var buffer = Self(order)
        buffer.setValue(date)
        return buffer
    }

    public func min(_ min: DateValue?) -> Self { var copy = self; copy.lower = min; return copy }
    public func max(_ max: DateValue?) -> Self { var copy = self; copy.upper = max; return copy }
    public mutating func setBounds(min: DateValue?, max: DateValue?) { lower = min; upper = max }

    public var len: Int { digits.count }
    public var isComplete: Bool { len == 8 }

    public var activeSegment: DateSegment? {
        guard !isComplete else { return nil }
        switch order {
        case .ymd: return len < 4 ? .year : (len < 6 ? .month : .day)
        case .mdy: return len < 2 ? .month : (len < 4 ? .day : .year)
        case .dmy: return len < 2 ? .day : (len < 4 ? .month : .year)
        }
    }

    public mutating func setValue(_ date: DateValue?) {
        digits.removeAll(keepingCapacity: true)
        guard let date else { return }
        digits = date.format(order).utf8.compactMap { (48...57).contains($0) ? $0 - 48 : nil }
    }

    private func slots(_ draft: [UInt8]) -> (year: ClosedRange<Int>, month: ClosedRange<Int>, day: ClosedRange<Int>) {
        switch order {
        case .ymd: (padSlot(draft, 0, 4), padSlot(draft, 4), padSlot(draft, 6))
        case .mdy: (padSlot(draft, 4, 4), padSlot(draft, 0), padSlot(draft, 2))
        case .dmy: (padSlot(draft, 4, 4), padSlot(draft, 2), padSlot(draft, 0))
        }
    }

    public var value: DateValue? {
        guard isComplete else { return nil }
        let (years, months, days) = slots(digits)
        let date = DateValue(Int32(years.lowerBound), UInt8(months.lowerBound), UInt8(days.lowerBound))
        return boundedPadValue(date, lower, upper)
    }

    private func feasible(_ draft: [UInt8]) -> Bool {
        if let lower, let upper, lower > upper { return false }
        let (years, months, days) = slots(draft)
        let first = Swift.max(Int32(years.lowerBound), lower?.year ?? dateValueMinYear)
        let last = Swift.min(Int32(years.upperBound), upper?.year ?? dateValueMaxYear)
        guard first <= last else { return false }

        // Only boundary years can be clipped by the date limits. All interior
        // years have identical month lengths except for leap days in February.
        func leaps(through year: Int32) -> Int32 { year / 4 - year / 100 + year / 400 }
        let includesLeap = first + 1 < last && leaps(through: last - 1) > leaps(through: first)
        for m in 1...12 where months.contains(m) {
            let month = UInt8(m)
            func acceptsBoundary(_ year: Int32) -> Bool {
                var lo = 1
                var hi = Int(DateValue.daysInMonth(year, month))
                if let lower, lower.year == year {
                    guard month >= lower.month else { return false }
                    if month == lower.month { lo = Int(lower.day) }
                }
                if let upper, upper.year == year {
                    guard month <= upper.month else { return false }
                    if month == upper.month { hi = Int(upper.day) }
                }
                return lo <= hi && days.overlaps(lo...hi)
            }
            if acceptsBoundary(first) || (last != first && acceptsBoundary(last)) { return true }
            if first + 1 < last {
                let lastDay = DateValue.daysInMonth(includesLeap ? 2000 : 2001, month)
                if days.overlaps(1...Int(lastDay)) { return true }
            }
        }
        return false
    }

    public func disabledDigit(_ digit: UInt8) -> Bool {
        digit > 9 || isComplete || !feasible(digits + [digit])
    }

    @discardableResult
    public mutating func apply(_ key: PadKey) -> PadEntryOutcome<DateValue> {
        switch key {
        case .digit(let digit):
            guard !disabledDigit(digit) else { return .rejected }
            digits.append(digit)
            if let value { return .completed(value) }
            return .changed(nil)
        case .backspace: return digits.popLast() != nil ? .changed(nil) : .noop
        case .clear:
            guard !isEmpty else { return .noop }
            digits.removeAll(keepingCapacity: true)
            return .cleared
        case .action: return .submitted
        case .decimal, .sign: return .rejected
        }
    }

    public func formattedWith(_ placeholder: Character) -> String {
        padGroups(digits, order == .ymd ? [4, 2, 2] : [2, 2, 4], order.separator, placeholder)
    }
}
#endif

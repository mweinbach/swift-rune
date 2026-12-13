#if !RuneKitCoreOnly || RuneKitNumberPad
import RuneI18n

/// A four- or six-slot local time draft. Twelve-hour entry keeps a separate
/// meridiem bit so that changing it never disturbs the digit positions.
public struct TimePadBuffer: PadEntryBuffer {
    public let cycle: HourCycle
    public private(set) var showsSeconds = false
    public private(set) var isPm = false
    public private(set) var digits: [UInt8] = []
    private var lower: TimeValue?
    private var upper: TimeValue?

    public init(_ cycle: HourCycle = .h24) { self.cycle = cycle }

    public static func fromValue(_ cycle: HourCycle, showSeconds: Bool, _ time: TimeValue?) -> Self {
        var buffer = Self(cycle).showSeconds(showSeconds)
        buffer.setValue(time)
        return buffer
    }

    public func showSeconds(_ show: Bool = true) -> Self {
        var copy = self
        copy.showsSeconds = show
        if copy.len > copy.capacity { copy.digits.removeLast(copy.len - copy.capacity) }
        return copy
    }

    public func min(_ min: TimeValue?) -> Self { var copy = self; copy.lower = min; return copy }
    public func max(_ max: TimeValue?) -> Self { var copy = self; copy.upper = max; return copy }
    public mutating func setBounds(min: TimeValue?, max: TimeValue?) { lower = min; upper = max }

    public func pm(_ pm: Bool) -> Self { var copy = self; copy.setPm(pm); return copy }
    public mutating func setPm(_ pm: Bool) { isPm = pm }

    @discardableResult
    public mutating func togglePm() -> Bool { isPm.toggle(); return isPm }

    public var len: Int { digits.count }
    public var capacity: Int { showsSeconds ? 6 : 4 }
    public var isComplete: Bool { len == capacity }

    public var activeSegment: TimeSegment? {
        guard !isComplete else { return nil }
        return len < 2 ? .hour : (len < 4 ? .minute : .second)
    }

    public mutating func setValue(_ time: TimeValue?) {
        digits.removeAll(keepingCapacity: true)
        guard let time else { return }
        isPm = time.isPm
        let hour = cycle == .h24 ? time.hour : time.hour12.0
        digits += [hour / 10, hour % 10, time.minute / 10, time.minute % 10]
        if showsSeconds { digits += [time.second / 10, time.second % 10] }
    }

    private func hour24(_ displayHour: Int) -> Int? {
        if cycle == .h24 { return displayHour <= 23 ? displayHour : nil }
        guard (1...12).contains(displayHour) else { return nil }
        return displayHour % 12 + (isPm ? 12 : 0)
    }

    public var value: TimeValue? {
        guard isComplete, let hour = hour24(Int(digits[0]) * 10 + Int(digits[1])) else { return nil }
        let minute = digits[2] * 10 + digits[3]
        let second = showsSeconds ? digits[4] * 10 + digits[5] : 0
        return boundedPadValue(TimeValue(UInt8(hour), minute, second), lower, upper)
    }

    /// Wrap around midnight only when both ends are unbounded.
    @discardableResult
    public mutating func stepMinutes(_ delta: Int32) -> TimeValue? {
        guard let current = value else { return nil }
        let seconds = Int64(current.toSeconds) + Int64(delta) * 60
        let next: TimeValue
        if lower == nil && upper == nil {
            next = .fromSecondsWrapped(seconds)
        } else {
            let lo = Int64(lower?.toSeconds ?? 0)
            let hi = Int64(upper?.toSeconds ?? timeFieldSecondsPerDay - 1)
            guard lo <= hi, let bounded = TimeValue.fromSeconds(UInt32(Swift.max(lo, Swift.min(hi, seconds)))) else {
                return nil
            }
            next = bounded
        }
        setValue(next)
        return next
    }

    private func feasible(_ draft: [UInt8]) -> Bool {
        let start = Int(lower?.toSeconds ?? 0)
        let end = Int(upper?.toSeconds ?? timeFieldSecondsPerDay - 1)
        let hours = padSlot(draft, 0)
        let minutes = padSlot(draft, 2)
        let seconds = showsSeconds ? padSlot(draft, 4) : 0...0
        guard start <= end, minutes.lowerBound <= 59, seconds.lowerBound <= 59 else { return false }
        for raw in hours where raw <= 23 {
            guard let hour = hour24(raw) else { continue }
            let base = hour * 3600
            // A whole-minute keypad cannot satisfy bounds that contain only
            // nonzero seconds, even when their enclosing minute looks valid.
            let lo = Swift.max(base + minutes.lowerBound * 60 + seconds.lowerBound, start)
            let hi = Swift.min(base + Swift.min(59, minutes.upperBound) * 60 + Swift.min(59, seconds.upperBound), end)
            if lo <= hi && (showsSeconds || (lo + 59) / 60 <= hi / 60) { return true }
        }
        return false
    }

    public func disabledDigit(_ digit: UInt8) -> Bool {
        digit > 9 || isComplete || !feasible(digits + [digit])
    }

    @discardableResult
    public mutating func apply(_ key: PadKey) -> PadEntryOutcome<TimeValue> {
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
        var text = padGroups(digits, showsSeconds ? [2, 2, 2] : [2, 2], ":", placeholder)
        if cycle == .h12 { text += isPm ? " PM" : " AM" }
        return text
    }
}

func padTimeBounds(
    _ date: DateValue?, _ lower: DateTimeValue?, _ upper: DateTimeValue?
) -> (TimeValue?, TimeValue?) {
    guard let date else { return (nil, nil) }
    return (date == lower?.date ? lower?.time : nil, date == upper?.date ? upper?.time : nil)
}

/// A date followed by time. Completing the date recomputes the clock constraints
/// for the selected day. Backspace can cross back into the date at any time.
public struct DateTimePadBuffer: PadEntryBuffer {
    public private(set) var date: DatePadBuffer
    public private(set) var time: TimePadBuffer
    private var lower: DateTimeValue?
    private var upper: DateTimeValue?

    public init(_ order: DateOrder = .ymd, _ cycle: HourCycle = .h24) {
        date = DatePadBuffer(order)
        time = TimePadBuffer(cycle)
    }

    public func showSeconds(_ show: Bool = true) -> Self {
        var copy = self
        copy.time = time.showSeconds(show)
        return copy
    }

    public func min(_ min: DateTimeValue?) -> Self { var copy = self; copy.setBounds(min: min, max: upper); return copy }
    public func max(_ max: DateTimeValue?) -> Self { var copy = self; copy.setBounds(min: lower, max: max); return copy }
    public mutating func setBounds(min: DateTimeValue?, max: DateTimeValue?) {
        lower = min
        upper = max
        date.setBounds(min: min?.date, max: max?.date)
        syncTimeBounds()
    }

    private mutating func syncTimeBounds() {
        let (lo, hi) = padTimeBounds(date.value, lower, upper)
        time.setBounds(min: lo, max: hi)
    }

    public mutating func setPm(_ pm: Bool) { time.setPm(pm) }

    @discardableResult
    public mutating func togglePm() -> Bool { time.togglePm() }

    public mutating func setValue(_ value: DateTimeValue?) {
        date.setValue(value?.date)
        time.setValue(value?.time)
        syncTimeBounds()
    }

    public var len: Int { date.len + time.len }
    public var isComplete: Bool { date.isComplete && time.isComplete }

    public var activeSegment: DateTimeSegment? {
        date.activeSegment.map(DateTimeSegment.date) ?? time.activeSegment.map(DateTimeSegment.time)
    }

    public var value: DateTimeValue? {
        guard let day = date.value, let clock = time.value else { return nil }
        return boundedPadValue(DateTimeValue(day, clock), lower, upper)
    }

    public func disabledDigit(_ digit: UInt8) -> Bool {
        if date.isComplete { return time.disabledDigit(digit) }
        if let lower, let upper, lower > upper { return true }
        return date.disabledDigit(digit)
    }

    @discardableResult
    public mutating func apply(_ key: PadKey) -> PadEntryOutcome<DateTimeValue> {
        switch key {
        case .digit(let digit):
            if date.isComplete {
                guard time.pushDigit(digit) != .rejected else { return .rejected }
                if let value { return .completed(value) }
            } else {
                if let lower, let upper, lower > upper { return .rejected }
                guard date.pushDigit(digit) != .rejected else { return .rejected }
                syncTimeBounds()
            }
            return .changed(value)
        case .backspace:
            if time.popDigit() != .noop { return .changed(nil) }
            guard date.popDigit() != .noop else { return .noop }
            syncTimeBounds()
            return .changed(nil)
        case .clear:
            guard !isEmpty else { return .noop }
            setValue(nil)
            return .cleared
        case .action: return .submitted
        case .decimal, .sign: return .rejected
        }
    }

    public func formattedWith(_ placeholder: Character) -> String {
        date.formattedWith(placeholder) + " " + time.formattedWith(placeholder)
    }
}
#endif

import Rune

extension TimeSegment {
    func digitBounds(_ cycle: HourCycle) -> SegmentDigitBounds? {
        switch self {
        case .hour where cycle == .h12: (2, 1, 12, true)
        case .hour: (2, 0, 23, false)
        case .minute, .second: (2, 0, 59, false)
        case .period: nil
        }
    }
}

extension TimeFieldState: SegmentEditor {
    typealias Value = TimeValue
    typealias Segment = TimeSegment
    typealias Spec = TimeSpec

    static func segments(_ spec: TimeSpec) -> [TimeSegment] {
        timeSegments(spec.cycle, showSeconds: spec.showSeconds)
    }
    func digitBounds(_ segment: TimeSegment, _ spec: TimeSpec) -> SegmentDigitBounds? {
        segment.digitBounds(spec.cycle)
    }
    mutating func applyDigit(_ value: UInt32, to segment: TimeSegment, _ spec: TimeSpec) {
        applySegmentNumber(segment, value, spec.cycle)
    }
    mutating func clear(_ segment: TimeSegment, _ spec: TimeSpec) {
        clearSegment(segment, allowEmpty: spec.allowEmpty, spec.cycle)
    }
    mutating func updatePeriod(_ text: String) -> Bool {
        switch text.first {
        case "a", "A": setPeriod(false)
        case "p", "P": setPeriod(true)
        case " ": setPeriod(!(pmRaw ?? false))
        default: return false
        }
        return true
    }
    mutating func period(_ text: String, _ spec: TimeSpec) -> Bool {
        guard updatePeriod(text) else { return false }
        clampSlotsToBounds(spec)
        return true
    }
}

extension DateTimeFieldState: SegmentEditor {
    typealias Value = DateTimeValue
    typealias Segment = DateTimeSegment
    typealias Spec = DateTimeSpec

    static func segments(_ spec: DateTimeSpec) -> [DateTimeSegment] {
        dateTimeSegments(spec.order, spec.time.cycle, showSeconds: spec.time.showSeconds)
    }
    func digitBounds(_ segment: DateTimeSegment, _ spec: DateTimeSpec) -> SegmentDigitBounds? {
        switch segment {
        case .date(let date): date.digitBounds(maxDay: maxDayForCurrent())
        case .time(let time): time.digitBounds(spec.time.cycle)
        }
    }
    mutating func applyDigit(_ value: UInt32, to segment: DateTimeSegment, _ spec: DateTimeSpec) {
        applySegmentNumber(segment, value, spec)
    }
    mutating func clear(_ segment: DateTimeSegment, _ spec: DateTimeSpec) {
        clearSegment(segment, spec)
    }
    mutating func period(_ text: String, _ spec: DateTimeSpec) -> Bool {
        guard timeField.updatePeriod(text) else { return false }
        if spec.isBounded, let dateTime = assembled(spec) { syncSlots(from: spec.clamp(dateTime)) }
        return true
    }
}

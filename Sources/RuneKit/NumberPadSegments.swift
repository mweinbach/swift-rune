#if !RuneKitCoreOnly || RuneKitNumberPad
import RuneI18n

/// Digit masks follow the editable segment's prefix, not the rendered text,
/// which may already reflect a temporarily clamped value.
public func dateDisabledDigits(_ state: DateFieldState, min: DateValue? = nil, max: DateValue? = nil) -> [Bool] {
    dateMask(state.phase, state.value, min, max)
}

public func timeDisabledDigits(
    _ state: TimeFieldState, cycle: HourCycle = .h24, min: TimeValue? = nil, max: TimeValue? = nil
) -> [Bool] {
    timeMask(state.phase, state.value, cycle, min, max)
}

public func dateTimeDisabledDigits(
    _ state: DateTimeFieldState, cycle: HourCycle = .h24, min: DateTimeValue? = nil, max: DateTimeValue? = nil
) -> [Bool] {
    switch state.phase.activeSegment {
    case .none: return noDigitsDisabled
    case .date(let segment):
        let phase: SegmentEditPhase<DateSegment> = state.phase.typingFor(.date(segment))
            .map { .typing(segment: segment, buffer: $0.0, digits: $0.1) } ?? .focused(segment: segment)
        return dateMask(phase, state.date, min?.date, max?.date)
    case .time(let segment):
        let phase: SegmentEditPhase<TimeSegment> = state.phase.typingFor(.time(segment))
            .map { .typing(segment: segment, buffer: $0.0, digits: $0.1) } ?? .focused(segment: segment)
        let (lo, hi) = padTimeBounds(state.date, min, max)
        return timeMask(phase, state.time, cycle, lo, hi)
    }
}

private let allDigitsDisabled = Array(repeating: true, count: 10)
private let noDigitsDisabled = Array(repeating: false, count: 10)

private func dateMask(
    _ phase: SegmentEditPhase<DateSegment>, _ current: DateValue?, _ lower: DateValue?, _ upper: DateValue?
) -> [Bool] {
    guard let segment = phase.activeSegment else { return noDigitsDisabled }
    if let lower, let upper, lower > upper { return allDigitsDisabled }
    let prefix = phase.typingFor(segment)
    switch segment {
    case .year:
        return segmentMask(prefix, 4, Int(lower?.year ?? dateValueMinYear), Int(upper?.year ?? dateValueMaxYear))
    case .month:
        let lo = lower.flatMap { $0.year == current?.year ? $0.month : nil }
        let hi = upper.flatMap { $0.year == current?.year ? $0.month : nil }
        return segmentMask(prefix, 2, Int(lo ?? 1), Int(hi ?? 12))
    case .day:
        let last = current.map { DateValue.daysInMonth($0.year, $0.month) } ?? 31
        let lo = lower.flatMap { $0.year == current?.year && $0.month == current?.month ? $0.day : nil }
        let hi = upper.flatMap { $0.year == current?.year && $0.month == current?.month ? $0.day : nil }
        return segmentMask(prefix, 2, Int(lo ?? 1), Int(min(hi ?? last, last)))
    }
}

private func timeMask(
    _ phase: SegmentEditPhase<TimeSegment>, _ current: TimeValue?, _ cycle: HourCycle,
    _ lower: TimeValue?, _ upper: TimeValue?
) -> [Bool] {
    guard let segment = phase.activeSegment else { return noDigitsDisabled }
    if let lower, let upper, lower > upper { return allDigitsDisabled }
    let prefix = phase.typingFor(segment)
    switch segment {
    case .hour:
        return cycle == .h12 ? segmentMask(prefix, 2, 1, 12)
            : segmentMask(prefix, 2, Int(lower?.hour ?? 0), Int(upper?.hour ?? 23))
    case .minute:
        let lo = lower.flatMap { $0.hour == current?.hour ? $0.minute : nil }
        let hi = upper.flatMap { $0.hour == current?.hour ? $0.minute : nil }
        return segmentMask(prefix, 2, Int(lo ?? 0), Int(hi ?? 59))
    case .second:
        let lo = lower.flatMap { $0.hour == current?.hour && $0.minute == current?.minute ? $0.second : nil }
        let hi = upper.flatMap { $0.hour == current?.hour && $0.minute == current?.minute ? $0.second : nil }
        return segmentMask(prefix, 2, Int(lo ?? 0), Int(hi ?? 59))
    case .period: return allDigitsDisabled
    }
}

private func segmentMask(_ prefix: (UInt32, UInt8)?, _ width: Int, _ lo: Int, _ hi: Int) -> [Bool] {
    let (buffer, typed) = prefix ?? (0, 0)
    guard lo <= hi, Int(typed) < width, buffer <= 9999 else { return allDigitsDisabled }
    let remaining = width - Int(typed) - 1
    let scale = [1, 10, 100, 1000][remaining]
    return (0...9).map { digit in
        let next = Int(buffer) * 10 + digit
        // A leading digit too large to extend is committed immediately.
        if remaining == 0 || next * 10 > hi { return !(lo...hi).contains(next) }
        return next * scale > hi || next * scale + scale - 1 < lo
    }
}
#endif

import Foundation
import Rune

// Explicit state machine and pure segment-editing math for `TimeField` and `DateTimeField`
// (`crates/rune-headless/src/date_time/machine.rs`).

/// Editable segments of a `TimeField`.
public enum TimeSegment: Sendable, Hashable {
    case hour
    case minute
    case second
    case period

    public var keySuffix: String {
        switch self {
        case .hour: return "hour"
        case .minute: return "minute"
        case .second: return "second"
        case .period: return "period"
        }
    }

    public var label: String {
        switch self {
        case .hour: return "Hour"
        case .minute: return "Minute"
        case .second: return "Second"
        case .period: return "AM/PM"
        }
    }
}

/// Editable date segments of a `DateTimeField` / `DateField`.
public enum DateSegment: Sendable, Hashable {
    case year
    case month
    case day

    public var keySuffix: String {
        switch self {
        case .year: return "year"
        case .month: return "month"
        case .day: return "day"
        }
    }

    public var label: String {
        switch self {
        case .year: return "Year"
        case .month: return "Month"
        case .day: return "Day"
        }
    }
}

/// Combined segment identifier for `DateTimeField`.
public enum DateTimeSegment: Sendable, Hashable {
    case date(DateSegment)
    case time(TimeSegment)

    public var keySuffix: String {
        switch self {
        case .date(let d): return d.keySuffix
        case .time(let t): return t.keySuffix
        }
    }

    public var label: String {
        switch self {
        case .date(let d): return d.label
        case .time(let t): return t.label
        }
    }
}

/// Focus and multi-digit typing state for a segmented control.
///
/// Only `typing` carries a digit buffer, so leaving or stepping a segment cannot leave stale
/// partial digits behind.
public enum SegmentEditPhase<Seg: Hashable & Sendable>: Sendable, Hashable {
    /// No segment has keyboard focus.
    case idle
    /// `segment` is focused and ready for a fresh digit sequence or step.
    case focused(segment: Seg)
    /// `segment` is mid-way through a multi-digit entry.
    case typing(segment: Seg, buffer: UInt32, digits: UInt8)

    public var activeSegment: Seg? {
        switch self {
        case .idle: return nil
        case .focused(let segment), .typing(let segment, _, _): return segment
        }
    }

    public var isFocused: Bool {
        if case .idle = self { return false }
        return true
    }

    public func typingFor(_ target: Seg) -> (UInt32, UInt8)? {
        if case .typing(let segment, let buffer, let digits) = self, segment == target {
            return (buffer, digits)
        }
        return nil
    }
}

/// Input events for `stepEdit`.
public enum SegmentEditEvent<Seg: Hashable & Sendable>: Sendable, Equatable {
    /// Focus arrived on `segment`.
    case segmentFocused(Seg)
    /// Focus left `segment` (moving to another segment or outside the field).
    case segmentBlurred(Seg)
    /// Focus left the entire field (including window deactivation).
    case fieldBlurred
    /// A non-typing edit (step, clear, programmatic set) settled any in-progress digit buffer.
    case settled(Seg)
    /// An ASCII digit (`0...9`) was typed into `segment` with `maxDigits` and range `[min, max]`.
    case digit(segment: Seg, digit: UInt32, maxDigits: UInt8, min: UInt32, max: UInt32, zeroToMax: Bool)
}

/// Effects returned by `stepEdit`.
public enum SegmentEditEffect<Seg: Hashable & Sendable>: Sendable, Equatable {
    /// Apply `value` to `segment`, and optionally advance focus to the next segment.
    case applyDigit(segment: Seg, value: UInt32, advance: Bool)
    /// The field lost focus and should commit/normalize any out-of-range or partial draft.
    case commitField
}

@inline(__always)
private func satMul(_ a: UInt32, _ b: UInt32) -> UInt32 {
    let (r, o) = a.multipliedReportingOverflow(by: b)
    return o ? UInt32.max : r
}

@inline(__always)
private func satAdd(_ a: UInt32, _ b: UInt32) -> UInt32 {
    let (r, o) = a.addingReportingOverflow(b)
    return o ? UInt32.max : r
}

/// Transitions `phase` on `event` and returns effects without performing side effects
/// (`machine::step`).
internal typealias EditPhase<Seg: Hashable & Sendable> = SegmentEditPhase<Seg>
internal typealias EditEvent<Seg: Hashable & Sendable> = SegmentEditEvent<Seg>
internal typealias EditEffect<Seg: Hashable & Sendable> = SegmentEditEffect<Seg>

@discardableResult
internal func stepEdit<Seg>(_ phase: inout EditPhase<Seg>, _ event: EditEvent<Seg>) -> Effects<EditEffect<Seg>> {
    stepSegmentPhase(&phase, event)
}

/// Advances one field's keyboard-entry phase and reports model effects.
@discardableResult
public func stepSegmentPhase<Seg>(
    _ phase: inout SegmentEditPhase<Seg>, _ event: SegmentEditEvent<Seg>
) -> Effects<SegmentEditEffect<Seg>> {
    switch event {
    case .segmentFocused(let seg):
        phase = .focused(segment: seg)
        return .none
    case .segmentBlurred(let seg):
        if phase.activeSegment == seg {
            phase = .idle
        }
        return .none
    case .fieldBlurred:
        phase = .idle
        return .one(.commitField)
    case .settled(let seg):
        phase = .focused(segment: seg)
        return .none
    case .digit(let segment, let digit, let maxDigits, let min, let max, let zeroToMax):
        var prevBuf: UInt32 = 0
        var prevDigits: UInt8 = 0
        if case .typing(let s, let buffer, let digits) = phase, s == segment {
            prevBuf = buffer
            prevDigits = digits
        }
        let nextBuf = satAdd(satMul(prevBuf, 10), digit)
        let nextDigits = prevDigits == UInt8.max ? UInt8.max : prevDigits + 1
        // Finish immediately once `maxDigits` have been entered, or when no further digit
        // could keep `nextBuf * 10` within `max` (e.g. typing `3` in a 0...23 hour slot).
        let canContinue = nextDigits < maxDigits && satMul(nextBuf, 10) <= max
        if canContinue {
            phase = .typing(segment: segment, buffer: nextBuf, digits: nextDigits)
            if nextBuf >= min {
                return .one(.applyDigit(segment: segment, value: Swift.min(Swift.max(nextBuf, min), max), advance: false))
            }
            return .none
        }
        phase = .focused(segment: segment)
        let resolved: UInt32
        if nextBuf == 0 && zeroToMax && min > 0 {
            resolved = max
        } else {
            resolved = Swift.min(Swift.max(nextBuf, min), max)
        }
        return .one(.applyDigit(segment: segment, value: resolved, advance: true))
    }
}

/// Ordered visible segments for a `TimeField`.
public func timeSegments(_ cycle: HourCycle, showSeconds: Bool) -> [TimeSegment] {
    var out: [TimeSegment] = [.hour, .minute]
    out.reserveCapacity(4)
    if showSeconds {
        out.append(.second)
    }
    if cycle == .h12 {
        out.append(.period)
    }
    return out
}

/// Ordered date segments for a `DateOrder`.
public func dateSegments(_ order: DateOrder) -> [DateSegment] {
    switch order {
    case .ymd: return [.year, .month, .day]
    case .mdy: return [.month, .day, .year]
    case .dmy: return [.day, .month, .year]
    }
}

/// Ordered combined segments for a `DateTimeField`.
public func dateTimeSegments(_ order: DateOrder, _ cycle: HourCycle, showSeconds: Bool) -> [DateTimeSegment] {
    var out: [DateTimeSegment] = []
    out.reserveCapacity(7)
    for d in dateSegments(order) {
        out.append(.date(d))
    }
    for t in timeSegments(cycle, showSeconds: showSeconds) {
        out.append(.time(t))
    }
    return out
}

/// Adjacent segment in `segments` when moving by `offset` (`-1` or `+1`), stopping at ends.
internal func segmentNeighbor<Seg: Equatable>(_ segments: [Seg], _ current: Seg, _ offset: Int) -> Seg? {
    guard let idx = segments.firstIndex(of: current) else { return nil }
    let next = idx + offset
    if next < 0 || next >= segments.count {
        return nil
    }
    return segments[next]
}

@inline(__always)
private func remEuclid(_ a: Int32, _ b: Int32) -> Int32 {
    let r = a % b
    return r < 0 ? r + abs(b) : r
}

/// Steps an integer segment `cur` within `min...max` by `delta` multiples of `step`.
///
/// When `wrap` is true, stepping past `max` wraps to `min` (and vice versa). When `wrap` is
/// false, the result clamps to `min...max`.
internal func stepSegment(_ cur: Int32, _ delta: Int32, _ min: Int32, _ max: Int32, _ stepIn: Int32, _ wrap: Bool) -> Int32 {
    if min >= max {
        return min
    }
    let step = Swift.max(stepIn, 1)
    let span = max - min + 1
    if step == 1 {
        let raw = cur + delta
        if wrap {
            return min + remEuclid(raw - min, span)
        }
        return Swift.min(Swift.max(raw, min), max)
    }
    // Align stepping to multiples of `step` anchored at `min`.
    let offset = cur - min
    let next: Int32
    if delta > 0 {
        let snappedUp = ((offset / step) + 1) * step
        next = snappedUp + (delta - 1) * step
    } else if delta < 0 {
        let snappedDown = offset % step == 0 ? offset - step : (offset / step) * step
        next = snappedDown + (delta + 1) * step
    } else {
        next = offset
    }
    if wrap {
        let maxAligned = ((span - 1) / step) * step
        let gridSpan = maxAligned + step
        return min + Swift.min(remEuclid(next, gridSpan), max - min)
    }
    return Swift.min(Swift.max(min + next, min), max)
}

/// Sanitized configuration shared by `TimeField` handlers.
internal struct TimeSpec: Sendable, Equatable {
    var cycle: HourCycle
    var showSeconds: Bool
    var minuteStep: UInt8
    var secondStep: UInt8
    var min: TimeValue?
    var max: TimeValue?
    var allowEmpty: Bool

    static func normalized(
        _ cycle: HourCycle,
        showSeconds: Bool,
        minuteStep: UInt8,
        secondStep: UInt8,
        min: TimeValue?,
        max: TimeValue?,
        allowEmpty: Bool
    ) -> TimeSpec {
        var lo = min
        var hi = max
        if let a = min, let b = max, a > b {
            lo = a
            hi = a
        }
        return TimeSpec(
            cycle: cycle,
            showSeconds: showSeconds,
            minuteStep: Swift.min(Swift.max(minuteStep, 1), 59),
            secondStep: Swift.min(Swift.max(secondStep, 1), 59),
            min: lo,
            max: hi,
            allowEmpty: allowEmpty
        )
    }

    var isBounded: Bool { min != nil || max != nil }

    func inBounds(_ v: TimeValue) -> Bool {
        (min.map { v >= $0 } ?? true) && (max.map { v <= $0 } ?? true)
    }

    func clamp(_ v: TimeValue) -> TimeValue {
        var out = v
        if let lo = min, out < lo { out = lo }
        if let hi = max, out > hi { out = hi }
        return out
    }
}

/// Sanitized configuration shared by `DateTimeField` handlers.
internal struct DateTimeSpec: Sendable, Equatable {
    var order: DateOrder
    var time: TimeSpec
    var min: DateTimeValue?
    var max: DateTimeValue?
    var allowEmpty: Bool

    static func normalized(_ order: DateOrder, time: TimeSpec, min: DateTimeValue?, max: DateTimeValue?) -> DateTimeSpec {
        var lo = min
        var hi = max
        if let a = min, let b = max, a > b {
            lo = a
            hi = a
        }
        return DateTimeSpec(order: order, time: time, min: lo, max: hi, allowEmpty: time.allowEmpty)
    }

    var isBounded: Bool { min != nil || max != nil }

    func inBounds(_ v: DateTimeValue) -> Bool {
        (min.map { v >= $0 } ?? true) && (max.map { v <= $0 } ?? true)
    }

    func clamp(_ v: DateTimeValue) -> DateTimeValue {
        var out = v
        if let lo = min, out < lo { out = lo }
        if let hi = max, out > hi { out = hi }
        return out
    }
}

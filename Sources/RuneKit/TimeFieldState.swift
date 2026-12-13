import Foundation
import Rune

// State container and segment-editing operations for `TimeField`
// (`crates/rune-headless/src/date_time/time_state.rs`).

/// State for an editable `TimeField`: holds the validated `TimeValue` (`nil` when empty or
/// incomplete), partial segment drafts, and the active segment / digit-entry state machine
/// (`rune_kit::TimeFieldState`).
///
/// Stores hours in canonical 24-hour form so toggling between `.h24` and `.h12` preserves the
/// exact time.
public struct TimeFieldState: Sendable, Hashable {
    public let id: UInt64
    /// The last accepted valid `TimeValue` (`nil` when empty or incomplete).
    public private(set) var value: TimeValue?
    internal var hour: UInt8?
    internal var minute: UInt8?
    internal var second: UInt8?
    internal var pm: Bool?
    public internal(set) var phase: SegmentEditPhase<TimeSegment>
    private var outOfRange: Bool

    /// Creates state initialized to `value` (`nil` for an empty field).
    public init(_ value: TimeValue? = nil) {
        self.id = nextFieldId()
        self.value = nil
        self.hour = nil
        self.minute = nil
        self.second = nil
        self.pm = nil
        self.phase = .idle
        self.outOfRange = false
        setValue(value)
    }

    /// Creates an empty state (`value == nil`).
    public static func empty() -> TimeFieldState {
        TimeFieldState(nil)
    }

    /// Whether the accepted value is empty (`nil`).
    public var isEmpty: Bool { value == nil }

    /// Whether any segment inside this field currently has keyboard focus.
    public var isFocused: Bool { phase.isFocused }

    /// Whether the current edited time lies outside configured `min`/`max` bounds before commit.
    public var isInvalid: Bool { outOfRange }

    /// Programmatically sets the value, syncing all segments and clearing any out-of-range flag.
    public mutating func setValue(_ value: TimeValue?) {
        self.value = value
        if let t = value {
            hour = t.hour
            minute = t.minute
            second = t.second
            pm = t.isPm
        } else {
            hour = nil
            minute = nil
            second = nil
            pm = nil
        }
        outOfRange = false
        if let seg = phase.activeSegment {
            stepEdit(&phase, .settled(seg))
        }
    }

    internal var hourRaw: UInt8? { hour }
    internal var minuteRaw: UInt8? { minute }
    internal var secondRaw: UInt8? { second }
    internal var pmRaw: Bool? { pm }

    internal mutating func clearSlots() {
        value = nil
        hour = nil
        minute = nil
        second = nil
        pm = nil
        outOfRange = false
    }

    /// Assembles a complete `TimeValue` from the current segment slots if all required parts
    /// for `spec` are present.
    internal func assembled(_ spec: TimeSpec) -> TimeValue? {
        guard let h = hour, let m = minute else { return nil }
        let s: UInt8
        if spec.showSeconds {
            guard let sec = second else { return nil }
            s = sec
        } else {
            s = second ?? 0
        }
        if spec.cycle == .h12 && pm == nil {
            return nil
        }
        return TimeValue(h, m, s)
    }

    private mutating func syncSlots(from t: TimeValue) {
        hour = t.hour
        minute = t.minute
        second = t.second
        pm = t.isPm
    }

    /// Recomputes `value` and the out-of-range flag after a segment edit. Returns `.some(next)`
    /// if `value` changed.
    @discardableResult
    internal mutating func syncAfterEdit(_ spec: TimeSpec) -> TimeValue?? {
        if let t = assembled(spec) {
            if spec.inBounds(t) {
                outOfRange = false
                let changed = value != t
                value = t
                return changed ? .some(t) : nil
            }
            outOfRange = true
            return nil
        }
        outOfRange = !spec.allowEmpty && value != nil
        if spec.allowEmpty && value != nil {
            value = nil
            return .some(nil)
        }
        return nil
    }

    /// Commits any pending draft on Enter or blur, clamping out-of-range times to `[min, max]`
    /// and restoring the last accepted value when `!allowEmpty`.
    internal mutating func commit(_ spec: TimeSpec) -> (changed: TimeValue??, committed: TimeValue?) {
        if let seg = phase.activeSegment {
            stepEdit(&phase, .settled(seg))
        }
        let next: TimeValue?
        if let t = assembled(spec) {
            next = spec.clamp(t)
        } else if spec.allowEmpty {
            next = nil
        } else {
            next = value.map { spec.clamp($0) }
        }
        let changed: TimeValue?? = value != next ? .some(next) : nil
        if let t = next {
            syncSlots(from: t)
        } else if !spec.allowEmpty {
            clearSlots()
        }
        value = next
        outOfRange = false
        return (changed, next)
    }

    /// Applies a single segment numeric value produced by digit typing or assistive `SetValue`.
    internal mutating func applySegmentNumber(_ seg: TimeSegment, _ val: UInt32, _ cycle: HourCycle) {
        switch seg {
        case .hour:
            switch cycle {
            case .h24:
                let h = UInt8(Swift.min(val, 23))
                hour = h
                pm = h >= 12
            case .h12:
                let h12 = UInt8(Swift.min(Swift.max(val, 1), 12))
                let isPm = pm ?? false
                let h24: UInt8
                switch (h12, isPm) {
                case (12, false): h24 = 0
                case (12, true): h24 = 12
                case (let h, false): h24 = h
                case (let h, true): h24 = h + 12
                }
                hour = h24
                pm = isPm
            }
        case .minute:
            minute = UInt8(Swift.min(val, 59))
        case .second:
            second = UInt8(Swift.min(val, 59))
        case .period:
            setPeriod(val != 0)
        }
    }

    /// Sets AM (`false`) or PM (`true`), shifting `hour` by ±12 if present.
    internal mutating func setPeriod(_ isPm: Bool) {
        if let h = hour {
            switch (h >= 12, isPm) {
            case (false, true): hour = h + 12
            case (true, false): hour = h - 12
            default: break
            }
        }
        pm = isPm
    }

    /// Clears a single segment (`Backspace`/`Delete`).
    internal mutating func clearSegment(_ seg: TimeSegment, allowEmpty: Bool, _ cycle: HourCycle) {
        switch seg {
        case .hour:
            if allowEmpty {
                hour = nil
            } else {
                applySegmentNumber(.hour, cycle == .h12 ? 12 : 0, cycle)
            }
        case .minute:
            minute = allowEmpty ? nil : 0
        case .second:
            second = allowEmpty ? nil : 0
        case .period:
            if allowEmpty {
                pm = nil
            } else {
                setPeriod(false)
            }
        }
    }

    /// Steps `seg` by `delta` (`±1` for Up/Down, `±10` for PageUp/PageDown).
    internal mutating func stepTimeSegment(_ seg: TimeSegment, _ delta: Int32, _ spec: TimeSpec, clampBounds: Bool) {
        let wrap = !clampBounds
        switch seg {
        case .hour:
            let effDelta: Int32 = delta == 10 ? 3 : (delta == -10 ? -3 : delta)
            if spec.cycle == .h24 || clampBounds {
                let next: UInt8
                if let h = hour {
                    next = UInt8(stepSegment(Int32(h), effDelta, 0, 23, 1, wrap))
                } else {
                    next = timeFieldDefaultEmptyHour(effDelta, spec)
                }
                hour = next
                pm = next >= 12
            } else {
                let isPm = pm ?? false
                let next12: UInt8
                if let h = hour {
                    let (h12, _) = (TimeValue(h, 0, 0) ?? .midnight).hour12
                    next12 = UInt8(stepSegment(Int32(h12), effDelta, 1, 12, 1, true))
                } else {
                    next12 = effDelta >= 0 ? 12 : 11
                }
                pm = isPm
                applySegmentNumber(.hour, UInt32(next12), .h12)
            }
        case .minute:
            let stepSz = Int32(spec.minuteStep)
            let (d, sz): (Int32, Int32) = delta == 10 ? (1, Swift.max(stepSz, 10)) : (delta == -10 ? (-1, Swift.max(stepSz, 10)) : (delta, stepSz))
            if let m = minute {
                minute = UInt8(stepSegment(Int32(m), d, 0, 59, sz, wrap))
            } else {
                minute = timeFieldDefaultEmptyUnit(d, spec.min?.minute, spec.max?.minute, sz)
            }
        case .second:
            let stepSz = Int32(spec.secondStep)
            let (d, sz): (Int32, Int32) = delta == 10 ? (1, Swift.max(stepSz, 10)) : (delta == -10 ? (-1, Swift.max(stepSz, 10)) : (delta, stepSz))
            if let s = second {
                second = UInt8(stepSegment(Int32(s), d, 0, 59, sz, wrap))
            } else {
                second = timeFieldDefaultEmptyUnit(d, spec.min?.second, spec.max?.second, sz)
            }
        case .period:
            let nextPm: Bool
            if let p = pm {
                nextPm = !p
            } else {
                nextPm = delta < 0
            }
            setPeriod(nextPm)
        }
    }

    /// Jumps `seg` to its minimum (`toMax == false`, Home) or maximum (`toMax == true`, End).
    internal mutating func stepLimitSegment(_ seg: TimeSegment, toMax: Bool, _ cycle: HourCycle) {
        switch seg {
        case .hour:
            switch cycle {
            case .h24: applySegmentNumber(.hour, toMax ? 23 : 0, cycle)
            case .h12: applySegmentNumber(.hour, toMax ? 12 : 1, cycle)
            }
        case .minute: minute = toMax ? 59 : 0
        case .second: second = toMax ? 59 : 0
        case .period: setPeriod(toMax)
        }
    }

    /// Formats the visible text and placeholder flag for `seg`, reflecting any in-progress digit
    /// buffer `typing`.
    internal func formatSegment(
        _ seg: TimeSegment, _ cycle: HourCycle, typing: (UInt32, UInt8)?, labels: DateLabels? = nil
    ) -> FormattedSegment {
        func numeric(_ v: UInt32, _ lo: Double, _ hi: Double) -> FormattedSegment {
            let disp = timeFieldPad2(v)
            return FormattedSegment(display: disp, placeholder: false, range: SegmentRange(Double(v), lo, hi, 1.0), a11yValue: disp)
        }
        func empty(_ lo: Double, _ hi: Double) -> FormattedSegment {
            FormattedSegment(display: labels?.timePlaceholderText ?? "--", placeholder: true,
                             range: SegmentRange(lo, lo, hi, 1.0), a11yValue: labels?.emptyValue ?? "empty")
        }
        switch seg {
        case .hour:
            let (lo, hi): (Double, Double) = cycle == .h24 ? (0.0, 23.0) : (1.0, 12.0)
            if let (buf, _) = typing {
                return numeric(buf, lo, hi)
            }
            guard let h = hour else { return empty(lo, hi) }
            let num: UInt8 = cycle == .h24 ? h : (TimeValue(h, 0, 0) ?? .midnight).hour12.0
            return numeric(UInt32(num), lo, hi)
        case .minute:
            if let (buf, _) = typing {
                return numeric(buf, 0.0, 59.0)
            }
            guard let m = minute else { return empty(0.0, 59.0) }
            return numeric(UInt32(m), 0.0, 59.0)
        case .second:
            if let (buf, _) = typing {
                return numeric(buf, 0.0, 59.0)
            }
            guard let s = second else { return empty(0.0, 59.0) }
            return numeric(UInt32(s), 0.0, 59.0)
        case .period:
            let period = pm.map { $0 ? (labels?.pmLabel ?? "PM") : (labels?.amLabel ?? "AM") }
            return FormattedSegment(display: period ?? labels?.timePlaceholderText ?? "--",
                                    placeholder: period == nil, range: nil,
                                    a11yValue: period ?? labels?.emptyValue ?? "empty")
        }
    }

    /// Clamps the assembled time into `spec` bounds (when bounded) and syncs the slots.
    internal mutating func clampSlotsToBounds(_ spec: TimeSpec) {
        if spec.isBounded, let t = assembled(spec) {
            syncSlots(from: spec.clamp(t))
        }
    }

    internal mutating func applyStepAndClamp(_ seg: TimeSegment, _ delta: Int32, _ spec: TimeSpec) -> (changed: TimeValue??, committed: TimeValue?) {
        stepEdit(&phase, .settled(seg))
        stepTimeSegment(seg, delta, spec, clampBounds: spec.isBounded)
        clampSlotsToBounds(spec)
        let changed = syncAfterEdit(spec)
        return (changed, value)
    }

    internal mutating func applyLimitAndClamp(_ seg: TimeSegment, toMax: Bool, _ spec: TimeSpec) -> (changed: TimeValue??, committed: TimeValue?) {
        stepEdit(&phase, .settled(seg))
        stepLimitSegment(seg, toMax: toMax, spec.cycle)
        clampSlotsToBounds(spec)
        let changed = syncAfterEdit(spec)
        return (changed, value)
    }

    internal mutating func applyA11ySet(_ seg: TimeSegment, _ target: Double, _ spec: TimeSpec) -> (changed: TimeValue??, committed: TimeValue?)? {
        guard target.isFinite else { return nil }
        stepEdit(&phase, .settled(seg))
        let rounded = UInt32(Swift.min(Swift.max(target.rounded(), 0.0), Double(UInt32.max)))
        applySegmentNumber(seg, rounded, spec.cycle)
        clampSlotsToBounds(spec)
        let changed = syncAfterEdit(spec)
        return (changed, value)
    }
}

private func timeFieldDefaultEmptyHour(_ delta: Int32, _ spec: TimeSpec) -> UInt8 {
    if delta >= 0 {
        return spec.min?.hour ?? 0
    }
    return spec.max?.hour ?? 23
}

private func timeFieldDefaultEmptyUnit(_ delta: Int32, _ minV: UInt8?, _ maxV: UInt8?, _ stepSz: Int32) -> UInt8 {
    if delta >= 0 {
        return minV ?? 0
    }
    return maxV ?? UInt8((59 / stepSz) * stepSz)
}

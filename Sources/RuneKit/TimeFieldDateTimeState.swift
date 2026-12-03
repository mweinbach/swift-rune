import Foundation
import Rune

// State container and segment-editing operations for `DateTimeField`
// (`crates/rune-kit/src/controls/time_field/dt_state.rs`, upstream 0e48b55fc + 0f417b4a3).

/// Default reference year used when stepping an empty year segment with `Up`/`Down`.
internal let dateTimeDefaultStepYear: Int32 = 2026

/// State for an editable `DateTimeField`: holds the validated `DateTimeValue` (`nil` when
/// empty or incomplete), date segment drafts, an embedded `TimeFieldState`, and the active
/// segment / digit-entry state machine (`rune_kit::DateTimeFieldState`).
public struct DateTimeFieldState: Sendable, Hashable {
    internal let id: UInt64
    /// The last accepted valid `DateTimeValue` (`nil` when empty or incomplete).
    public private(set) var value: DateTimeValue?
    internal var year: Int32?
    internal var month: UInt8?
    internal var day: UInt8?
    internal var timeField: TimeFieldState
    internal var phase: EditPhase<DateTimeSegment>
    internal var popover: DatePopoverPhase
    private var outOfRange: Bool

    /// Creates state initialized to `value` (`nil` for an empty field).
    public init(_ value: DateTimeValue? = nil) {
        self.id = nextFieldId()
        self.value = nil
        self.year = nil
        self.month = nil
        self.day = nil
        self.timeField = TimeFieldState.empty()
        self.phase = .idle
        self.popover = .closed
        self.outOfRange = false
        setValue(value)
    }

    /// Creates an empty state (`value == nil`).
    public static func empty() -> DateTimeFieldState {
        DateTimeFieldState(nil)
    }

    /// The current complete `DateValue`, if year, month, and day are all filled.
    public var date: DateValue? {
        guard let y = year, let m = month, let d = day else { return nil }
        return DateValue(y, m, d)
    }

    /// The current complete `TimeValue`, if all required time segments are filled.
    public var time: TimeValue? {
        if let v = timeField.value { return v }
        guard let h = timeField.hourRaw, let m = timeField.minuteRaw else { return nil }
        return TimeValue(h, m, timeField.secondRaw ?? 0)
    }

    /// The embedded `TimeFieldState` managing the time segments (`time_state` / `time_state_mut`).
    public var timeState: TimeFieldState {
        get { timeField }
        set { timeField = newValue }
    }

    /// Whether the accepted value is empty (`nil`).
    public var isEmpty: Bool { value == nil }

    /// Whether any segment inside this field currently has keyboard focus.
    public var isFocused: Bool { phase.isFocused }

    /// Whether the current edited date-time lies outside configured `min`/`max` bounds before commit.
    public var isInvalid: Bool { outOfRange }

    /// Whether the built-in calendar popover (used by `DateTimeField.buildWithPicker`) is open.
    public var isPickerOpen: Bool { popover.isOpen }

    /// Current phase of the built-in calendar popover.
    public var popoverPhase: DatePopoverPhase { popover }

    /// The open calendar popover's `DatePickerState`, if open (`picker` / `picker_mut`; writes
    /// are ignored while closed).
    public var picker: DatePickerState? {
        get { popover.picker }
        set { popover.picker = newValue }
    }

    /// Opens the built-in calendar popover anchored at the current date (or `fallback`), returning
    /// the initial focused date.
    @discardableResult
    public mutating func openPicker(_ fallback: DateValue?) -> DateValue {
        popover.open(date, today: fallback, min: nil, max: nil)
    }

    /// Closes the built-in calendar popover.
    public mutating func closePicker() {
        popover.close()
    }

    /// Programmatically sets the combined date-time value, syncing all segments.
    public mutating func setValue(_ value: DateTimeValue?) {
        self.value = value
        if let dt = value {
            year = dt.date.year
            month = dt.date.month
            day = dt.date.day
            timeField.setValue(dt.time)
        } else {
            year = nil
            month = nil
            day = nil
            timeField.setValue(nil)
        }
        outOfRange = false
        if popover.isOpen {
            popover.picker?.setSelected(value?.date)
        }
        if let seg = phase.activeSegment {
            stepEdit(&phase, .settled(seg))
        }
    }

    /// Updates only the date portion (for example from a calendar popover pick), preserving the
    /// entered time and recomputing `value`.
    public mutating func setDate(_ date: DateValue?) {
        if let d = date {
            year = d.year
            month = d.month
            day = d.day
        } else {
            year = nil
            month = nil
            day = nil
        }
        if let d = self.date, let t = time {
            value = DateTimeValue(d, t)
        } else {
            value = nil
        }
        outOfRange = false
        if popover.isOpen {
            popover.picker?.setSelected(date)
        }
    }

    /// Updates only the time portion, preserving the entered date and recomputing `value`.
    public mutating func setTime(_ t: TimeValue?) {
        timeField.setValue(t)
        if let d = date, let t {
            value = DateTimeValue(d, t)
        } else {
            value = nil
        }
        outOfRange = false
    }

    internal func maxDayForCurrent() -> UInt8 {
        let y = year ?? dateTimeDefaultStepYear
        let m = month ?? 1
        return Swift.max(DateValue.daysInMonth(y, m), 28)
    }

    private mutating func clampDayToMonth() {
        if let y = year, let m = month, let d = day {
            let maxD = DateValue.daysInMonth(y, m)
            if d > maxD {
                day = maxD
            }
        }
    }

    internal func assembled(_ spec: DateTimeSpec) -> DateTimeValue? {
        guard let y = year, let m = month, let dd = day, let d = DateValue(y, m, dd) else { return nil }
        guard let t = timeField.assembled(spec.time) else { return nil }
        return DateTimeValue(d, t)
    }

    internal mutating func syncSlots(from dt: DateTimeValue) {
        year = dt.date.year
        month = dt.date.month
        day = dt.date.day
        timeField.setValue(dt.time)
    }

    @discardableResult
    internal mutating func syncAfterEdit(_ spec: DateTimeSpec) -> DateTimeValue?? {
        if let t = timeField.assembled(spec.time) {
            timeField.setValue(t)
        }
        if let dt = assembled(spec) {
            if spec.inBounds(dt) {
                outOfRange = false
                let changed = value != dt
                value = dt
                return changed ? .some(dt) : nil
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

    internal mutating func commit(_ spec: DateTimeSpec) -> (changed: DateTimeValue??, committed: DateTimeValue?) {
        if let seg = phase.activeSegment {
            stepEdit(&phase, .settled(seg))
        }
        let next: DateTimeValue?
        if let dt = assembled(spec) {
            next = spec.clamp(dt)
        } else if spec.allowEmpty {
            next = nil
        } else {
            next = value.map { spec.clamp($0) }
        }
        let changed: DateTimeValue?? = value != next ? .some(next) : nil
        if let dt = next {
            syncSlots(from: dt)
        } else if !spec.allowEmpty {
            year = nil
            month = nil
            day = nil
            timeField.clearSlots()
        }
        value = next
        outOfRange = false
        return (changed, next)
    }

    internal mutating func applySegmentNumber(_ seg: DateTimeSegment, _ val: UInt32, _ spec: DateTimeSpec) {
        switch seg {
        case .date(.year):
            year = clampYear(Int32(truncatingIfNeeded: val))
            clampDayToMonth()
        case .date(.month):
            month = UInt8(Swift.min(Swift.max(val, 1), 12))
            clampDayToMonth()
        case .date(.day):
            let maxD = UInt32(maxDayForCurrent())
            day = UInt8(Swift.min(Swift.max(val, 1), maxD))
        case .time(let tseg):
            timeField.applySegmentNumber(tseg, val, spec.time.cycle)
        }
    }

    internal mutating func clearSegment(_ seg: DateTimeSegment, _ spec: DateTimeSpec) {
        switch seg {
        case .date(.year):
            year = spec.allowEmpty ? nil : dateTimeDefaultStepYear
            clampDayToMonth()
        case .date(.month):
            month = spec.allowEmpty ? nil : 1
            clampDayToMonth()
        case .date(.day):
            day = spec.allowEmpty ? nil : 1
        case .time(let tseg):
            timeField.clearSegment(tseg, allowEmpty: spec.allowEmpty, spec.time.cycle)
        }
    }

    private mutating func clampSlotsToBounds(_ spec: DateTimeSpec) {
        if spec.isBounded, let dt = assembled(spec) {
            syncSlots(from: spec.clamp(dt))
        }
    }

    internal mutating func applyStepAndClamp(_ seg: DateTimeSegment, _ delta: Int32, _ spec: DateTimeSpec) -> (changed: DateTimeValue??, committed: DateTimeValue?) {
        stepEdit(&phase, .settled(seg))
        let wrap = !spec.isBounded
        switch seg {
        case .date(.year):
            let base = year ?? (spec.min?.date.year ?? dateTimeDefaultStepYear)
            year = stepSegment(base, delta, dateValueMinYear, dateValueMaxYear, 1, false)
            clampDayToMonth()
        case .date(.month):
            let eff: Int32 = delta == 10 ? 3 : (delta == -10 ? -3 : delta)
            if let m = month {
                month = UInt8(stepSegment(Int32(m), eff, 1, 12, 1, wrap))
            } else {
                month = eff >= 0 ? (spec.min?.date.month ?? 1) : (spec.max?.date.month ?? 12)
            }
            clampDayToMonth()
        case .date(.day):
            let maxD = Int32(maxDayForCurrent())
            let eff: Int32 = delta == 10 ? 7 : (delta == -10 ? -7 : delta)
            if let d = day {
                day = UInt8(stepSegment(Int32(d), eff, 1, maxD, 1, wrap))
            } else {
                day = eff >= 0 ? (spec.min?.date.day ?? 1) : (spec.max?.date.day ?? UInt8(maxD))
            }
        case .time(let tseg):
            timeField.stepTimeSegment(tseg, delta, spec.time, clampBounds: spec.isBounded)
        }
        clampSlotsToBounds(spec)
        let changed = syncAfterEdit(spec)
        return (changed, value)
    }

    internal mutating func applyLimitAndClamp(_ seg: DateTimeSegment, toMax: Bool, _ spec: DateTimeSpec) -> (changed: DateTimeValue??, committed: DateTimeValue?) {
        stepEdit(&phase, .settled(seg))
        switch seg {
        case .date(.year):
            year = toMax ? (spec.max?.date.year ?? dateValueMaxYear) : (spec.min?.date.year ?? dateValueMinYear)
            clampDayToMonth()
        case .date(.month):
            month = toMax ? 12 : 1
            clampDayToMonth()
        case .date(.day):
            day = toMax ? maxDayForCurrent() : 1
        case .time(let tseg):
            timeField.stepLimitSegment(tseg, toMax: toMax, spec.time.cycle)
        }
        clampSlotsToBounds(spec)
        let changed = syncAfterEdit(spec)
        return (changed, value)
    }

    internal mutating func applyA11ySet(_ seg: DateTimeSegment, _ target: Double, _ spec: DateTimeSpec) -> (changed: DateTimeValue??, committed: DateTimeValue?)? {
        guard target.isFinite else { return nil }
        stepEdit(&phase, .settled(seg))
        let rounded = UInt32(Swift.min(Swift.max(target.rounded(), 0.0), Double(UInt32.max)))
        applySegmentNumber(seg, rounded, spec)
        clampSlotsToBounds(spec)
        let changed = syncAfterEdit(spec)
        return (changed, value)
    }

    internal func formatSegment(_ seg: DateTimeSegment, _ spec: DateTimeSpec) -> FormattedSegment {
        let typing = phase.typingFor(seg)
        switch seg {
        case .date(.year):
            let lo = Double(dateValueMinYear)
            let hi = Double(dateValueMaxYear)
            if let (buf, _) = typing {
                let disp = timeFieldPad4(buf)
                return FormattedSegment(display: disp, placeholder: false, range: SegmentRange(Double(buf), lo, hi, 1.0), a11yValue: disp)
            }
            guard let y = year else {
                return FormattedSegment(display: "----", placeholder: true, range: SegmentRange(Double(dateTimeDefaultStepYear), lo, hi, 1.0), a11yValue: "empty")
            }
            let disp = timeFieldPad4(y)
            return FormattedSegment(display: disp, placeholder: false, range: SegmentRange(Double(y), lo, hi, 1.0), a11yValue: disp)
        case .date(.month):
            if let (buf, _) = typing {
                let disp = timeFieldPad2(buf)
                return FormattedSegment(display: disp, placeholder: false, range: SegmentRange(Double(buf), 1.0, 12.0, 1.0), a11yValue: disp)
            }
            guard let m = month else {
                return FormattedSegment(display: "--", placeholder: true, range: SegmentRange(1.0, 1.0, 12.0, 1.0), a11yValue: "empty")
            }
            let disp = timeFieldPad2(m)
            return FormattedSegment(display: disp, placeholder: false, range: SegmentRange(Double(m), 1.0, 12.0, 1.0), a11yValue: disp)
        case .date(.day):
            let maxD = Double(maxDayForCurrent())
            if let (buf, _) = typing {
                let disp = timeFieldPad2(buf)
                return FormattedSegment(display: disp, placeholder: false, range: SegmentRange(Double(buf), 1.0, maxD, 1.0), a11yValue: disp)
            }
            guard let d = day else {
                return FormattedSegment(display: "--", placeholder: true, range: SegmentRange(1.0, 1.0, maxD, 1.0), a11yValue: "empty")
            }
            let disp = timeFieldPad2(d)
            return FormattedSegment(display: disp, placeholder: false, range: SegmentRange(Double(d), 1.0, maxD, 1.0), a11yValue: disp)
        case .time(let tseg):
            return timeField.formatSegment(tseg, spec.time.cycle, typing: typing)
        }
    }
}

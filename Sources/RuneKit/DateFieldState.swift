import Foundation
import Rune

// State container and segment-editing operations for `DateField`
// (`crates/rune-kit/src/controls/date_picker/field_state.rs`, upstream 0f417b4a3).

/// Default reference year used when stepping an empty year segment with `Up`/`Down`.
private let dateFieldDefaultStepYear: Int32 = 2026

/// Sanitized configuration shared by `DateField` handlers.
internal struct DateSpec {
    var order: DateOrder
    var constraints: DateConstraints
    var allowEmpty: Bool
}

/// State for an editable `DateField`: holds the validated `DateValue` (`nil` when empty or
/// incomplete), partial segment drafts, the active segment / digit-entry state machine, and the
/// calendar popover phase (`rune_kit::DateFieldState`).
public struct DateFieldState: Sendable, Hashable {
    internal let id: UInt64
    /// The last accepted valid `DateValue` (`nil` when empty or incomplete).
    public private(set) var value: DateValue?
    internal var year: Int32?
    internal var month: UInt8?
    internal var day: UInt8?
    internal var phase: EditPhase<DateSegment>
    internal var popover: DatePopoverPhase
    private var outOfRange: Bool

    /// Creates state initialized to `value` (`nil` for an empty field).
    public init(_ value: DateValue? = nil) {
        self.id = nextFieldId()
        self.value = nil
        self.year = nil
        self.month = nil
        self.day = nil
        self.phase = .idle
        self.popover = .closed
        self.outOfRange = false
        setValue(value)
    }

    /// Creates an empty state (`value == nil`).
    public static func empty() -> DateFieldState {
        DateFieldState(nil)
    }

    /// Whether the accepted value is empty (`nil`).
    public var isEmpty: Bool { value == nil }

    /// Whether any segment inside this field currently has keyboard focus.
    public var isFocused: Bool { phase.isFocused }

    /// Whether the current edited date lies outside configured bounds or is disabled.
    public var isInvalid: Bool { outOfRange }

    /// Whether the calendar popover is currently open.
    public var isPickerOpen: Bool { popover.isOpen }

    /// Current calendar popover phase.
    public var popoverPhase: DatePopoverPhase { popover }

    /// The open popover's `DatePickerState`, if open (`picker` / `picker_mut`; writes are ignored
    /// while closed).
    public var picker: DatePickerState? {
        get { popover.picker }
        set { popover.picker = newValue }
    }

    /// Opens the calendar popover anchored at the current value (or `fallback` / default date),
    /// returning the initial focused date.
    @discardableResult
    public mutating func openPicker(_ fallback: DateValue?) -> DateValue {
        popover.open(value, today: fallback, min: nil, max: nil)
    }

    /// Closes the calendar popover.
    public mutating func closePicker() {
        popover.close()
    }

    /// Programmatically sets the date value, syncing all segments and any open picker.
    public mutating func setValue(_ value: DateValue?) {
        self.value = value
        if let d = value {
            year = d.year
            month = d.month
            day = d.day
        } else {
            year = nil
            month = nil
            day = nil
        }
        outOfRange = false
        if popover.isOpen {
            popover.picker?.setSelected(value)
        }
        if let seg = phase.activeSegment {
            stepEdit(&phase, .settled(seg))
        }
    }

    internal func maxDayForCurrent() -> UInt8 {
        let y = year ?? dateFieldDefaultStepYear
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

    private func assembled() -> DateValue? {
        guard let y = year, let m = month, let d = day else { return nil }
        return DateValue(y, m, d)
    }

    private mutating func syncSlots(from d: DateValue) {
        year = d.year
        month = d.month
        day = d.day
    }

    private mutating func setPickerSelected(_ d: DateValue?) {
        if popover.isOpen {
            popover.picker?.setSelected(d)
        }
    }

    @discardableResult
    internal mutating func syncAfterEdit(_ spec: DateSpec) -> DateValue?? {
        if let d = assembled() {
            if !spec.constraints.isDisabled(d) {
                outOfRange = false
                let changed = value != d
                value = d
                setPickerSelected(d)
                return changed ? .some(d) : nil
            }
            outOfRange = true
            return nil
        }
        outOfRange = !spec.allowEmpty && value != nil
        if spec.allowEmpty && value != nil {
            value = nil
            setPickerSelected(nil)
            return .some(nil)
        }
        return nil
    }

    internal mutating func commit(_ spec: DateSpec) -> (changed: DateValue??, committed: DateValue?) {
        if let seg = phase.activeSegment {
            stepEdit(&phase, .settled(seg))
        }
        let next: DateValue?
        if let d = assembled() {
            let clamped = spec.constraints.clamp(d)
            if spec.constraints.isDisabled(clamped) {
                syncSlots(from: clamped)
                outOfRange = true
                return (nil, value)
            }
            next = clamped
        } else if spec.allowEmpty {
            next = nil
        } else {
            next = value.map { spec.constraints.clamp($0) }
        }
        let changed: DateValue?? = value != next ? .some(next) : nil
        if let d = next {
            syncSlots(from: d)
        } else if !spec.allowEmpty {
            year = nil
            month = nil
            day = nil
        }
        value = next
        outOfRange = false
        setPickerSelected(next)
        return (changed, next)
    }

    internal mutating func applySegmentNumber(_ seg: DateSegment, _ val: UInt32) {
        switch seg {
        case .year:
            year = clampYear(Int32(truncatingIfNeeded: val))
            clampDayToMonth()
        case .month:
            month = UInt8(Swift.min(Swift.max(val, 1), 12))
            clampDayToMonth()
        case .day:
            let maxD = UInt32(maxDayForCurrent())
            day = UInt8(Swift.min(Swift.max(val, 1), maxD))
        }
    }

    internal mutating func clearSegment(_ seg: DateSegment, allowEmpty: Bool) {
        switch seg {
        case .year:
            year = allowEmpty ? nil : dateFieldDefaultStepYear
            clampDayToMonth()
        case .month:
            month = allowEmpty ? nil : 1
            clampDayToMonth()
        case .day:
            day = allowEmpty ? nil : 1
        }
    }

    private mutating func clampSlotsToBounds(_ spec: DateSpec) {
        if spec.constraints.isBounded, let d = assembled() {
            syncSlots(from: spec.constraints.clamp(d))
        }
    }

    internal mutating func applyStepAndClamp(_ seg: DateSegment, _ delta: Int32, _ spec: DateSpec) -> (changed: DateValue??, committed: DateValue?) {
        stepEdit(&phase, .settled(seg))
        let wrap = !spec.constraints.isBounded
        switch seg {
        case .year:
            let base = year ?? (spec.constraints.min?.year ?? dateFieldDefaultStepYear)
            year = stepSegment(base, delta, dateValueMinYear, dateValueMaxYear, 1, false)
            clampDayToMonth()
        case .month:
            let eff: Int32 = delta == 10 ? 3 : (delta == -10 ? -3 : delta)
            if let m = month {
                month = UInt8(stepSegment(Int32(m), eff, 1, 12, 1, wrap))
            } else {
                month = eff >= 0 ? (spec.constraints.min?.month ?? 1) : (spec.constraints.max?.month ?? 12)
            }
            clampDayToMonth()
        case .day:
            let maxD = Int32(maxDayForCurrent())
            let eff: Int32 = delta == 10 ? 7 : (delta == -10 ? -7 : delta)
            if let d = day {
                day = UInt8(stepSegment(Int32(d), eff, 1, maxD, 1, wrap))
            } else {
                day = eff >= 0 ? (spec.constraints.min?.day ?? 1) : (spec.constraints.max?.day ?? UInt8(maxD))
            }
        }
        clampSlotsToBounds(spec)
        let changed = syncAfterEdit(spec)
        return (changed, value)
    }

    internal mutating func applyLimitAndClamp(_ seg: DateSegment, toMax: Bool, _ spec: DateSpec) -> (changed: DateValue??, committed: DateValue?) {
        stepEdit(&phase, .settled(seg))
        switch seg {
        case .year:
            year = toMax ? (spec.constraints.max?.year ?? dateValueMaxYear) : (spec.constraints.min?.year ?? dateValueMinYear)
            clampDayToMonth()
        case .month:
            month = toMax ? 12 : 1
            clampDayToMonth()
        case .day:
            day = toMax ? maxDayForCurrent() : 1
        }
        clampSlotsToBounds(spec)
        let changed = syncAfterEdit(spec)
        return (changed, value)
    }

    internal mutating func applyA11ySet(_ seg: DateSegment, _ target: Double, _ spec: DateSpec) -> (changed: DateValue??, committed: DateValue?)? {
        guard target.isFinite else { return nil }
        stepEdit(&phase, .settled(seg))
        let rounded = UInt32(Swift.min(Swift.max(target.rounded(), 0.0), Double(UInt32.max)))
        applySegmentNumber(seg, rounded)
        clampSlotsToBounds(spec)
        let changed = syncAfterEdit(spec)
        return (changed, value)
    }

    internal func formatSegment(_ seg: DateSegment) -> FormattedSegment {
        let typing = phase.typingFor(seg)
        switch seg {
        case .year:
            let lo = Double(dateValueMinYear)
            let hi = Double(dateValueMaxYear)
            if let (buf, _) = typing {
                let disp = timeFieldPad4(buf)
                return FormattedSegment(display: disp, placeholder: false, range: SegmentRange(Double(buf), lo, hi, 1.0), a11yValue: disp)
            }
            guard let y = year else {
                return FormattedSegment(display: "----", placeholder: true, range: SegmentRange(Double(dateFieldDefaultStepYear), lo, hi, 1.0), a11yValue: "empty")
            }
            let disp = timeFieldPad4(y)
            return FormattedSegment(display: disp, placeholder: false, range: SegmentRange(Double(y), lo, hi, 1.0), a11yValue: disp)
        case .month:
            if let (buf, _) = typing {
                let disp = timeFieldPad2(buf)
                return FormattedSegment(display: disp, placeholder: false, range: SegmentRange(Double(buf), 1.0, 12.0, 1.0), a11yValue: disp)
            }
            guard let m = month else {
                return FormattedSegment(display: "--", placeholder: true, range: SegmentRange(1.0, 1.0, 12.0, 1.0), a11yValue: "empty")
            }
            let disp = timeFieldPad2(m)
            return FormattedSegment(display: disp, placeholder: false, range: SegmentRange(Double(m), 1.0, 12.0, 1.0), a11yValue: disp)
        case .day:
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
        }
    }
}

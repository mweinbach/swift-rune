import Foundation
import Rune

// Combined segmented local date and time field (`DateTimeField`), composing date segments with
// `TimeFieldState` in one field shell and exposing a trailing calendar trigger hook so a
// date-picker popover plugs straight in (`crates/rune-kit-core/src/controls/time_field/date_time.rs`).

/// Combined segmented local date and time field (`role="group"` containing `role="spinbutton"`
/// date and time parts), styled with `Kit.fieldMetrics()` (`rune_kit::DateTimeField`).
///
/// Combines calendar date segments (`YYYY-MM-DD`, `MM/DD/YYYY`, or `DD/MM/YYYY`) and time
/// segments (`HH:MM`, optional `:SS`, optional `AM/PM`) in one control with seamless
/// `Left`/`Right` and `Tab` navigation across the date-time boundary. Attach
/// `onDatePickerToggle(_:)` to show a trailing calendar popover trigger button, or call
/// `buildWithPicker(_:layer:)` for the built-in `DatePicker` popover.
public struct DateTimeField<State> {
    public var key: String?
    public var snapshot: DateTimeFieldState
    public var stateKeyPath: WritableKeyPath<State, DateTimeFieldState>? {
        didSet { customLens = nil }
    }
    private var customLens: Headless.Lens<DateTimeFieldState>?
    private var slots = SegmentSlots<State, DateTimeSegment>()
    public var order: DateOrder = .ymd
    private var cycleOverride: HourCycle?
    public var cycle: HourCycle {
        get { cycleOverride ?? .h24 }
        set { cycleOverride = newValue }
    }
    public var showsSeconds: Bool = false
    public var minuteStepValue: UInt8 = 1
    public var secondStepValue: UInt8 = 1
    public var minValue: DateTimeValue?
    public var maxValue: DateTimeValue?
    public var allowsEmpty: Bool = true
    public var leadingIconOverride: Bool?
    public var datePickerOpenValue: Bool = false
    public var datePickerControlsKey: String?
    public var onDatePickerToggleHandler: ((inout State, inout Tx) -> Void)?
    public var todayValue: DateValue?
    public var firstDayOfWeekValue: Weekday = .sunday
    public var isDateDisabledHandler: DisabledDateFn?
    public var placementValue: Placement = .bottomStart
    public var labelText: String?
    public private(set) var labelsRef: DateLabels?

    /// Localizes segment labels, placeholders and calendar controls.
    public func labels(_ strings: DateLabels) -> Self { with { $0.labelsRef = strings } }
    public var descriptionText: String?
    public var isLarge: Bool = false
    public var styleOverride: TextStyle?
    public var heightOverride: Float?
    public var widthOverride: Float? = 260.0
    public var isPlain: Bool = false
    public var isInvalid: Bool = false
    public var isReadOnly: Bool = false
    public var visualState: ControlVisualState = .rest
    public var onChangeHandler: ((inout State, DateTimeValue?, inout Tx) -> Void)?
    public var onCommitHandler: ((inout State, DateTimeValue?, inout Tx) -> Void)?
    public var onFocusChangeHandler: ((inout State, Bool, inout Tx) -> Void)?
    public var onKeyHandler: ((inout State, KeyEvent, inout Tx) -> Bool)?

    /// Creates a combined date-time field displaying `state`. Defaults to `.ymd`, `.h24`, minute
    /// precision, `allowEmpty(true)`, and width `260`.
    public init(
        key: String? = nil,
        _ state: DateTimeFieldState,
        _ stateKeyPath: WritableKeyPath<State, DateTimeFieldState>? = nil
    ) {
        self.key = key
        self.snapshot = state
        self.stateKeyPath = stateKeyPath
    }

    /// Creates a date-time field bound to `stateKeyPath`, snapshotting its current value from `appState`.
    public init(
        key: String? = nil,
        _ stateKeyPath: WritableKeyPath<State, DateTimeFieldState>,
        in appState: State
    ) {
        self.key = key
        self.snapshot = appState[keyPath: stateKeyPath]
        self.stateKeyPath = stateKeyPath
    }

    private func with(_ f: (inout DateTimeField<State>) -> Void) -> DateTimeField<State> {
        var copy = self
        f(&copy)
        return copy
    }

    /// Sets an explicit key prefix for this field and its inner segments (`"{key}-year"`,
    /// `"{key}-month"`, `"{key}-day"`, `"{key}-hour"`, `"{key}-minute"`, `"{key}-second"`,
    /// `"{key}-period"`, and `"{key}-picker"` for the optional calendar button).
    public func key(_ key: String) -> DateTimeField<State> { with { $0.key = key } }

    /// Sets the date segment order (default `.ymd`).
    public func dateOrder(_ order: DateOrder) -> DateTimeField<State> { with { $0.order = order } }

    /// Sets the date segment order from a BCP 47 locale tag via `DateOrder.fromLocale(_:)`.
    public func locale(_ locale: String) -> DateTimeField<State> { with { $0.order = DateOrder.fromLocale(locale) } }

    /// Highlights `date` as today in `buildWithPicker`'s calendar popover.
    public func today(_ date: DateValue) -> DateTimeField<State> { with { $0.todayValue = date } }

    /// Sets the first weekday column in `buildWithPicker`'s calendar popover.
    public func firstDayOfWeek(_ day: Weekday) -> DateTimeField<State> { with { $0.firstDayOfWeekValue = day } }

    /// Marks matching dates as disabled in `buildWithPicker`'s calendar popover.
    public func isDateDisabled(_ f: @escaping DisabledDateFn) -> DateTimeField<State> { with { $0.isDateDisabledHandler = f } }

    /// Placement of `buildWithPicker`'s calendar popover (default `.bottomStart`).
    public func placement(_ placement: Placement) -> DateTimeField<State> { with { $0.placementValue = placement } }

    /// Sets the 12-hour or 24-hour time cycle (defaults to the kit clock).
    public func hourCycle(_ cycle: HourCycle) -> DateTimeField<State> { with { $0.cycle = cycle } }

    /// Shorthand for selecting 12-hour (`true`) vs 24-hour (`false`) time mode.
    public func hour12(_ use12Hour: Bool) -> DateTimeField<State> { with { $0.cycle = use12Hour ? .h12 : .h24 } }

    /// Shows or hides the seconds segment. Default `false`.
    public func showSeconds(_ show: Bool) -> DateTimeField<State> { with { $0.showsSeconds = show } }

    /// Sets the minute increment used by `Up`/`Down` stepping (clamped to `1...59`, default `1`).
    public func minuteStep(_ step: UInt8) -> DateTimeField<State> { with { $0.minuteStepValue = step } }

    /// Sets the second increment used by `Up`/`Down` stepping (clamped to `1...59`, default `1`).
    public func secondStep(_ step: UInt8) -> DateTimeField<State> { with { $0.secondStepValue = step } }

    /// Sets the inclusive minimum valid local date-time.
    public func min(_ min: DateTimeValue) -> DateTimeField<State> { with { $0.minValue = min } }

    /// Sets the inclusive maximum valid local date-time.
    public func max(_ max: DateTimeValue) -> DateTimeField<State> { with { $0.maxValue = max } }

    /// Sets both inclusive minimum and maximum local date-time bounds.
    public func range(_ range: ClosedRange<DateTimeValue>) -> DateTimeField<State> {
        with {
            $0.minValue = range.lowerBound
            $0.maxValue = range.upperBound
        }
    }

    /// Whether clearing a segment produces `nil` (default `true`).
    public func allowEmpty(_ allow: Bool) -> DateTimeField<State> { with { $0.allowsEmpty = allow } }

    /// Shows or hides the decorative leading calendar icon (defaults to `true` when no trailing
    /// date-picker toggle button is attached, `false` when one is attached).
    public func leadingIcon(_ show: Bool) -> DateTimeField<State> { with { $0.leadingIconOverride = show } }

    /// Reports whether an attached calendar popover is currently open (`aria-expanded`).
    public func datePickerOpen(_ open: Bool) -> DateTimeField<State> { with { $0.datePickerOpenValue = open } }

    /// Names the mounted calendar popover's key for `aria-controls` on the trigger button.
    public func datePickerControls(_ key: String) -> DateTimeField<State> { with { $0.datePickerControlsKey = key } }

    /// Displays a trailing calendar button (`role="button"`, `aria-haspopup="dialog"`) that calls
    /// `f` when pressed, ready to open a calendar popover anchored to this field.
    public func onDatePickerToggle(_ f: @escaping (inout State, inout Tx) -> Void) -> DateTimeField<State> {
        with { $0.onDatePickerToggleHandler = f }
    }

    /// Accessible name for the outer `group` (not drawn; wrap in `Field` for a visible label).
    public func label(_ label: String) -> DateTimeField<State> { with { $0.labelText = label } }

    /// Accessible description for the outer `group` (not drawn).
    public func description(_ description: String) -> DateTimeField<State> { with { $0.descriptionText = description } }

    /// Uses the large field height (`FieldMetrics.largeHeight`, 32 pt by default).
    public func large(_ on: Bool = true) -> DateTimeField<State> { with { $0.isLarge = on } }

    /// Overrides the segment text style (defaults to `k.ty.uiCompact`).
    public func textStyle(_ style: TextStyle) -> DateTimeField<State> { with { $0.styleOverride = style } }

    /// Overrides the box height in points (clamped to at least the text style's line height).
    public func height(_ points: Float) -> DateTimeField<State> { with { $0.heightOverride = Swift.max(points, 1.0) } }

    /// Width in points (default `260`); pass `nil` to fill the parent.
    public func width(_ width: Float?) -> DateTimeField<State> { with { $0.widthOverride = width } }

    /// Borderless appearance with no fill, shadow, hover tint, or focus outline.
    public func plain(_ on: Bool = true) -> DateTimeField<State> { with { $0.isPlain = on } }

    /// Marks the field invalid in addition to internal out-of-range validation.
    public func invalid(_ invalid: Bool = true) -> DateTimeField<State> { with { $0.isInvalid = invalid } }

    /// Keeps focus and navigation while refusing edits, stepping, clearing, and calendar picks.
    public func readOnly(_ readOnly: Bool = true) -> DateTimeField<State> { with { $0.isReadOnly = readOnly } }

    /// Forces a visual state for galleries and stories (`.rest` uses live interaction).
    public func state(_ s: ControlVisualState) -> DateTimeField<State> { with { $0.visualState = s } }

    /// Disables the field, dimming it and stripping all input and assistive handlers.
    public func disabled(_ d: Bool = true) -> DateTimeField<State> {
        with { if d { $0.visualState = .disabled } else if $0.visualState == .disabled { $0.visualState = .rest } }
    }

    /// Binds this field to its `DateTimeFieldState` in the application state.
    public func onEdit(_ stateKeyPath: WritableKeyPath<State, DateTimeFieldState>) -> DateTimeField<State> {
        with { $0.stateKeyPath = stateKeyPath }
    }

    /// Called whenever the accepted `DateTimeValue` changes.
    public func onChange(_ f: @escaping (inout State, DateTimeValue?) -> Void) -> DateTimeField<State> {
        onChangeTx { s, v, _ in f(&s, v) }
    }

    /// `onChange(_:)` with access to `Tx`.
    public func onChangeTx(_ f: @escaping (inout State, DateTimeValue?, inout Tx) -> Void) -> DateTimeField<State> {
        with { $0.onChangeHandler = f }
    }

    /// Called when the user commits a value via Enter, blur, stepping, or assistive `SetValue`.
    public func onCommit(_ f: @escaping (inout State, DateTimeValue?) -> Void) -> DateTimeField<State> {
        onCommitTx { s, v, _ in f(&s, v) }
    }

    /// `onCommit(_:)` with access to `Tx`.
    public func onCommitTx(_ f: @escaping (inout State, DateTimeValue?, inout Tx) -> Void) -> DateTimeField<State> {
        with { $0.onCommitHandler = f }
    }

    /// Called with `true` when focus enters the field and `false` when focus leaves it.
    public func onFocusChange(_ f: @escaping (inout State, Bool, inout Tx) -> Void) -> DateTimeField<State> {
        with { $0.onFocusChangeHandler = f }
    }

    /// Intercepts keys while any segment inside the field has focus (`El.onKey`).
    public func onKey(_ f: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> DateTimeField<State> {
        with { $0.onKeyHandler = f }
    }

    public var stateRef: DateTimeFieldState { snapshot }
    public var isMarkedInvalid: Bool { isInvalid }
    public func onEditLens(_ lens: Headless.Lens<DateTimeFieldState>) -> Self {
        var c = self
        c.stateKeyPath = nil
        c.customLens = lens
        return c
    }
    public func onChangeHandler(_ f: Headless.Notify<DateTimeValue?>) -> Self { onChangeTx(f.call) }
    public func onCommitHandler(_ f: Headless.Notify<DateTimeValue?>) -> Self { onCommitTx(f.call) }
    public func onFocusChangeHandler(_ f: BoolHandler) -> Self { onFocusChange(f.call) }
    public func onKeyHandler(_ f: KeyHandler) -> Self { onKey(f.call) }
    public func container(_ frame: El<State>) -> Self { var c = self; c.slots.container = frame; return c }
    public func segmentsContainer(_ frame: El<State>) -> Self { var c = self; c.slots.segments = frame; return c }
    public func leading(_ visual: El<State>) -> Self { var c = self; c.slots.leading = visual; return c }
    public func renderSegment(_ f: @escaping (SegmentState<DateTimeSegment>) -> El<State>) -> Self {
        var c = self; c.slots.render = f; return c
    }
    public func renderPickerButton(_ f: @escaping (PickerButtonState) -> El<State>) -> Self {
        var c = self; c.slots.pickerButton = f; return c
    }
    public var hasCustomPickerToggle: Bool { onDatePickerToggleHandler != nil }
    public func onDatePickerToggleHandler(_ f: TxHandler) -> Self { onDatePickerToggle(f.call) }
    public func sectionDivider(_ visual: El<State>) -> Self { var c = self; c.slots.divider = visual; return c }
    public func renderDateSeparator(_ f: @escaping (String) -> El<State>) -> Self {
        var c = self; c.slots.dateSeparator = f; return c
    }
    public func renderTimeSeparator(_ f: @escaping (TimeSeparator) -> El<State>) -> Self {
        var c = self; c.slots.timeSeparator = f; return c
    }

    public func build() -> El<State> { buildParts(withPicker: false).0 }
    public func build(_ kit: Kit) -> El<State> { buildParts(kit, withPicker: false).0 }
    public func buildParts(withPicker: Bool) -> (El<State>, DatePickerPopover<State>?) {
        buildParts(nil, withPicker: withPicker)
    }
    public func buildWithPicker(layer: inout [El<State>]) -> El<State> {
        let (field, popover) = buildParts(withPicker: true)
        return popover?.buildPopover(field, layer: &layer) ?? field
    }
    public func buildWithPicker(_ kit: Kit, layer: inout [El<State>]) -> El<State> {
        let (field, popover) = buildParts(kit, withPicker: true)
        return popover?.styled(kit, field, fullWidth: widthOverride == nil, layer: &layer) ?? field
    }

    private func buildParts(_ kit: Kit?, withPicker: Bool) -> (El<State>, DatePickerPopover<State>?) {
        let time = TimeSpec.normalized(cycleOverride ?? kit?.hourCycle() ?? .h24,
                                       showSeconds: showsSeconds, minuteStep: minuteStepValue,
                                       secondStep: secondStepValue, min: nil, max: nil, allowEmpty: allowsEmpty)
        let spec = DateTimeSpec.normalized(order, time: time, min: minValue, max: maxValue)
        let builtInPicker = withPicker && !hasCustomPickerToggle
        let hasPicker = builtInPicker || hasCustomPickerToggle
        let leading = (leadingIconOverride ?? !hasPicker) ? KitIcons.calendar : nil
        let disabled = visualState == .disabled
        let showInvalid = (isInvalid || snapshot.isInvalid) && !disabled
        let prefix = key ?? "datetime-\(snapshot.id)"
        var slots = self.slots
        if let kit {
            slots.style(kit, large: isLarge, textStyle: styleOverride, height: heightOverride, width: widthOverride,
                        plain: isPlain, state: visualState, invalid: showInvalid, picker: hasPicker, date: true,
                        icon: leading) { segment in
                switch segment {
                case .date(.year): 36
                case .time(.period): 28
                default: 22
                }
            }
        }
        let lens = disabled ? nil : customLens ?? stateKeyPath.map { Headless.Lens($0) }
        let wire = lens.map {
            SegmentFieldWiring<State, DateTimeFieldState>(lens: $0, onChange: onChangeHandler,
                onCommit: onCommitHandler, onKey: onKeyHandler, spec: spec, prefix: prefix, readOnly: isReadOnly)
        }
        let calendar = CalendarBinding<State, DateTimeFieldState>(prefix: prefix, today: todayValue,
            min: spec.min?.date, max: spec.max?.date, lens: lens, labels: labelsRef)
        let parts = SegmentFieldParts(slots: slots, prefix: prefix, active: snapshot.phase.activeSegment,
            invalid: showInvalid, readOnly: isReadOnly, disabled: disabled, onKey: onKeyHandler, wire: wire, labels: labelsRef)
        var strip = slots.rowElement()
        for (index, segment) in dateSegments(spec.order).enumerated() {
            if index > 0 { strip = strip.child(slots.dateSep(spec.order.separator)) }
            let part = DateTimeSegment.date(segment)
            strip = strip.child(parts.segment(part, snapshot.formatSegment(part, spec, labels: labelsRef)))
        }
        strip = strip.child(slots.divider ?? el().key("divider").a11yHidden())
        for (index, segment) in timeSegments(spec.time.cycle, showSeconds: spec.time.showSeconds).enumerated() {
            if index > 0 { strip = strip.child(slots.timeSep(segment)) }
            let part = DateTimeSegment.time(segment)
            strip = strip.child(parts.segment(part, snapshot.formatSegment(part, spec, labels: labelsRef)))
        }
        let open = builtInPicker ? !disabled && !isReadOnly && snapshot.isPickerOpen : datePickerOpenValue
        let controls = builtInPicker ? calendar.controlsKey : datePickerControlsKey
        let trailing = hasPicker ? calendar.button(open: open, controls: controls, disabled: disabled || isReadOnly,
            render: slots.pickerButton, customToggle: onDatePickerToggleHandler) : nil
        var field = parts.finish(strip, key: key, label: labelText, description: descriptionText,
                                 trailing: trailing, onFocus: onFocusChangeHandler)
        if let kit {
            field = applyFieldShell(kit, field, plain: isPlain, state: visualState, invalid: showInvalid, focused: snapshot.isFocused)
        }
        guard builtInPicker else { return (field, nil) }
        let popover = calendar.popover(snapshot, wire, open: open, label: labelText,
            placement: placementValue, firstDay: firstDayOfWeekValue, isDisabled: isDateDisabledHandler,
            typedOwner: customLens == nil)
        return (field, popover)
    }
}

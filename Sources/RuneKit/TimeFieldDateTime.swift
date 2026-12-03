import Foundation
import Rune

// Combined segmented local date and time field (`DateTimeField`), composing date segments with
// `TimeFieldState` in one field shell and exposing a trailing calendar trigger hook so a
// date-picker popover plugs straight in (`crates/rune-kit/src/controls/time_field/date_time.rs`,
// upstream 0e48b55fc + 0f417b4a3).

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
    public var stateKeyPath: WritableKeyPath<State, DateTimeFieldState>?
    public var order: DateOrder = .ymd
    public var cycle: HourCycle = .h24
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

    /// Sets the 12-hour or 24-hour time cycle (default `.h24`).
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
        with { if d { $0.visualState = .disabled } }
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

    /// Builds the combined date-time field element using semantic tokens from `k`.
    public func build(_ k: Kit) -> El<State> {
        var unused: [El<State>] = []
        return buildInner(k, layer: &unused, hasLayer: false)
    }

    /// Builds the date-time field with a built-in `DatePicker` calendar `Popover` pushed into
    /// `layer` when open, updating the date while preserving entered time.
    public func buildWithPicker(_ k: Kit, layer: inout [El<State>]) -> El<State> {
        buildInner(k, layer: &layer, hasLayer: true)
    }

    private func buildInner(_ k: Kit, layer: inout [El<State>], hasLayer: Bool) -> El<State> {
        let disabled = visualState == .disabled
        let timeSpec = TimeSpec.normalized(
            cycle,
            showSeconds: showsSeconds,
            minuteStep: minuteStepValue,
            secondStep: secondStepValue,
            min: nil,
            max: nil,
            allowEmpty: allowsEmpty
        )
        let spec = DateTimeSpec.normalized(order, time: timeSpec, min: minValue, max: maxValue)
        let showInvalid = (isInvalid || snapshot.isInvalid) && !disabled
        let (style, height, ink, hint) = segmentFieldColorsAndHeight(
            k,
            large: isLarge,
            style: styleOverride,
            height: heightOverride,
            plain: isPlain,
            visualState: visualState,
            showInvalid: showInvalid
        )
        let m = k.fieldMetrics()
        let prefix = key ?? "datetime-\(snapshot.id)"
        let builtInPicker = hasLayer && onDatePickerToggleHandler == nil
        let hasPicker = builtInPicker || onDatePickerToggleHandler != nil
        let showLeading = leadingIconOverride ?? !hasPicker
        let popoverKey = "\(prefix)-popover"
        let calendarKey = "\(prefix)-calendar"
        let pickerBtnKey = segKey(prefix, "picker")
        let pickerOpen: Bool
        if builtInPicker {
            pickerOpen = !disabled && !isReadOnly && snapshot.isPickerOpen
        } else {
            pickerOpen = datePickerOpenValue
        }

        var wire: DateTimeWiring<State>?
        if !disabled, let kp = stateKeyPath {
            wire = DateTimeWiring(
                lens: kp,
                onChange: onChangeHandler,
                onCommit: onCommitHandler,
                onKey: onKeyHandler,
                spec: spec,
                prefix: prefix,
                readOnly: isReadOnly
            )
        }

        func makeSeg(_ seg: DateTimeSegment, _ minWidth: Float) -> El<State> {
            let fmt = snapshot.formatSegment(seg, spec)
            let active = !disabled && snapshot.phase.activeSegment == seg
            let segEl: El<State> = buildSegment(
                k,
                SegmentProps(
                    key: segKey(prefix, seg.keySuffix),
                    label: seg.label,
                    display: fmt.display,
                    placeholder: fmt.placeholder,
                    active: active,
                    invalid: showInvalid,
                    readOnly: isReadOnly,
                    disabled: disabled,
                    minWidth: minWidth,
                    range: fmt.range,
                    a11yValue: fmt.a11yValue,
                    style: style,
                    ink: ink,
                    hint: hint
                )
            )
            if let w = wire {
                return w.bindSegment(segEl, seg)
            }
            return segEl
        }

        var segRow: El<State> = row().key("segments").grow(1.0).shrink(1.0).minW(0.0).centerY().gap(1.0)
        for (idx, dseg) in dateSegments(spec.order).enumerated() {
            if idx > 0 {
                segRow = segRow.child(segmentSeparator(k, spec.order.separator, style, disabled: disabled))
            }
            let minWidth: Float = dseg == .year ? 36.0 : 22.0
            segRow = segRow.child(makeSeg(.date(dseg), minWidth))
        }
        segRow = segRow.child(segmentSectionDivider(k))
        for (idx, tseg) in timeSegments(spec.time.cycle, showSeconds: spec.time.showSeconds).enumerated() {
            if idx > 0 {
                switch tseg {
                case .minute, .second:
                    segRow = segRow.child(segmentSeparator(k, ":", style, disabled: disabled))
                case .period:
                    segRow = segRow.child(el().w(4.0).a11yHidden())
                case .hour:
                    break
                }
            }
            let minWidth: Float = tseg == .period ? 28.0 : 22.0
            segRow = segRow.child(makeSeg(.time(tseg), minWidth))
        }

        let pr: Float = hasPicker ? 4.0 : m.paddingX
        var boxEl: El<State> = row()
            .role(.group)
            .h(height)
            .pl(m.paddingX)
            .pr(pr)
            .gap(6.0)
            .centerY()
            .invalid(showInvalid)
            .disabled(disabled)
        if let key {
            boxEl = boxEl.key(key)
        }
        if let labelText, !labelText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            boxEl = boxEl.label(labelText)
        }
        if let descriptionText, !descriptionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            boxEl = boxEl.description(descriptionText)
        }
        if let widthOverride {
            boxEl = boxEl.w(widthOverride)
        } else {
            boxEl = boxEl.wFull()
        }
        if showLeading {
            boxEl = boxEl.child(segmentLeadingIcon(k, KitIcons.calendar, size: 14.0))
        }
        boxEl = boxEl.child(segRow)

        if hasPicker {
            var toggle = onDatePickerToggleHandler
            if toggle == nil, let w = wire {
                toggle = dtMakeToggleHandler(
                    lens: w.lens,
                    calendarKey: calendarKey,
                    pickerBtnKey: pickerBtnKey,
                    today: todayValue,
                    minDate: spec.min?.date,
                    maxDate: spec.max?.date
                )
            }
            let controls = builtInPicker ? "\(popoverKey)-content" : datePickerControlsKey
            boxEl = boxEl.child(dtBuildPickerButton(
                k,
                key: pickerBtnKey,
                height: height,
                open: pickerOpen,
                controls: controls,
                disabled: disabled || isReadOnly,
                toggle: toggle
            ))
        }

        if let w = wire {
            boxEl = w.bindContainer(boxEl, onFocusChange: onFocusChangeHandler)
        }

        let fieldEl = applyFieldShell(k, boxEl, plain: isPlain, state: visualState, invalid: showInvalid, focused: snapshot.isFocused)
        if hasLayer && builtInPicker {
            let hooks = wire.map { DtPickerHooks(lens: $0.lens, onChange: $0.onChange, onCommit: $0.onCommit) }
            let cfg = DtPickerConfig(
                popoverKey: popoverKey,
                calendarKey: calendarKey,
                pickerBtnKey: pickerBtnKey,
                label: labelText,
                placement: placementValue,
                today: todayValue,
                firstDayOfWeek: firstDayOfWeekValue,
                isDateDisabled: isDateDisabledHandler,
                spec: spec,
                open: pickerOpen,
                fullWidth: widthOverride == nil
            )
            return dtWrapWithPickerPopover(k, fieldEl, snapshot, cfg, hooks, layer: &layer)
        }
        return fieldEl
    }
}

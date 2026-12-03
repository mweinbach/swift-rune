import Foundation
import Rune

// Segmented date field with calendar popover (`DateField`)
// (`crates/rune-kit/src/controls/date_picker/field.rs`, upstream 0f417b4a3).

/// Segmented local civil date field (`role="group"` containing `role="spinbutton"` year, month,
/// and day parts) paired with a trailing calendar button that opens a `DatePicker` inside a
/// `Popover` (`rune_kit::DateField`).
///
/// Defaults to ISO `YYYY-MM-DD` (`.ymd`) to avoid `MM/DD` vs `DD/MM` ambiguity; pass
/// `dateOrder(_:)` or `locale(_:)` to switch formats.
public struct DateField<State> {
    public var key: String?
    public var snapshot: DateFieldState
    public var stateKeyPath: WritableKeyPath<State, DateFieldState>?
    public var order: DateOrder = .ymd
    public var minValue: DateValue?
    public var maxValue: DateValue?
    public var todayValue: DateValue?
    public var firstDayOfWeekValue: Weekday = .sunday
    public var isDateDisabledHandler: DisabledDateFn?
    public var allowsEmpty: Bool = true
    public var showsPicker: Bool = true
    public var placementValue: Placement = .bottomStart
    public var leadingIconOverride: Bool?
    public var labelText: String?
    public var descriptionText: String?
    public var isLarge: Bool = false
    public var styleOverride: TextStyle?
    public var heightOverride: Float?
    public var widthOverride: Float? = 164.0
    public var isPlain: Bool = false
    public var isInvalid: Bool = false
    public var isReadOnly: Bool = false
    public var visualState: ControlVisualState = .rest
    public var onChangeHandler: ((inout State, DateValue?, inout Tx) -> Void)?
    public var onCommitHandler: ((inout State, DateValue?, inout Tx) -> Void)?
    public var onFocusChangeHandler: ((inout State, Bool, inout Tx) -> Void)?
    public var onKeyHandler: ((inout State, KeyEvent, inout Tx) -> Bool)?

    /// Creates a date field displaying `state`. Defaults to `.ymd` (`YYYY-MM-DD`),
    /// `allowEmpty(true)`, `showPicker(true)`, `.bottomStart`, and width `164`.
    public init(
        key: String? = nil,
        _ state: DateFieldState,
        _ stateKeyPath: WritableKeyPath<State, DateFieldState>? = nil
    ) {
        self.key = key
        self.snapshot = state
        self.stateKeyPath = stateKeyPath
    }

    /// Creates a date field bound to `stateKeyPath`, snapshotting its current value from `appState`.
    public init(
        key: String? = nil,
        _ stateKeyPath: WritableKeyPath<State, DateFieldState>,
        in appState: State
    ) {
        self.key = key
        self.snapshot = appState[keyPath: stateKeyPath]
        self.stateKeyPath = stateKeyPath
    }

    private func with(_ f: (inout DateField<State>) -> Void) -> DateField<State> {
        var copy = self
        f(&copy)
        return copy
    }

    /// Sets an explicit key prefix for this field and its inner parts (`"{key}-year"`,
    /// `"{key}-month"`, `"{key}-day"`, `"{key}-picker"`, and `"{key}-calendar"` inside the popover).
    public func key(_ key: String) -> DateField<State> { with { $0.key = key } }

    /// Sets the segment order (default `.ymd`, `YYYY-MM-DD`).
    public func dateOrder(_ order: DateOrder) -> DateField<State> { with { $0.order = order } }

    /// Sets the segment order from a BCP 47 locale tag via `DateOrder.fromLocale(_:)`.
    public func locale(_ locale: String) -> DateField<State> { with { $0.order = DateOrder.fromLocale(locale) } }

    /// Sets the inclusive minimum valid date.
    public func min(_ min: DateValue) -> DateField<State> { with { $0.minValue = min } }

    /// Sets the inclusive maximum valid date.
    public func max(_ max: DateValue) -> DateField<State> { with { $0.maxValue = max } }

    /// Sets both inclusive minimum and maximum date bounds.
    public func range(_ range: ClosedRange<DateValue>) -> DateField<State> {
        with {
            $0.minValue = range.lowerBound
            $0.maxValue = range.upperBound
        }
    }

    /// Highlights `date` as today in the calendar popover and uses it as the default month when
    /// opening an empty field.
    public func today(_ date: DateValue) -> DateField<State> { with { $0.todayValue = date } }

    /// Sets the first column weekday of the calendar popover (default `.sunday`).
    public func firstDayOfWeek(_ day: Weekday) -> DateField<State> { with { $0.firstDayOfWeekValue = day } }

    /// Marks dates matching `f` as disabled in both the calendar popover and typed validation.
    public func isDateDisabled(_ f: @escaping DisabledDateFn) -> DateField<State> { with { $0.isDateDisabledHandler = f } }

    /// Whether clearing a segment produces `nil` (default `true`).
    public func allowEmpty(_ allow: Bool) -> DateField<State> { with { $0.allowsEmpty = allow } }

    /// Shows or hides the trailing calendar popover button (default `true`).
    public func showPicker(_ show: Bool) -> DateField<State> { with { $0.showsPicker = show } }

    /// Where the calendar popover opens relative to the field (default `.bottomStart`).
    public func placement(_ placement: Placement) -> DateField<State> { with { $0.placementValue = placement } }

    /// Shows or hides the decorative leading calendar icon (defaults to `true` when
    /// `showPicker(false)`, and `false` when the trailing calendar button is shown).
    public func leadingIcon(_ show: Bool) -> DateField<State> { with { $0.leadingIconOverride = show } }

    /// Accessible name for the outer `group` (not drawn; wrap in `Field` for a visible label).
    public func label(_ label: String) -> DateField<State> { with { $0.labelText = label } }

    /// Accessible description for the outer `group` (not drawn).
    public func description(_ description: String) -> DateField<State> { with { $0.descriptionText = description } }

    /// Uses the large field height (`FieldMetrics.largeHeight`, 32 pt by default).
    public func large(_ on: Bool = true) -> DateField<State> { with { $0.isLarge = on } }

    /// Overrides the segment text style (defaults to `k.ty.uiCompact`).
    public func textStyle(_ style: TextStyle) -> DateField<State> { with { $0.styleOverride = style } }

    /// Overrides the box height in points (clamped to at least the text style's line height).
    public func height(_ points: Float) -> DateField<State> { with { $0.heightOverride = Swift.max(points, 1.0) } }

    /// Width in points (default `164`); pass `nil` to fill the parent.
    public func width(_ width: Float?) -> DateField<State> { with { $0.widthOverride = width } }

    /// Borderless appearance with no fill, shadow, hover tint, or focus outline.
    public func plain(_ on: Bool = true) -> DateField<State> { with { $0.isPlain = on } }

    /// Marks the field invalid in addition to internal out-of-range / disabled validation.
    public func invalid(_ invalid: Bool = true) -> DateField<State> { with { $0.isInvalid = invalid } }

    /// Keeps focus and navigation while refusing edits, stepping, clearing, and calendar picks.
    public func readOnly(_ readOnly: Bool = true) -> DateField<State> { with { $0.isReadOnly = readOnly } }

    /// Forces a visual state for galleries and stories (`.rest` uses live interaction).
    public func state(_ s: ControlVisualState) -> DateField<State> { with { $0.visualState = s } }

    /// Disables the field, dimming it and stripping all input and assistive handlers.
    public func disabled(_ d: Bool = true) -> DateField<State> {
        with { if d { $0.visualState = .disabled } }
    }

    /// Binds this field to its `DateFieldState` in the application state.
    public func onEdit(_ stateKeyPath: WritableKeyPath<State, DateFieldState>) -> DateField<State> {
        with { $0.stateKeyPath = stateKeyPath }
    }

    /// Called whenever the accepted `DateValue` changes.
    public func onChange(_ f: @escaping (inout State, DateValue?) -> Void) -> DateField<State> {
        onChangeTx { s, v, _ in f(&s, v) }
    }

    /// `onChange(_:)` with access to `Tx`.
    public func onChangeTx(_ f: @escaping (inout State, DateValue?, inout Tx) -> Void) -> DateField<State> {
        with { $0.onChangeHandler = f }
    }

    /// Called when the user commits a value via Enter, blur, stepping, calendar pick, or
    /// assistive `SetValue`.
    public func onCommit(_ f: @escaping (inout State, DateValue?) -> Void) -> DateField<State> {
        onCommitTx { s, v, _ in f(&s, v) }
    }

    /// `onCommit(_:)` with access to `Tx`.
    public func onCommitTx(_ f: @escaping (inout State, DateValue?, inout Tx) -> Void) -> DateField<State> {
        with { $0.onCommitHandler = f }
    }

    /// Called with `true` when focus enters the field and `false` when focus leaves it.
    public func onFocusChange(_ f: @escaping (inout State, Bool, inout Tx) -> Void) -> DateField<State> {
        with { $0.onFocusChangeHandler = f }
    }

    /// Intercepts keys while any segment inside the field has focus (`El.onKey`).
    public func onKey(_ f: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> DateField<State> {
        with { $0.onKeyHandler = f }
    }

    /// Builds the date field element and pushes its calendar `Popover` into `layer` when open.
    public func build(_ k: Kit, layer: inout [El<State>]) -> El<State> {
        let disabled = visualState == .disabled
        let constraints = DateConstraints.normalized(minValue, maxValue, isDateDisabledHandler)
        let spec = DateSpec(order: order, constraints: constraints, allowEmpty: allowsEmpty)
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
        let prefix = key ?? "date-\(snapshot.id)"
        let popoverKey = "\(prefix)-popover"
        let calendarKey = "\(prefix)-calendar"
        let pickerBtnKey = segKey(prefix, "picker")
        let pickerOpen = showsPicker && !disabled && !isReadOnly && snapshot.isPickerOpen
        let showLeading = leadingIconOverride ?? !showsPicker

        var wire: DateWiring<State>?
        if !disabled, let kp = stateKeyPath {
            wire = DateWiring(
                lens: kp,
                onChange: onChangeHandler,
                onCommit: onCommitHandler,
                onKey: onKeyHandler,
                spec: spec,
                prefix: prefix,
                calendarKey: calendarKey,
                today: todayValue,
                showPicker: showsPicker,
                readOnly: isReadOnly
            )
        }

        var segRow: El<State> = row().key("segments").grow(1.0).shrink(1.0).minW(0.0).centerY().gap(1.0)
        for (idx, dseg) in dateSegments(spec.order).enumerated() {
            if idx > 0 {
                segRow = segRow.child(segmentSeparator(k, spec.order.separator, style, disabled: disabled))
            }
            let fmt = snapshot.formatSegment(dseg)
            let active = !disabled && snapshot.phase.activeSegment == dseg
            let minWidth: Float = dseg == .year ? 36.0 : 22.0
            var segEl: El<State> = buildSegment(
                k,
                SegmentProps(
                    key: segKey(prefix, dseg.keySuffix),
                    label: dseg.label,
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
                segEl = w.bindSegment(segEl, dseg)
            }
            segRow = segRow.child(segEl)
        }

        let pr: Float = showsPicker ? 4.0 : m.paddingX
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

        if showsPicker {
            let btnSide = Swift.min(Swift.max(height - 6.0, 18.0), 24.0)
            let pickerDisabled = disabled || isReadOnly
            let iconColor = pickerDisabled ? k.c.iconFaint : k.c.iconMuted
            var btn: El<State> = row()
                .key(pickerBtnKey)
                .role(.button)
                .label("Choose date")
                .hasPopup(.dialog)
                .expanded(pickerOpen)
                .controls("\(popoverKey)-content")
                .size(btnSide, btnSide)
                .center()
                .rounded(k.radius.sm)
                .child(icon(KitIcons.calendar, size: 14.0).color(iconColor))
                .disabled(pickerDisabled)
            if !pickerDisabled {
                btn = k.interactive(btn.focusable(true).hit())
                if let w = wire {
                    btn = w.bindPickerToggle(btn)
                }
            }
            boxEl = boxEl.child(btn)
        }

        if let w = wire {
            boxEl = w.bindContainer(boxEl, onFocusChange: onFocusChangeHandler)
        }

        let fieldEl = applyFieldShell(k, boxEl, plain: isPlain, state: visualState, invalid: showInvalid, focused: snapshot.isFocused)

        if !showsPicker {
            return fieldEl
        }

        let popoverLabel: String
        if let l = labelText, !l.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            popoverLabel = l
        } else {
            popoverLabel = "Choose date"
        }
        var popover = Popover<State>(popoverKey)
            .trigger(fieldEl)
            .label(popoverLabel)
            .placement(placementValue)
            .padding(8.0)
            .open(pickerOpen)

        if let w = wire {
            let lens = w.lens
            let btnKey = pickerBtnKey
            popover = popover.onCloseTx { s, tx in
                s[keyPath: lens].closePicker()
                tx.focus(btnKey, focusVisible: true)
            }
        }

        if pickerOpen, let pickerState = snapshot.picker {
            let pickerEl: El<State>
            if let w = wire {
                let lens = w.lens
                let onChange = w.onChange
                let onCommit = w.onCommit
                let btnKey = pickerBtnKey
                let lensOpt: WritableKeyPath<State, DatePickerState?> = lens.appending(path: \DateFieldState.picker)
                let onSelect: (inout State, DateValue, inout Tx) -> Void = { s, picked, tx in
                    let changed = s[keyPath: lens].value != picked
                    s[keyPath: lens].setValue(picked)
                    s[keyPath: lens].closePicker()
                    tx.focus(btnKey, focusVisible: true)
                    if changed, let cb = onChange {
                        cb(&s, picked, &tx)
                    }
                    if let cb = onCommit {
                        cb(&s, picked, &tx)
                    }
                }
                let onEscape: (inout State, inout Tx) -> Void = { s, tx in
                    s[keyPath: lens].closePicker()
                    tx.focus(btnKey, focusVisible: true)
                }
                pickerEl = DatePicker<State>(
                    erased: pickerState,
                    key: calendarKey,
                    label: popoverLabel,
                    today: todayValue,
                    min: constraints.min,
                    max: constraints.max,
                    firstDayOfWeek: firstDayOfWeekValue,
                    isDisabled: constraints.disabled,
                    lens: lensOpt,
                    onSelect: onSelect,
                    onEscape: onEscape
                ).build(k)
            } else {
                pickerEl = DatePicker<State>(
                    erased: pickerState,
                    key: calendarKey,
                    label: popoverLabel,
                    today: todayValue,
                    min: constraints.min,
                    max: constraints.max,
                    firstDayOfWeek: firstDayOfWeekValue,
                    isDisabled: constraints.disabled,
                    lens: nil,
                    onSelect: nil,
                    onEscape: nil
                ).build(k)
            }
            popover = popover.child(pickerEl)
        }

        let out = popover.build(kit: k, layer: &layer)
        return widthOverride == nil ? out.wFull() : out
    }
}

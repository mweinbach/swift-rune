import Foundation
import Rune

// Segmented date field with calendar popover (`DateField`)
// (`crates/rune-kit-core/src/controls/date_picker/field.rs`).

/// Segmented local civil date field (`role="group"` containing `role="spinbutton"` year, month,
/// and day parts) paired with a trailing calendar button that opens a `DatePicker` inside a
/// `Popover` (`rune_kit::DateField`).
///
/// Defaults to ISO `YYYY-MM-DD` (`.ymd`) to avoid `MM/DD` vs `DD/MM` ambiguity; pass
/// `dateOrder(_:)` or `locale(_:)` to switch formats.
public struct DateField<State> {
    public var key: String?
    public var snapshot: DateFieldState
    public var stateKeyPath: WritableKeyPath<State, DateFieldState>? {
        didSet { customLens = nil }
    }
    private var customLens: Headless.Lens<DateFieldState>?
    private var slots = SegmentSlots<State, DateSegment>()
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
    public private(set) var labelsRef: DateLabels?

    /// Localizes segment labels, placeholders and calendar controls.
    public func labels(_ strings: DateLabels) -> Self { with { $0.labelsRef = strings } }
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
        with { if d { $0.visualState = .disabled } else if $0.visualState == .disabled { $0.visualState = .rest } }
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

    public var stateRef: DateFieldState { snapshot }
    public var isMarkedInvalid: Bool { isInvalid }
    public func onEditLens(_ lens: Headless.Lens<DateFieldState>) -> Self {
        var c = self
        c.stateKeyPath = nil
        c.customLens = lens
        return c
    }
    public func onChangeHandler(_ f: Headless.Notify<DateValue?>) -> Self { onChangeTx(f.call) }
    public func onCommitHandler(_ f: Headless.Notify<DateValue?>) -> Self { onCommitTx(f.call) }
    public func onFocusChangeHandler(_ f: BoolHandler) -> Self { onFocusChange(f.call) }
    public func onKeyHandler(_ f: KeyHandler) -> Self { onKey(f.call) }
    public func container(_ frame: El<State>) -> Self { var c = self; c.slots.container = frame; return c }
    public func segmentsContainer(_ frame: El<State>) -> Self { var c = self; c.slots.segments = frame; return c }
    public func leading(_ visual: El<State>) -> Self { var c = self; c.slots.leading = visual; return c }
    public func renderSegment(_ f: @escaping (SegmentState<DateSegment>) -> El<State>) -> Self {
        var c = self; c.slots.render = f; return c
    }
    public func renderPickerButton(_ f: @escaping (PickerButtonState) -> El<State>) -> Self {
        var c = self; c.slots.pickerButton = f; return c
    }
    public func renderSeparator(_ f: @escaping (String) -> El<State>) -> Self {
        var c = self; c.slots.dateSeparator = f; return c
    }

    public func buildParts() -> (El<State>, DatePickerPopover<State>?) { buildParts(nil) }

    public func build(layer: inout [El<State>]) -> El<State> {
        let (field, popover) = buildParts()
        return popover?.buildPopover(field, layer: &layer) ?? field
    }

    public func build(_ kit: Kit, layer: inout [El<State>]) -> El<State> {
        let (field, popover) = buildParts(kit)
        return popover?.styled(kit, field, fullWidth: widthOverride == nil, layer: &layer) ?? field
    }

    private func buildParts(_ kit: Kit?) -> (El<State>, DatePickerPopover<State>?) {
        let constraints = DateConstraints.normalized(minValue, maxValue, isDateDisabledHandler)
        let spec = DateSpec(order: order, constraints: constraints, allowEmpty: allowsEmpty)
        let hasPicker = showsPicker
        let leading = (leadingIconOverride ?? !hasPicker) ? KitIcons.calendar : nil
        let disabled = visualState == .disabled
        let showInvalid = (isInvalid || snapshot.isInvalid) && !disabled
        let prefix = key ?? "date-\(snapshot.id)"
        var slots = self.slots
        if let kit {
            slots.style(kit, large: isLarge, textStyle: styleOverride, height: heightOverride, width: widthOverride,
                        plain: isPlain, state: visualState, invalid: showInvalid, picker: hasPicker, date: true,
                        icon: leading) { segment in
                segment == .year ? 36 : 22
            }
        }
        let lens = disabled ? nil : customLens ?? stateKeyPath.map { Headless.Lens($0) }
        var wire = lens.map {
            SegmentFieldWiring<State, DateFieldState>(lens: $0, onChange: onChangeHandler,
                onCommit: onCommitHandler, onKey: onKeyHandler, spec: spec, prefix: prefix, readOnly: isReadOnly)
        }
        let calendar = CalendarBinding<State, DateFieldState>(prefix: prefix, today: todayValue,
            min: constraints.min, max: constraints.max, lens: lens, labels: labelsRef)
        if hasPicker { wire?.altDown = calendar.open }
        let parts = SegmentFieldParts(slots: slots, prefix: prefix, active: snapshot.phase.activeSegment,
            invalid: showInvalid, readOnly: isReadOnly, disabled: disabled, onKey: onKeyHandler, wire: wire, labels: labelsRef)
        var strip = slots.rowElement()
        for (index, segment) in dateSegments(spec.order).enumerated() {
            if index > 0 { strip = strip.child(slots.dateSep(spec.order.separator)) }
            strip = strip.child(parts.segment(segment, snapshot.formatSegment(segment, labels: labelsRef)))
        }
        let open = hasPicker && !disabled && !isReadOnly && snapshot.isPickerOpen
        let trailing = hasPicker ? calendar.button(open: open, controls: calendar.controlsKey,
            disabled: disabled || isReadOnly, render: slots.pickerButton) : nil
        var field = parts.finish(strip, key: key, label: labelText, description: descriptionText,
                                 trailing: trailing, onFocus: onFocusChangeHandler)
        if let kit {
            field = applyFieldShell(kit, field, plain: isPlain, state: visualState, invalid: showInvalid, focused: snapshot.isFocused)
        }
        guard hasPicker else { return (field, nil) }
        let popover = calendar.popover(snapshot, wire, open: open, label: labelText,
            placement: placementValue, firstDay: firstDayOfWeekValue, isDisabled: isDateDisabledHandler,
            typedOwner: customLens == nil)
        return (field, popover)
    }
}

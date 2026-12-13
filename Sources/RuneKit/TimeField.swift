import Foundation
import Rune

// Segmented local time input (`TimeField`) (`crates/rune-kit-core/src/controls/time_field/mod.rs`).
//
// Each editable part (hour, minute, optional second, optional AM/PM) is a focusable
// `role="spinbutton"` inside a `role="group"` field shell styled with `Kit.fieldMetrics()`.
// Supports direct digit typing with auto-advance and clamping,
// `Up`/`Down`/`PageUp`/`PageDown`/`Home`/`End` stepping, `Left`/`Right` and `Tab`/`Shift+Tab`
// segment navigation, optional `min`/`max` bounds, and accessibility
// `Increment`/`Decrement`/`SetValue` actions.
//
// A field can bind either a stored property or a derived value via Headless.Lens.

/// Segmented local time field (`role="group"` containing `role="spinbutton"` parts), styled with
/// `Kit.fieldMetrics()` (`rune_kit::TimeField`).
///
/// Supports 24-hour (`00:00`) and 12-hour (`12:00 AM`) modes, optional seconds, direct digit
/// typing with auto-advance and clamping, stepping, segment navigation, optional `min`/`max`
/// bounds, and spinbutton accessibility semantics.
///
/// Wrap in `Field` and pass `.width(nil)` for a visible form label and help text; `label(_:)`
/// and `description(_:)` are accessibility-only, matching `TextInput` and `NumberField`.
public struct TimeField<State> {
    public var key: String?
    public var snapshot: TimeFieldState
    public var stateKeyPath: WritableKeyPath<State, TimeFieldState>? {
        didSet { customLens = nil }
    }
    private var customLens: Headless.Lens<TimeFieldState>?
    private var slots = SegmentSlots<State, TimeSegment>()
    private var cycleOverride: HourCycle?
    public var cycle: HourCycle {
        get { cycleOverride ?? .h24 }
        set { cycleOverride = newValue }
    }
    public var showsSeconds: Bool = false
    public var minuteStepValue: UInt8 = 1
    public var secondStepValue: UInt8 = 1
    public var minValue: TimeValue?
    public var maxValue: TimeValue?
    public var allowsEmpty: Bool = true
    public var showsLeadingIcon: Bool = true
    public var labelText: String?
    public private(set) var labelsRef: DateLabels?

    /// Localizes segment labels, placeholders and calendar controls.
    public func labels(_ strings: DateLabels) -> Self {
        var copy = self
        copy.labelsRef = strings
        return copy
    }
    public var descriptionText: String?
    public var isLarge: Bool = false
    public var styleOverride: TextStyle?
    public var heightOverride: Float?
    public var widthOverride: Float? = 140.0
    public var isPlain: Bool = false
    public var isInvalid: Bool = false
    public var isReadOnly: Bool = false
    public var visualState: ControlVisualState = .rest
    public var onChangeHandler: ((inout State, TimeValue?, inout Tx) -> Void)?
    public var onCommitHandler: ((inout State, TimeValue?, inout Tx) -> Void)?
    public var onFocusChangeHandler: ((inout State, Bool, inout Tx) -> Void)?
    public var onKeyHandler: ((inout State, KeyEvent, inout Tx) -> Bool)?

    /// Creates a time field displaying `state`, optionally bound to `stateKeyPath`. Defaults to
    /// `.h24`, minute precision (`showSeconds(false)`), `allowEmpty(true)`, and width `140`.
    public init(
        key: String? = nil,
        _ state: TimeFieldState,
        _ stateKeyPath: WritableKeyPath<State, TimeFieldState>? = nil
    ) {
        self.key = key
        self.snapshot = state
        self.stateKeyPath = stateKeyPath
    }

    /// Creates a time field bound to `stateKeyPath`, snapshotting its current value from `appState`.
    public init(
        key: String? = nil,
        _ stateKeyPath: WritableKeyPath<State, TimeFieldState>,
        in appState: State
    ) {
        self.key = key
        self.snapshot = appState[keyPath: stateKeyPath]
        self.stateKeyPath = stateKeyPath
    }

    /// Sets an explicit key prefix for this field and its inner segments (`"{key}-hour"`,
    /// `"{key}-minute"`, `"{key}-second"`, `"{key}-period"`).
    public func key(_ key: String) -> TimeField<State> {
        var copy = self; copy.key = key; return copy
    }

    /// Sets the 12-hour or 24-hour display and entry cycle (defaults to the kit clock). Switching cycles
    /// preserves the underlying `TimeValue`.
    public func hourCycle(_ cycle: HourCycle) -> TimeField<State> {
        var copy = self; copy.cycle = cycle; return copy
    }

    /// Shorthand for selecting 12-hour (`true`) vs 24-hour (`false`) mode.
    public func hour12(_ use12Hour: Bool) -> TimeField<State> {
        var copy = self; copy.cycle = use12Hour ? .h12 : .h24; return copy
    }

    /// Shows or hides the seconds segment (`HH:MM:SS`). Default `false`.
    public func showSeconds(_ show: Bool) -> TimeField<State> {
        var copy = self; copy.showsSeconds = show; return copy
    }

    /// Sets the minute increment used by `Up`/`Down` stepping (clamped to `1...59`, default `1`).
    public func minuteStep(_ step: UInt8) -> TimeField<State> {
        var copy = self; copy.minuteStepValue = step; return copy
    }

    /// Sets the second increment used by `Up`/`Down` stepping (clamped to `1...59`, default `1`).
    public func secondStep(_ step: UInt8) -> TimeField<State> {
        var copy = self; copy.secondStepValue = step; return copy
    }

    /// Sets the inclusive minimum valid time.
    public func min(_ min: TimeValue) -> TimeField<State> {
        var copy = self; copy.minValue = min; return copy
    }

    /// Sets the inclusive maximum valid time.
    public func max(_ max: TimeValue) -> TimeField<State> {
        var copy = self; copy.maxValue = max; return copy
    }

    /// Sets both inclusive minimum and maximum time bounds.
    public func range(_ range: ClosedRange<TimeValue>) -> TimeField<State> {
        var copy = self
        copy.minValue = range.lowerBound
        copy.maxValue = range.upperBound
        return copy
    }

    /// Whether clearing a segment produces `nil` (default `true`). When `false`, committing an
    /// incomplete field restores the last accepted time.
    public func allowEmpty(_ allow: Bool) -> TimeField<State> {
        var copy = self; copy.allowsEmpty = allow; return copy
    }

    /// Shows or hides the leading clock icon (default `true`).
    public func leadingIcon(_ show: Bool) -> TimeField<State> {
        var copy = self; copy.showsLeadingIcon = show; return copy
    }

    /// Accessible name for the outer `group` (not drawn; wrap in `Field` for a visible label).
    public func label(_ label: String) -> TimeField<State> {
        var copy = self; copy.labelText = label; return copy
    }

    /// Accessible description for the outer `group` (not drawn).
    public func description(_ description: String) -> TimeField<State> {
        var copy = self; copy.descriptionText = description; return copy
    }

    /// Uses the large field height (`FieldMetrics.largeHeight`, 32 pt by default).
    public func large(_ on: Bool = true) -> TimeField<State> {
        var copy = self; copy.isLarge = on; return copy
    }

    /// Overrides the segment text style (defaults to `k.ty.uiCompact`).
    public func textStyle(_ style: TextStyle) -> TimeField<State> {
        var copy = self; copy.styleOverride = style; return copy
    }

    /// Overrides the box height in points (clamped to at least the text style's line height).
    public func height(_ points: Float) -> TimeField<State> {
        var copy = self; copy.heightOverride = Swift.max(points, 1.0); return copy
    }

    /// Width in points (default `140`); pass `nil` to fill the parent.
    public func width(_ width: Float?) -> TimeField<State> {
        var copy = self; copy.widthOverride = width; return copy
    }

    /// Borderless appearance with no fill, shadow, hover tint, or focus outline.
    public func plain(_ on: Bool = true) -> TimeField<State> {
        var copy = self; copy.isPlain = on; return copy
    }

    /// Marks the field invalid in addition to internal out-of-range validation.
    public func invalid(_ invalid: Bool = true) -> TimeField<State> {
        var copy = self; copy.isInvalid = invalid; return copy
    }

    /// Keeps focus and navigation while refusing digit typing, stepping, clearing, and assistive
    /// `SetValue`.
    public func readOnly(_ readOnly: Bool = true) -> TimeField<State> {
        var copy = self; copy.isReadOnly = readOnly; return copy
    }

    /// Forces a visual state for galleries and stories (`.rest` uses live interaction).
    public func state(_ s: ControlVisualState) -> TimeField<State> {
        var copy = self; copy.visualState = s; return copy
    }

    /// Disables the field, dimming it and stripping all input and assistive handlers.
    public func disabled(_ d: Bool = true) -> TimeField<State> {
        var copy = self
        if d { copy.visualState = .disabled }
        else if copy.visualState == .disabled { copy.visualState = .rest }
        return copy
    }

    /// Binds this field to its `TimeFieldState` in the application state.
    public func onEdit(_ stateKeyPath: WritableKeyPath<State, TimeFieldState>) -> TimeField<State> {
        var copy = self; copy.stateKeyPath = stateKeyPath; return copy
    }

    /// Called whenever the accepted `TimeValue` changes.
    public func onChange(_ f: @escaping (inout State, TimeValue?) -> Void) -> TimeField<State> {
        onChangeTx { s, v, _ in f(&s, v) }
    }

    /// `onChange(_:)` with access to `Tx`.
    public func onChangeTx(_ f: @escaping (inout State, TimeValue?, inout Tx) -> Void) -> TimeField<State> {
        var copy = self; copy.onChangeHandler = f; return copy
    }

    /// Called when the user commits a value via Enter, blur, stepping, or assistive `SetValue`.
    public func onCommit(_ f: @escaping (inout State, TimeValue?) -> Void) -> TimeField<State> {
        onCommitTx { s, v, _ in f(&s, v) }
    }

    /// `onCommit(_:)` with access to `Tx`.
    public func onCommitTx(_ f: @escaping (inout State, TimeValue?, inout Tx) -> Void) -> TimeField<State> {
        var copy = self; copy.onCommitHandler = f; return copy
    }

    /// Called with `true` when focus enters the field and `false` when focus leaves it.
    public func onFocusChange(_ f: @escaping (inout State, Bool, inout Tx) -> Void) -> TimeField<State> {
        var copy = self; copy.onFocusChangeHandler = f; return copy
    }

    /// Intercepts keys while any segment inside the field has focus (`El.onKey`).
    public func onKey(_ f: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> TimeField<State> {
        var copy = self; copy.onKeyHandler = f; return copy
    }

    public var stateRef: TimeFieldState { snapshot }
    public var isMarkedInvalid: Bool { isInvalid }
    public func onEditLens(_ lens: Headless.Lens<TimeFieldState>) -> Self {
        var c = self
        c.stateKeyPath = nil
        c.customLens = lens
        return c
    }
    public func onChangeHandler(_ f: Headless.Notify<TimeValue?>) -> Self { onChangeTx(f.call) }
    public func onCommitHandler(_ f: Headless.Notify<TimeValue?>) -> Self { onCommitTx(f.call) }
    public func onFocusChangeHandler(_ f: BoolHandler) -> Self { onFocusChange(f.call) }
    public func onKeyHandler(_ f: KeyHandler) -> Self { onKey(f.call) }
    public func container(_ frame: El<State>) -> Self { var c = self; c.slots.container = frame; return c }
    public func segmentsContainer(_ frame: El<State>) -> Self { var c = self; c.slots.segments = frame; return c }
    public func leading(_ visual: El<State>) -> Self { var c = self; c.slots.leading = visual; return c }
    public func renderSegment(_ f: @escaping (SegmentState<TimeSegment>) -> El<State>) -> Self {
        var c = self; c.slots.render = f; return c
    }
    public func trailing(_ visual: El<State>) -> Self { var c = self; c.slots.trailing = visual; return c }
    public func renderSeparator(_ f: @escaping (TimeSeparator) -> El<State>) -> Self {
        var c = self; c.slots.timeSeparator = f; return c
    }

    /// Render a headless field using the supplied slots.
    public func build() -> El<State> { buildField(nil) }

    public func build(_ kit: Kit) -> El<State> { buildField(kit) }

    private func buildField(_ kit: Kit?) -> El<State> {
        let spec = TimeSpec.normalized(cycleOverride ?? kit?.hourCycle() ?? .h24,
                                       showSeconds: showsSeconds, minuteStep: minuteStepValue,
                                       secondStep: secondStepValue, min: minValue, max: maxValue, allowEmpty: allowsEmpty)
        let leading = showsLeadingIcon ? KitIcons.clock : nil
        let hasPicker = false
        let disabled = visualState == .disabled
        let showInvalid = (isInvalid || snapshot.isInvalid) && !disabled
        let prefix = key ?? "time-\(snapshot.id)"
        var slots = self.slots
        if let kit {
            slots.style(kit, large: isLarge, textStyle: styleOverride, height: heightOverride, width: widthOverride,
                        plain: isPlain, state: visualState, invalid: showInvalid, picker: hasPicker, date: false,
                        icon: leading) { segment in
                segment == .period ? 28 : 22
            }
        }
        let lens = disabled ? nil : customLens ?? stateKeyPath.map { Headless.Lens($0) }
        let wire = lens.map {
            SegmentFieldWiring<State, TimeFieldState>(lens: $0, onChange: onChangeHandler,
                onCommit: onCommitHandler, onKey: onKeyHandler, spec: spec, prefix: prefix, readOnly: isReadOnly)
        }
        let parts = SegmentFieldParts(slots: slots, prefix: prefix, active: snapshot.phase.activeSegment,
            invalid: showInvalid, readOnly: isReadOnly, disabled: disabled, onKey: onKeyHandler, wire: wire, labels: labelsRef)
        var strip = slots.rowElement()
        for (index, segment) in timeSegments(spec.cycle, showSeconds: spec.showSeconds).enumerated() {
            if index > 0 { strip = strip.child(slots.timeSep(segment)) }
            let format = snapshot.formatSegment(segment, spec.cycle, typing: snapshot.phase.typingFor(segment), labels: labelsRef)
            strip = strip.child(parts.segment(segment, format))
        }
        var field = parts.finish(strip, key: key, label: labelText, description: descriptionText,
                                 trailing: slots.trailing, onFocus: onFocusChangeHandler)
        if let kit {
            field = applyFieldShell(kit, field, plain: isPlain, state: visualState, invalid: showInvalid, focused: snapshot.isFocused)
        }
        return field
    }
}

internal func timeFieldKeyText(_ key: Key) -> String? {
    switch key {
    case .text(let t): return t
    case .space: return " "
    default: return nil
    }
}

/// True when any of the command/control/option/logo modifiers is held.
internal func timeFieldHasCommandMods(_ mods: Mods) -> Bool {
    mods.cmd || mods.ctrl || mods.alt || mods.logo
}

import Foundation
import Rune

// Segmented local time input (`TimeField`) (`crates/rune-kit/src/controls/time_field/mod.rs`,
// upstream 0e48b55fc + 0f417b4a3).
//
// Each editable part (hour, minute, optional second, optional AM/PM) is a focusable
// `role="spinbutton"` inside a `role="group"` field shell styled with `Kit.fieldMetrics()`.
// Supports direct digit typing with auto-advance and clamping,
// `Up`/`Down`/`PageUp`/`PageDown`/`Home`/`End` stepping, `Left`/`Right` and `Tab`/`Shift+Tab`
// segment navigation, optional `min`/`max` bounds, and accessibility
// `Increment`/`Decrement`/`SetValue` actions.
//
// Upstream's type-erased `bind.rs` (`Bind`, `Erased`, `LensFn`) exists only to avoid Rust
// monomorphization; the Swift port is generic over `State` and binds through `WritableKeyPath`.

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
    public var stateKeyPath: WritableKeyPath<State, TimeFieldState>?
    public var cycle: HourCycle = .h24
    public var showsSeconds: Bool = false
    public var minuteStepValue: UInt8 = 1
    public var secondStepValue: UInt8 = 1
    public var minValue: TimeValue?
    public var maxValue: TimeValue?
    public var allowsEmpty: Bool = true
    public var showsLeadingIcon: Bool = true
    public var labelText: String?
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

    /// Sets the 12-hour or 24-hour display and entry cycle (default `.h24`). Switching cycles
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

    /// Builds the segmented time field element using semantic tokens from `k`.
    public func build(_ k: Kit) -> El<State> {
        let disabled = visualState == .disabled
        let spec = TimeSpec.normalized(
            cycle,
            showSeconds: showsSeconds,
            minuteStep: minuteStepValue,
            secondStep: secondStepValue,
            min: minValue,
            max: maxValue,
            allowEmpty: allowsEmpty
        )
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
        let prefix = key ?? "time-\(snapshot.id)"
        let segments = timeSegments(spec.cycle, showSeconds: spec.showSeconds)

        var wire: TimeWiring<State>?
        if !disabled, let kp = stateKeyPath {
            wire = TimeWiring(
                lens: kp,
                onChange: onChangeHandler,
                onCommit: onCommitHandler,
                onKey: onKeyHandler,
                spec: spec,
                prefix: prefix,
                readOnly: isReadOnly
            )
        }

        var segRow: El<State> = row().key("segments").centerY().gap(1.0)
        for (idx, seg) in segments.enumerated() {
            if idx > 0 {
                switch seg {
                case .minute, .second:
                    segRow = segRow.child(segmentSeparator(k, ":", style, disabled: disabled))
                case .period:
                    segRow = segRow.child(el().w(4.0).a11yHidden())
                case .hour:
                    break
                }
            }
            let fmt = snapshot.formatSegment(seg, spec.cycle, typing: snapshot.phase.typingFor(seg))
            let active = !disabled && snapshot.phase.activeSegment == seg
            let minWidth: Float = seg == .period ? 28.0 : 22.0
            var segEl: El<State> = buildSegment(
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
                segEl = w.bindSegment(segEl, seg)
            }
            segRow = segRow.child(segEl)
        }

        var boxEl: El<State> = row()
            .role(.group)
            .h(height)
            .px(m.paddingX)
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
        if showsLeadingIcon {
            boxEl = boxEl.child(segmentLeadingIcon(k, KitIcons.clock, size: 14.0))
        }
        boxEl = boxEl.child(segRow)

        if let w = wire {
            boxEl = w.bindContainer(boxEl, onFocusChange: onFocusChangeHandler)
        }

        return applyFieldShell(k, boxEl, plain: isPlain, state: visualState, invalid: showInvalid, focused: snapshot.isFocused)
    }
}

/// Event wiring for `TimeField` segments and container (upstream `TimeWiring`).
internal struct TimeWiring<State> {
    let lens: WritableKeyPath<State, TimeFieldState>
    let onChange: ((inout State, TimeValue?, inout Tx) -> Void)?
    let onCommit: ((inout State, TimeValue?, inout Tx) -> Void)?
    let onKey: ((inout State, KeyEvent, inout Tx) -> Bool)?
    let spec: TimeSpec
    let prefix: String
    let readOnly: Bool

    private static func notify(
        _ s: inout State,
        _ tx: inout Tx,
        _ changed: TimeValue??,
        _ committed: TimeValue?,
        _ onChange: ((inout State, TimeValue?, inout Tx) -> Void)?,
        _ onCommit: ((inout State, TimeValue?, inout Tx) -> Void)?
    ) {
        if let v = changed, let cb = onChange {
            cb(&s, v, &tx)
        }
        if let cb = onCommit {
            cb(&s, committed, &tx)
        }
    }

    func bindContainer(_ e: El<State>, onFocusChange: ((inout State, Bool, inout Tx) -> Void)?) -> El<State> {
        let firstKey = segKey(prefix, TimeSegment.hour.keySuffix)
        let lens = self.lens
        let prefix = self.prefix
        let onChange = self.onChange
        let onCommit = self.onCommit
        let spec = self.spec
        let readOnly = self.readOnly
        return e.hit()
            .onClick { s, tx in
                let target = s[keyPath: lens].phase.activeSegment.map { segKey(prefix, $0.keySuffix) } ?? firstKey
                tx.focus(target, focusVisible: false)
            }
            .role(.group)
            .onFocusWithinChange { s, within, tx in
                if !within {
                    let effects = stepEdit(&s[keyPath: lens].phase, .fieldBlurred)
                    if !readOnly && !effects.isEmpty {
                        let (changed, committed) = s[keyPath: lens].commit(spec)
                        TimeWiring.notify(&s, &tx, changed, committed, onChange, onCommit)
                    }
                }
                onFocusChange?(&s, within, &tx)
            }
    }

    func bindSegment(_ e: El<State>, _ seg: TimeSegment) -> El<State> {
        let lens = self.lens
        let onChange = self.onChange
        let onCommit = self.onCommit
        let onKey = self.onKey
        let spec = self.spec
        let prefix = self.prefix
        let readOnly = self.readOnly

        var out = e.onFocusChange { s, focused, _ in
            stepEdit(&s[keyPath: lens].phase, focused ? .segmentFocused(seg) : .segmentBlurred(seg))
        }
        out = out.onKey { s, ev, tx in
            if let hook = onKey, hook(&s, ev, &tx) {
                return true
            }
            return handleTimeKey(&s, ev, &tx, seg, lens, onChange, onCommit, spec, prefix, readOnly)
        }

        if !readOnly {
            out = out.onStep { s, delta, tx in
                let (changed, committed) = s[keyPath: lens].applyStepAndClamp(seg, Int32(clamping: delta), spec)
                TimeWiring.notify(&s, &tx, changed, committed, onChange, onCommit)
            }
            out = out.onStepLimit { s, toMax, tx in
                let (changed, committed) = s[keyPath: lens].applyLimitAndClamp(seg, toMax: toMax, spec)
                TimeWiring.notify(&s, &tx, changed, committed, onChange, onCommit)
            }
            if seg != .period {
                out = out.onSetValue { s, target, tx in
                    if let (changed, committed) = s[keyPath: lens].applyA11ySet(seg, target, spec) {
                        TimeWiring.notify(&s, &tx, changed, committed, onChange, onCommit)
                    }
                }
            }
        }
        return out
    }
}

/// Text carried by a `.text` key, with `.space` mapped to `" "` (upstream `Key::Text(" ")`).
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

private func handleTimeKey<State>(
    _ s: inout State,
    _ ev: KeyEvent,
    _ tx: inout Tx,
    _ seg: TimeSegment,
    _ lens: WritableKeyPath<State, TimeFieldState>,
    _ onChange: ((inout State, TimeValue?, inout Tx) -> Void)?,
    _ onCommit: ((inout State, TimeValue?, inout Tx) -> Void)?,
    _ spec: TimeSpec,
    _ prefix: String,
    _ readOnly: Bool
) -> Bool {
    if timeFieldHasCommandMods(ev.mods) {
        return false
    }
    let segs = timeSegments(spec.cycle, showSeconds: spec.showSeconds)
    let rtl = tx.keyDirection() == .rtl
    func notify(_ s: inout State, _ tx: inout Tx, _ changed: TimeValue??, _ committed: TimeValue?) {
        if let v = changed, let cb = onChange {
            cb(&s, v, &tx)
        }
        if let cb = onCommit {
            cb(&s, committed, &tx)
        }
    }
    switch ev.key {
    case .arrowLeft:
        if let next = segmentNeighbor(segs, seg, rtl ? 1 : -1) {
            tx.focus(segKey(prefix, next.keySuffix), focusVisible: true)
        }
        return true
    case .arrowRight:
        if let next = segmentNeighbor(segs, seg, rtl ? -1 : 1) {
            tx.focus(segKey(prefix, next.keySuffix), focusVisible: true)
        }
        return true
    case .arrowUp, .arrowDown, .pageUp, .pageDown:
        if readOnly {
            return true
        }
        let delta: Int32
        switch ev.key {
        case .arrowUp: delta = 1
        case .arrowDown: delta = -1
        case .pageUp: delta = 10
        case .pageDown: delta = -10
        default: delta = 0
        }
        let (changed, committed) = s[keyPath: lens].applyStepAndClamp(seg, delta, spec)
        notify(&s, &tx, changed, committed)
        return true
    case .home, .end:
        if readOnly {
            return true
        }
        let (changed, committed) = s[keyPath: lens].applyLimitAndClamp(seg, toMax: ev.key == .end, spec)
        notify(&s, &tx, changed, committed)
        return true
    case .backspace, .delete:
        if readOnly {
            return true
        }
        stepEdit(&s[keyPath: lens].phase, .settled(seg))
        s[keyPath: lens].clearSegment(seg, allowEmpty: spec.allowEmpty, spec.cycle)
        let changed = s[keyPath: lens].syncAfterEdit(spec)
        if let v = changed, let cb = onChange {
            cb(&s, v, &tx)
        }
        return true
    case .enter:
        if readOnly {
            return false
        }
        let (changed, committed) = s[keyPath: lens].commit(spec)
        notify(&s, &tx, changed, committed)
        return true
    case .text, .space:
        // Swift delivers the space bar as `Key.space`; upstream sees it as `Key::Text(" ")`.
        let txt = timeFieldKeyText(ev.key) ?? ""
        if txt == ":" {
            if let next = segmentNeighbor(segs, seg, 1) {
                tx.focus(segKey(prefix, next.keySuffix), focusVisible: true)
            }
            return true
        }
        if readOnly {
            return false
        }
        if seg == .period {
            let nextPm: Bool?
            switch txt.first {
            case "a", "A": nextPm = false
            case "p", "P": nextPm = true
            case " ": nextPm = !(s[keyPath: lens].pm ?? false)
            default: nextPm = nil
            }
            guard let isPm = nextPm else { return false }
            stepEdit(&s[keyPath: lens].phase, .settled(seg))
            s[keyPath: lens].setPeriod(isPm)
            s[keyPath: lens].clampSlotsToBounds(spec)
            let changed = s[keyPath: lens].syncAfterEdit(spec)
            if let v = changed, let cb = onChange {
                cb(&s, v, &tx)
            }
            return true
        }
        guard txt.utf8.count == 1, let ch = txt.first, ch.isASCII, let digit = ch.wholeNumberValue else {
            return false
        }
        let (lo, hi, zeroToMax): (UInt32, UInt32, Bool)
        switch (seg, spec.cycle) {
        case (.hour, .h24): (lo, hi, zeroToMax) = (0, 23, false)
        case (.hour, .h12): (lo, hi, zeroToMax) = (1, 12, true)
        default: (lo, hi, zeroToMax) = (0, 59, false)
        }
        let effects = stepEdit(
            &s[keyPath: lens].phase,
            .digit(segment: seg, digit: UInt32(digit), maxDigits: 2, min: lo, max: hi, zeroToMax: zeroToMax)
        )
        for eff in effects {
            if case .applyDigit(let segment, let value, let advance) = eff {
                s[keyPath: lens].applySegmentNumber(segment, value, spec.cycle)
                let changed = s[keyPath: lens].syncAfterEdit(spec)
                if let v = changed, let cb = onChange {
                    cb(&s, v, &tx)
                }
                if advance, let next = segmentNeighbor(segs, segment, 1) {
                    tx.focus(segKey(prefix, next.keySuffix), focusVisible: true)
                }
            }
        }
        return true
    default:
        return false
    }
}

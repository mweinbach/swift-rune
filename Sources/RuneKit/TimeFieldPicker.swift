import Foundation
import Rune

// Built-in `DatePicker` `Popover` wiring for `DateTimeField.buildWithPicker`
// (`crates/rune-kit/src/controls/time_field/picker.rs`, upstream 0f417b4a3).

internal struct DtPickerConfig {
    var popoverKey: String
    var calendarKey: String
    var pickerBtnKey: String
    var label: String?
    var placement: Placement
    var today: DateValue?
    var firstDayOfWeek: Weekday
    var isDateDisabled: DisabledDateFn?
    var spec: DateTimeSpec
    var open: Bool
    var fullWidth: Bool
}

internal struct DtPickerHooks<State> {
    var lens: WritableKeyPath<State, DateTimeFieldState>
    var onChange: ((inout State, DateTimeValue?, inout Tx) -> Void)?
    var onCommit: ((inout State, DateTimeValue?, inout Tx) -> Void)?
}

/// Trailing calendar trigger button (`role="button"`, `aria-haspopup="dialog"`).
internal func dtBuildPickerButton<State>(
    _ k: Kit,
    key: String,
    height: Float,
    open: Bool,
    controls: String?,
    disabled: Bool,
    toggle: ((inout State, inout Tx) -> Void)?
) -> El<State> {
    let btnSide = Swift.min(Swift.max(height - 6.0, 18.0), 24.0)
    let iconColor = disabled ? k.c.iconFaint : k.c.iconMuted
    var btn: El<State> = row()
        .key(key)
        .role(.button)
        .label("Choose date")
        .hasPopup(.dialog)
        .expanded(open)
        .size(btnSide, btnSide)
        .center()
        .rounded(k.radius.sm)
        .child(icon(KitIcons.calendar, size: 14.0).color(iconColor))
        .disabled(disabled)
    if let ctrl = controls, !ctrl.isEmpty {
        btn = btn.controls(ctrl)
    }
    if !disabled {
        btn = k.interactive(btn.focusable(true).hit())
        if let toggle {
            btn = btn.onClick { s, tx in toggle(&s, &tx) }
        }
    }
    return btn
}

/// Opens (anchored at the current date, `today`, or the default anchor) or closes the built-in
/// calendar popover, moving focus to the anchor day or back to the trigger button.
internal func dtMakeToggleHandler<State>(
    lens: WritableKeyPath<State, DateTimeFieldState>,
    calendarKey: String,
    pickerBtnKey: String,
    today: DateValue?,
    minDate: DateValue?,
    maxDate: DateValue?
) -> (inout State, inout Tx) -> Void {
    return { s, tx in
        if s[keyPath: lens].isPickerOpen {
            s[keyPath: lens].closePicker()
            tx.focus(pickerBtnKey, focusVisible: true)
        } else {
            let date = s[keyPath: lens].date
            let anchor = s[keyPath: lens].popover.open(date, today: today, min: minDate, max: maxDate)
            tx.focus(dayKey(calendarKey, anchor), focusVisible: true)
        }
    }
}

internal func dtWrapWithPickerPopover<State>(
    _ k: Kit,
    _ fieldEl: El<State>,
    _ state: DateTimeFieldState,
    _ cfg: DtPickerConfig,
    _ hooks: DtPickerHooks<State>?,
    layer: inout [El<State>]
) -> El<State> {
    let popoverLabel: String
    if let l = cfg.label, !l.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        popoverLabel = l
    } else {
        popoverLabel = "Choose date"
    }
    var popover = Popover<State>(cfg.popoverKey)
        .trigger(fieldEl)
        .label(popoverLabel)
        .placement(cfg.placement)
        .padding(8.0)
        .open(cfg.open)

    if let h = hooks {
        let lens = h.lens
        let btnKey = cfg.pickerBtnKey
        popover = popover.onCloseTx { s, tx in
            s[keyPath: lens].closePicker()
            tx.focus(btnKey, focusVisible: true)
        }
    }

    if cfg.open, let pickerState = state.picker {
        let minDate = cfg.spec.min?.date
        let maxDate = cfg.spec.max?.date
        let pickerEl: El<State>
        if let h = hooks {
            let lens = h.lens
            let onChange = h.onChange
            let onCommit = h.onCommit
            let btnKey = cfg.pickerBtnKey
            let spec = cfg.spec
            let lensOpt: WritableKeyPath<State, DatePickerState?> = lens.appending(path: \DateTimeFieldState.picker)
            let onSelect: (inout State, DateValue, inout Tx) -> Void = { s, picked, tx in
                let prev = s[keyPath: lens].value
                s[keyPath: lens].setDate(picked)
                if spec.isBounded, let dt = s[keyPath: lens].assembled(spec) {
                    let clamped = spec.clamp(dt)
                    s[keyPath: lens].syncSlots(from: clamped)
                    s[keyPath: lens].setValue(clamped)
                }
                let next = s[keyPath: lens].value
                s[keyPath: lens].closePicker()
                tx.focus(btnKey, focusVisible: true)
                if next != prev, let cb = onChange {
                    cb(&s, next, &tx)
                }
                if let cb = onCommit {
                    cb(&s, next, &tx)
                }
            }
            let onEscape: (inout State, inout Tx) -> Void = { s, tx in
                s[keyPath: lens].closePicker()
                tx.focus(btnKey, focusVisible: true)
            }
            pickerEl = DatePicker<State>(
                erased: pickerState,
                key: cfg.calendarKey,
                label: popoverLabel,
                today: cfg.today,
                min: minDate,
                max: maxDate,
                firstDayOfWeek: cfg.firstDayOfWeek,
                isDisabled: cfg.isDateDisabled,
                lens: lensOpt,
                onSelect: onSelect,
                onEscape: onEscape
            ).build(k)
        } else {
            pickerEl = DatePicker<State>(
                erased: pickerState,
                key: cfg.calendarKey,
                label: popoverLabel,
                today: cfg.today,
                min: minDate,
                max: maxDate,
                firstDayOfWeek: cfg.firstDayOfWeek,
                isDisabled: cfg.isDateDisabled,
                lens: nil,
                onSelect: nil,
                onEscape: nil
            ).build(k)
        }
        popover = popover.child(pickerEl)
    }

    let out = popover.build(kit: k, layer: &layer)
    return cfg.fullWidth ? out.wFull() : out
}

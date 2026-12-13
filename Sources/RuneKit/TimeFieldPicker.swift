import Rune

/// Calendar content and dismissal hooks for a segmented field. A host can
/// render the picker in its own layer or use the default headless popover.
public struct DatePickerPopover<State> {
    public let popoverKey: String
    public let calendarKey: String
    public let pickerButtonKey: String
    public let label: String
    public let placement: Placement
    public let isOpen: Bool
    public let closeTxHandler: TxHandler?
    var picker: DatePicker<State>?
    let typedOwner: Bool

    /// Direct callbacks require a concrete owner. For an erased lens use
    /// closeTxHandler or dismiss(_:escape:) to preserve its StateAccess.
    public var closeHandler: ((inout State, inout Tx) -> Void)? {
        guard typedOwner, let closeTxHandler else { return nil }
        return closeTxHandler.call
    }

    public mutating func takePicker() -> DatePicker<State>? {
        defer { picker = nil }
        return picker
    }

    public func dismiss(_ scrimKey: String, escape: Bool) -> Dismiss<State>? {
        guard let closeTxHandler else { return nil }
        return escape ? .nonModalHandler(scrimKey, closeTxHandler) : .outsideOnlyHandler(scrimKey, closeTxHandler)
    }

    public func buildPopover(
        _ trigger: El<State>, content: El<State>? = nil, layer: inout [El<State>]
    ) -> El<State> {
        var pop = Headless.Popover<State>(popoverKey).trigger(trigger).label(label)
            .placement(placement).modal(false).open(isOpen)
        if let closeTxHandler { pop = pop.onCloseHandler(closeTxHandler) }
        if isOpen, let body = content ?? picker?.build() { pop = pop.content(body) }
        return pop.build(layer: &layer)
    }

    func styled(_ kit: Kit, _ trigger: El<State>, fullWidth: Bool, layer: inout [El<State>]) -> El<State> {
        var pop = Popover<State>(popoverKey).trigger(trigger).label(label).placement(placement).padding(8).open(isOpen)
        if let closeTxHandler { pop = pop.onCloseTx(closeTxHandler.call) }
        if let picker { pop = pop.child(picker.build(kit)) }
        let result = pop.build(kit: kit, layer: &layer)
        return fullWidth ? result.wFull() : result
    }
}

protocol PickerEditor: SegmentEditor {
    var popover: DatePopoverPhase { get set }
    var picker: DatePickerState? { get set }
    var anchorDate: DateValue? { get }
    mutating func pickDate(_ picked: DateValue, _ spec: Spec) -> FieldCommit<Value>
}

extension DateFieldState: PickerEditor {
    var anchorDate: DateValue? { value }
    mutating func pickDate(_ picked: DateValue, _ spec: DateSpec) -> FieldCommit<DateValue> {
        let before = value
        setValue(picked)
        return (before == picked ? nil : .some(picked), picked)
    }
}

extension DateTimeFieldState: PickerEditor {
    var anchorDate: DateValue? { date }
    mutating func pickDate(_ picked: DateValue, _ spec: DateTimeSpec) -> FieldCommit<DateTimeValue> {
        let before = value
        setDate(picked)
        if spec.isBounded, let assembled = assembled(spec) {
            let clamped = spec.clamp(assembled)
            syncSlots(from: clamped)
            setValue(clamped)
        }
        return (before == value ? nil : .some(value), value)
    }
}

struct CalendarBinding<State, Model: PickerEditor> {
    let prefix: String
    let today: DateValue?
    let min: DateValue?
    let max: DateValue?
    let lens: Headless.Lens<Model>?
    let labels: DateLabels?

    var popoverKey: String { segKey(prefix, "popover") }
    var calendarKey: String { segKey(prefix, "calendar") }
    var buttonKey: String { segKey(prefix, "picker") }
    var controlsKey: String { segKey(popoverKey, "content") }

    func open(_ state: inout State, _ tx: inout Tx) {
        guard let lens else { return }
        let anchor = lens.update(&state) { model in
            let selected = model.anchorDate
            return model.popover.open(selected, today: today, min: min, max: max)
        }
        tx.focus(dayKey(calendarKey, anchor), focusVisible: true)
    }

    func close(_ state: inout State, _ tx: inout Tx) {
        guard let lens else { return }
        lens.update(&state) { $0.popover.close() }
        tx.focus(buttonKey, focusVisible: true)
    }

    func toggle(_ state: inout State, _ tx: inout Tx) {
        if lens?.value(state).popover.isOpen == true { close(&state, &tx) }
        else { open(&state, &tx) }
    }

    func button(
        open: Bool, controls: String?, disabled: Bool,
        render: ((PickerButtonState) -> El<State>)?,
        customToggle: ((inout State, inout Tx) -> Void)? = nil
    ) -> El<State> {
        let controls = controls.flatMap { $0.isEmpty ? nil : $0 }
        let info = PickerButtonState(key: buttonKey, open: open, disabled: disabled, controls: controls)
        var result = render?(info) ?? row().child(text("...").unselectable().a11yHidden())
        result = result.key(buttonKey).role(.button).hasPopup(.dialog)
            .expanded(open).disabled(disabled)
        if result.a11yLabel.flatMap(kitNonblank) == nil {
            result = result.label(labels?.chooseDateLabel ?? "Choose date")
        }
        if let controls { result = result.controls(controls) }
        if !disabled {
            result = result.focusable().hit()
            if let customToggle { result = result.onPress(customToggle) }
            else if lens != nil { result = result.onPress(toggle) }
        }
        return result
    }

    func popover(
        _ model: Model, _ wire: SegmentFieldWiring<State, Model>?, open: Bool, label: String?,
        placement: Placement, firstDay: Weekday, isDisabled: DisabledDateFn?, typedOwner: Bool
    ) -> DatePickerPopover<State> {
        let title = label.flatMap(kitNonblank) ?? labels?.chooseDateLabel ?? "Choose date"
        let onClose = lens == nil ? nil : TxHandler(close)
        var picker: DatePicker<State>?
        if open, let snapshot = model.picker {
            var content = DatePicker<State>(key: calendarKey, snapshot).label(title).firstDayOfWeek(firstDay)
            if let labels { content = content.labels(labels) }
            content.todayValue = today
            content.minValue = min
            content.maxValue = max
            content.isDisabledHandler = isDisabled
            if let wire, let lens {
                let key = buttonKey
                content = content.onEditOptLens(lens.appending(\Model.picker)).onEscape(close)
                    .onSelectTx { state, picked, tx in
                        let result = lens.update(&state) { field in
                            let result = field.pickDate(picked, wire.spec)
                            field.popover.close()
                            return result
                        }
                        tx.focus(key, focusVisible: true)
                        if let changed = result.changed { wire.onChange?(&state, changed, &tx) }
                        wire.onCommit?(&state, result.committed, &tx)
                    }
            }
            picker = content
        }
        return DatePickerPopover(popoverKey: popoverKey, calendarKey: calendarKey, pickerButtonKey: buttonKey,
                                 label: title, placement: placement, isOpen: open, closeTxHandler: onClose,
                                 picker: picker, typedOwner: typedOwner)
    }
}

func styledCalendarButton<State>(_ kit: Kit, height: Float, disabled: Bool) -> El<State> {
    let side = min(max(height - 6, kit.textSize(18)), kit.textSize(24))
    let color = disabled ? kit.c.iconFaint : kit.c.iconMuted
    let button: El<State> = row().size(side, side).center().rounded(kit.radius.sm)
        .child(icon(KitIcons.calendar, size: kit.textSize(14)).color(color))
    return disabled ? button : kit.interactive(button)
}

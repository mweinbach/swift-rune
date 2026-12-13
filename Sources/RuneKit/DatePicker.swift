import Foundation
import Rune

// Calendar date picker (`DatePicker`) (`crates/rune-kit-core/src/controls/date_picker/mod.rs`).
//
// `DatePicker` renders a proleptic Gregorian month grid (`role="grid"` with
// `role="columnheader"` weekdays and `role="gridcell"` days) with previous/next month and year
// navigation, keyboard arrow / `PageUp` / `PageDown` / `Home` / `End` / `Enter` / `Space` /
// `Escape` handling, `today` indicator (`aria-current="date"`), selected state, `min`/`max`
// bounds, custom disabled-date predicates, and configurable first day of week.

private let datePickerCellW: Float = 32.0
private let datePickerCellH: Float = 28.0
private let datePickerCellGap: Float = 2.0
private func datePickerGridW(_ kit: Kit) -> Float {
    kit.textSize(datePickerCellW) * 7 + datePickerCellGap * 6
}

/// Standalone month-grid calendar widget (`role="grid"` with `role="gridcell"` day cells)
/// (`rune_kit::DatePicker`).
///
/// Embed directly in a panel or open inside a `Popover` (as `DateField` and `DateTimeField`
/// do). Supports mouse selection and full keyboard navigation: `Left`/`Right` move by day,
/// `Up`/`Down` by week, `PageUp`/`PageDown` by month, `Shift+PageUp`/`Shift+PageDown` by year,
/// `Home`/`End` to start/end of week, `Enter`/`Space` to select, and `Escape` to dismiss.
public struct DatePicker<State> {
    public var key: String?
    public var snapshot: DatePickerState
    /// Optional lens to the bound picker state (`nil` while a popover-embedded picker is closed).
    internal var lens: Headless.OptionalLens<DatePickerState>?
    internal var slots = CalendarSlots<State>()
    public var labelText: String?
    public private(set) var labelsRef: DateLabels?
    public var onSelectRangeHandler: ((inout State, DateRange, inout Tx) -> Void)?
    public var onRangeAnchorHandler: ((inout State, DateValue, inout Tx) -> Void)?
    public var todayValue: DateValue?
    public var minValue: DateValue?
    public var maxValue: DateValue?
    public var firstDayOfWeekValue: Weekday = .sunday
    public var isDisabledHandler: DisabledDateFn?
    public var visualState: ControlVisualState = .rest
    public var onSelectHandler: ((inout State, DateValue, inout Tx) -> Void)?
    public var onEscapeHandler: ((inout State, inout Tx) -> Void)?

    /// Creates a month calendar displaying `state`, optionally bound to `stateKeyPath`.
    public init(
        key: String? = nil,
        _ state: DatePickerState,
        _ stateKeyPath: WritableKeyPath<State, DatePickerState>? = nil
    ) {
        self.key = key
        self.snapshot = state
        self.lens = stateKeyPath.map { .init($0.appending(path: \DatePickerState.optionalSelf)) }
    }

    /// Creates a month calendar bound to `stateKeyPath`, snapshotting its current value from `appState`.
    public init(
        key: String? = nil,
        _ stateKeyPath: WritableKeyPath<State, DatePickerState>,
        in appState: State
    ) {
        self.init(key: key, appState[keyPath: stateKeyPath], stateKeyPath)
    }

    private func with(_ f: (inout DatePicker<State>) -> Void) -> DatePicker<State> {
        var copy = self
        f(&copy)
        return copy
    }

    /// Sets an explicit key prefix for this calendar and its controls (`"{key}-prev-year"`,
    /// `"{key}-prev-month"`, `"{key}-heading"`, `"{key}-next-month"`, `"{key}-next-year"`,
    /// `"{key}-grid"`, and `"{key}-day-YYYY-MM-DD"`).
    public func key(_ key: String) -> DatePicker<State> { with { $0.key = key } }

    /// Accessible name for the calendar grid (defaults to `"Calendar, <Month YYYY>"`).
    public func label(_ label: String) -> DatePicker<State> { with { $0.labelText = label } }

    /// Highlights `date` as today and marks its cell with `aria-current="date"`.
    public func today(_ date: DateValue) -> DatePicker<State> { with { $0.todayValue = date } }

    /// Sets the inclusive minimum selectable date.
    public func min(_ min: DateValue) -> DatePicker<State> { with { $0.minValue = min } }

    /// Sets the inclusive maximum selectable date.
    public func max(_ max: DateValue) -> DatePicker<State> { with { $0.maxValue = max } }

    /// Sets both inclusive minimum and maximum selectable dates.
    public func range(_ range: ClosedRange<DateValue>) -> DatePicker<State> {
        with {
            $0.minValue = range.lowerBound
            $0.maxValue = range.upperBound
        }
    }

    /// Sets the first column weekday (default `.sunday`).
    public func firstDayOfWeek(_ day: Weekday) -> DatePicker<State> { with { $0.firstDayOfWeekValue = day } }

    /// Marks dates matching `f` as disabled (non-selectable, dimmed, `aria-disabled="true"`).
    public func isDisabled(_ f: @escaping DisabledDateFn) -> DatePicker<State> { with { $0.isDisabledHandler = f } }

    /// Forces a visual state for galleries and stories (`.rest` uses live interaction).
    public func state(_ s: ControlVisualState) -> DatePicker<State> { with { $0.visualState = s } }

    /// Disables the entire calendar, dimming it and stripping all interaction handlers.
    public func disabled(_ d: Bool = true) -> DatePicker<State> {
        with { if d { $0.visualState = .disabled } else if $0.visualState == .disabled { $0.visualState = .rest } }
    }

    /// Binds this calendar to its `DatePickerState` in the application state.
    public func onEdit(_ stateKeyPath: WritableKeyPath<State, DatePickerState>) -> DatePicker<State> {
        onEditLens(.init(stateKeyPath))
    }

    /// Called when the user selects an enabled date via click, `Enter`, or `Space`.
    public func onSelect(_ f: @escaping (inout State, DateValue) -> Void) -> DatePicker<State> {
        onSelectTx { s, d, _ in f(&s, d) }
    }

    /// `onSelect(_:)` with access to `Tx`.
    public func onSelectTx(_ f: @escaping (inout State, DateValue, inout Tx) -> Void) -> DatePicker<State> {
        with { $0.onSelectHandler = f }
    }

    /// Called when the user presses `Escape` while a calendar cell has focus.
    public func onEscape(_ f: @escaping (inout State, inout Tx) -> Void) -> DatePicker<State> {
        with { $0.onEscapeHandler = f }
    }

    /// Supplies both the displayed calendar text and the accessible names.
    public func labels(_ labels: DateLabels) -> Self { with { $0.labelsRef = labels } }

    public func onSelectRange(_ f: @escaping (inout State, DateRange) -> Void) -> Self {
        onSelectRangeTx { state, range, _ in f(&state, range) }
    }

    public func onSelectRangeTx(_ f: @escaping (inout State, DateRange, inout Tx) -> Void) -> Self {
        with { $0.onSelectRangeHandler = f }
    }

    public func onRangeAnchor(_ f: @escaping (inout State, DateValue) -> Void) -> Self {
        onRangeAnchorTx { state, date, _ in f(&state, date) }
    }

    public func onRangeAnchorTx(_ f: @escaping (inout State, DateValue, inout Tx) -> Void) -> Self {
        with { $0.onRangeAnchorHandler = f }
    }

    /// Builds the calendar element using semantic tokens from `k`.
    public func build(_ k: Kit) -> El<State> {
        let disabled = visualState == .disabled
        var picker = self
        let strings = labelsRef
        picker.slots.root = slots.root ?? col().w(datePickerGridW(k)).gap(6).opacity(disabled ? 0.5 : 1)
        picker.slots.header = slots.header ?? row().wFull().centerY().gap(2)
        picker.slots.weekdays = slots.weekdays ?? row().gap(datePickerCellGap)
        picker.slots.grid = slots.grid ?? col().gap(datePickerCellGap)
        picker.slots.weekRow = slots.weekRow ?? { _ in row().gap(datePickerCellGap) }
        picker.slots.emptyCell = slots.emptyCell ?? { el().size(k.textSize(datePickerCellW), k.textSize(datePickerCellH)) }
        picker.slots.weekday = slots.weekday ?? { info in
            row().size(k.textSize(datePickerCellW), k.textSize(22)).center()
                .child(text(strings?.weekdayShort(info.weekday) ?? info.weekday.shortName).font(k.ty.smallMedium).color(k.c.textMuted).unselectable().a11yHidden())
        }
        picker.slots.heading = slots.heading ?? { month in
            row().grow().shrink().minW(0).center()
                .child(text(strings?.monthTitle(month) ?? month.title).font(k.ty.uiMedium).color(k.c.textStrong).unselectable())
        }
        picker.slots.nav = slots.nav ?? { info in
            let glyph: SVGIcon
            switch info.action {
            case .prevYear: glyph = KitIcons.chevronsLeft
            case .prevMonth: glyph = KitIcons.chevronLeft
            case .nextMonth: glyph = KitIcons.chevronRightThin
            case .nextYear: glyph = KitIcons.chevronsRight
            }
            let color = info.active ? k.c.iconMuted : k.c.iconFaint
            let button: El<State> = row().size(k.textSize(24), k.textSize(24)).center().rounded(k.radius.sm).child(icon(glyph, size: k.textSize(14)).color(color))
            return info.active ? k.interactive(button) : button.opacity(0.45)
        }
        picker.slots.day = slots.day ?? { datePickerDayCell(k, $0) }
        return picker.build()
    }
}

private func datePickerDayCell<State>(_ k: Kit, _ info: CalendarDayState) -> El<State> {
    let c = k.c
    let day = info.day, dayDisabled = info.dayDisabled, widgetDisabled = info.widgetDisabled
    var cell: El<State> = row().size(k.textSize(datePickerCellW), k.textSize(datePickerCellH)).center()
    let radius = k.radius.sm
    switch info.rangeRole {
    case .start: cell = cell.corners(radius, 0, 0, radius)
    case .middle: break
    case .end: cell = cell.corners(0, radius, radius, 0)
    case .none, .single: cell = cell.rounded(radius)
    }
    let fg: Color
    let font: TextStyle
    if dayDisabled {
        if info.rangeRole == .middle {
            cell = cell.bg(k.alpha(c.bgContrast, info.rangePreview ? 0.05 : 0.08))
        }
        cell = cell.opacity(0.45)
        (fg, font) = (c.textFaint, k.ty.uiCompact)
    } else if info.rangeRole == .middle {
        cell = cell.bg(k.alpha(c.bgContrast, info.rangePreview ? 0.08 : 0.14))
        if info.today { cell = cell.border(1, c.borderFocus) }
        if !widgetDisabled { cell = cell.hover(c.hover).press(c.pressed) }
        fg = info.today ? c.textStrong : (day.inMonth ? c.textBase : c.textFaint)
        font = info.today ? k.ty.uiMedium : k.ty.uiCompact
    } else if info.rangeRole.isEndpoint && info.rangePreview && !info.selected {
        cell = cell.bg(k.alpha(c.bgContrast, 0.24)).border(1, c.borderFocus)
        if !widgetDisabled { cell = cell.hover(c.hover).press(c.pressed) }
        (fg, font) = (c.textStrong, k.ty.uiMedium)
    } else if info.rangeRole.isEndpoint || info.selected {
        cell = cell.bg(c.bgContrast)
        if !widgetDisabled {
            cell = cell
                .hover(k.on(c.contrastHover, backdrop: c.bgContrast))
                .press(k.on(c.contrastPressed, backdrop: c.bgContrast))
        }
        (fg, font) = (c.textContrast, k.ty.uiMedium)
    } else if info.today {
        cell = cell.border(1.0, c.borderFocus)
        if !widgetDisabled {
            cell = cell.hover(c.hover).press(c.pressed)
        }
        (fg, font) = (c.textStrong, k.ty.uiMedium)
    } else if !day.inMonth {
        if !widgetDisabled {
            cell = cell.hover(c.hover).press(c.pressed)
        }
        (fg, font) = (c.textFaint, k.ty.uiCompact)
    } else {
        if !widgetDisabled {
            cell = cell.hover(c.hover).press(c.pressed)
        }
        (fg, font) = (c.textBase, k.ty.uiCompact)
    }

    if !widgetDisabled { cell = cell.focusRing(2, offset: 1, c.borderFocus) }
    return cell.child(text("\(day.date.day)").font(font).color(fg).unselectable().a11yHidden())
}

/// Event wiring for `DatePicker` navigation buttons and day cells (upstream `PickerWiring`).
internal struct PickerWiring<State> {
    let lens: Headless.OptionalLens<DatePickerState>
    let onSelect: ((inout State, DateValue, inout Tx) -> Void)?
    let onEscape: ((inout State, inout Tx) -> Void)?
    let firstDayOfWeek: Weekday
    let constraints: DateConstraints
    let prefix: String
    let rangeMode: Bool
    let labels: DateLabels?
    let onSelectRange: ((inout State, DateRange, inout Tx) -> Void)?
    let onRangeAnchor: ((inout State, DateValue, inout Tx) -> Void)?

    func dispatch(_ s: inout State, _ tx: inout Tx, _ event: DatePickerEvent) {
        guard let effects = lens.update(&s, {
            $0?.stepWithConstraints(event, firstDayOfWeek: firstDayOfWeek, constraints: constraints)
        }) else { return }
        for eff in effects {
            switch eff {
            case .focusDate(let d):
                tx.focus(dayKey(prefix, d), focusVisible: true)
            case .selected(let d):
                onSelect?(&s, d, &tx)
            case .rangeAnchor(let date):
                let name = labels?.dayLabel(date) ?? date.fullLabel
                tx.announce("Range start \(name). Select end date.", .polite)
                onRangeAnchor?(&s, date, &tx)
            case .rangeSelected(let range):
                tx.announce(range.announcement(labels ?? DateLabels()), .polite)
                onSelectRange?(&s, range, &tx)
            case .rangeCancelled:
                tx.announce("Cancelled range selection", .polite)
            case .dismiss:
                onEscape?(&s, &tx)
            }
        }
    }

    func bindNav(_ e: El<State>, _ event: DatePickerEvent) -> El<State> {
        let w = self
        return e.onPress { s, tx in w.dispatch(&s, &tx, event) }
    }

    func bindDay(_ e: El<State>, _ date: DateValue, dayDisabled: Bool) -> El<State> {
        let w = self
        var out = e.onFocusChange { s, focused, tx in
            w.dispatch(&s, &tx, focused ? .cellFocused(date) : .cellBlurred(date))
        }
        out = out.onKey { s, ev, tx in
            handlePickerKey(w, &s, ev, &tx, date)
        }
        if !dayDisabled {
            if rangeMode {
                out = out.chainOnPointerMoveLocalHandler(.init { (s: inout State, _, tx) in
                    guard let range = w.lens.value(s)?.rangeState else { return }
                    guard range.isSelecting, range.hovered != date else {
                        tx.liveOnly()
                        return
                    }
                    w.dispatch(&s, &tx, .cellHovered(date))
                }).chainOnHoverChangeHandler(.init { (s: inout State, inside, tx) in
                    guard !inside, w.lens.value(s)?.rangeState.hovered == date else {
                        tx.liveOnly()
                        return
                    }
                    w.dispatch(&s, &tx, .cellUnhovered(date))
                })
            }
            out = out.onPress { s, tx in
                w.dispatch(&s, &tx, .select(date))
            }
        }
        return out
    }
}

private func handlePickerKey<State>(
    _ w: PickerWiring<State>,
    _ s: inout State,
    _ ev: KeyEvent,
    _ tx: inout Tx,
    _ cellDate: DateValue
) -> Bool {
    guard let event = pickerKeyEvent(ev, direction: tx.keyDirection(), cellDate: cellDate) else { return false }
    w.dispatch(&s, &tx, event)
    return true
}

/// Maps one calendar grid key event. Physical arrow keys respect writing direction.
public func pickerKeyEvent(_ ev: KeyEvent, direction: Direction, cellDate: DateValue) -> DatePickerEvent? {
    guard !timeFieldHasCommandMods(ev.mods) else { return nil }
    let rtl = direction == .rtl
    let event: DatePickerEvent
    switch ev.key {
    case .arrowLeft: event = .moveDays(rtl ? 1 : -1)
    case .arrowRight: event = .moveDays(rtl ? -1 : 1)
    case .arrowUp: event = .moveDays(-7)
    case .arrowDown: event = .moveDays(7)
    case .pageUp: event = ev.mods.shift ? .moveYears(delta: -1, focusCell: true) : .moveMonths(delta: -1, focusCell: true)
    case .pageDown: event = ev.mods.shift ? .moveYears(delta: 1, focusCell: true) : .moveMonths(delta: 1, focusCell: true)
    case .home: event = .startOfWeek
    case .end: event = .endOfWeek
    case .enter: event = .select(cellDate)
    case .space: event = .select(cellDate)
    case .text(let t) where t == " ": event = .select(cellDate)
    case .escape: event = .escape
    default: return nil
    }
    return event
}

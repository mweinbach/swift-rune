import Foundation
import Rune

// Calendar date picker (`DatePicker`) (`crates/rune-kit/src/controls/date_picker/mod.rs`,
// upstream 0f417b4a3).
//
// `DatePicker` renders a proleptic Gregorian month grid (`role="grid"` with
// `role="columnheader"` weekdays and `role="gridcell"` days) with previous/next month and year
// navigation, keyboard arrow / `PageUp` / `PageDown` / `Home` / `End` / `Enter` / `Space` /
// `Escape` handling, `today` indicator (`aria-current="date"`), selected state, `min`/`max`
// bounds, custom disabled-date predicates, and configurable first day of week.

private let datePickerCellW: Float = 32.0
private let datePickerCellH: Float = 28.0
private let datePickerCellGap: Float = 2.0
private let datePickerGridW: Float = datePickerCellW * 7.0 + datePickerCellGap * 6.0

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
    internal var lens: WritableKeyPath<State, DatePickerState?>?
    public var labelText: String?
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
        self.lens = stateKeyPath.map { $0.appending(path: \DatePickerState.optionalSelf) }
    }

    /// Creates a month calendar bound to `stateKeyPath`, snapshotting its current value from `appState`.
    public init(
        key: String? = nil,
        _ stateKeyPath: WritableKeyPath<State, DatePickerState>,
        in appState: State
    ) {
        self.init(key: key, appState[keyPath: stateKeyPath], stateKeyPath)
    }

    /// Internal constructor used by `DateField` and `DateTimeField` to embed a calendar inside
    /// their popover (upstream `DatePicker::with_erased`).
    internal init(
        erased state: DatePickerState,
        key: String,
        label: String?,
        today: DateValue?,
        min: DateValue?,
        max: DateValue?,
        firstDayOfWeek: Weekday,
        isDisabled: DisabledDateFn?,
        lens: WritableKeyPath<State, DatePickerState?>?,
        onSelect: ((inout State, DateValue, inout Tx) -> Void)?,
        onEscape: ((inout State, inout Tx) -> Void)?
    ) {
        self.key = key
        self.snapshot = state
        self.lens = lens
        self.labelText = label
        self.todayValue = today
        self.minValue = min
        self.maxValue = max
        self.firstDayOfWeekValue = firstDayOfWeek
        self.isDisabledHandler = isDisabled
        self.onSelectHandler = onSelect
        self.onEscapeHandler = onEscape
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
        with { if d { $0.visualState = .disabled } }
    }

    /// Binds this calendar to its `DatePickerState` in the application state.
    public func onEdit(_ stateKeyPath: WritableKeyPath<State, DatePickerState>) -> DatePicker<State> {
        with { $0.lens = stateKeyPath.appending(path: \DatePickerState.optionalSelf) }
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

    /// Builds the calendar element using semantic tokens from `k`.
    public func build(_ k: Kit) -> El<State> {
        let disabled = visualState == .disabled
        let constraints = DateConstraints.normalized(minValue, maxValue, isDisabledHandler)
        let prefix = key ?? "date-picker-\(snapshot.id)"
        let month = snapshot.viewMonth
        let grid = MonthGrid.build(month, firstDayOfWeekValue)
        let roving = grid.contains(snapshot.focused) ? snapshot.focused : month.firstDay

        var wire: PickerWiring<State>?
        if !disabled, let lens {
            wire = PickerWiring(
                lens: lens,
                onSelect: onSelectHandler,
                onEscape: onEscapeHandler,
                firstDayOfWeek: firstDayOfWeekValue,
                constraints: constraints,
                prefix: prefix
            )
        }

        let header = datePickerHeader(k, prefix, month, constraints, disabled: disabled, wire: wire)
        let gridLabel: String
        if let l = labelText, !l.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            gridLabel = l
        } else {
            gridLabel = "Calendar, \(month.title)"
        }

        var weekdayRow: El<State> = row().key("\(prefix)-weekdays").role(.row).rowIndex(1).gap(datePickerCellGap)
        for (colIdx, wd) in grid.weekdays.enumerated() {
            weekdayRow = weekdayRow.child(
                row()
                    .key("\(prefix)-wd-\(colIdx)")
                    .role(.columnHeader)
                    .label(wd.fullName)
                    .rowIndex(1)
                    .columnIndex(colIdx + 1)
                    .size(datePickerCellW, 22.0)
                    .center()
                    .child(text(wd.shortName).font(k.ty.smallMedium).color(k.c.textMuted).unselectable().a11yHidden())
            )
        }

        var gridCol: El<State> = col()
            .key("\(prefix)-grid")
            .role(.grid)
            .label(gridLabel)
            .rowCount(7)
            .columnCount(7)
            .gap(datePickerCellGap)
            .child(weekdayRow)

        for (weekIdx, week) in grid.weeks.enumerated() {
            let a11yRow = weekIdx + 2
            var weekRow: El<State> = row()
                .key("\(prefix)-week-\(weekIdx)")
                .role(.row)
                .rowIndex(a11yRow)
                .gap(datePickerCellGap)
            for (colIdx, cell) in week.enumerated() {
                guard let day = cell else {
                    weekRow = weekRow.child(el().size(datePickerCellW, datePickerCellH).a11yHidden())
                    continue
                }
                let isSelected = snapshot.selected == day.date
                let isToday = todayValue == day.date
                let dayDisabled = constraints.isDisabled(day.date)
                let isRoving = day.date == roving
                var cellEl: El<State> = datePickerDayCell(
                    k,
                    prefix,
                    day,
                    a11yRow: a11yRow,
                    a11yCol: colIdx + 1,
                    isSelected: isSelected,
                    isToday: isToday,
                    dayDisabled: dayDisabled,
                    widgetDisabled: disabled,
                    isRoving: isRoving
                )
                if let w = wire {
                    cellEl = w.bindDay(cellEl, day.date, dayDisabled: dayDisabled)
                }
                weekRow = weekRow.child(cellEl)
            }
            gridCol = gridCol.child(weekRow)
        }

        var root: El<State> = col()
            .key(prefix)
            .w(datePickerGridW)
            .gap(6.0)
            .disabled(disabled)
            .child(header)
            .child(gridCol)
        if disabled {
            root = root.opacity(0.5)
        }
        return root
    }
}

private func datePickerHeader<State>(
    _ k: Kit,
    _ prefix: String,
    _ month: CalendarMonth,
    _ constraints: DateConstraints,
    disabled: Bool,
    wire: PickerWiring<State>?
) -> El<State> {
    func navBtn(_ suffix: String, _ glyph: SVGIcon, _ label: String, _ enabled: Bool, _ ev: DatePickerEvent) -> El<State> {
        let active = enabled && !disabled
        let color = active ? k.c.iconMuted : k.c.iconFaint
        var btn: El<State> = row()
            .key("\(prefix)-\(suffix)")
            .role(.button)
            .label(label)
            .size(24.0, 24.0)
            .center()
            .rounded(k.radius.sm)
            .disabled(!active)
            .child(icon(glyph, size: 14.0).color(color))
        if active {
            btn = k.interactive(btn.focusable(true).hit())
            if let w = wire {
                btn = w.bindNav(btn, ev)
            }
        } else {
            btn = btn.opacity(0.45)
        }
        return btn
    }

    let prevYear = navBtn("prev-year", KitIcons.chevronsLeft, "Previous year", constraints.canGoPrevYear(month), .moveYears(delta: -1, focusCell: false))
    let prevMonth = navBtn("prev-month", KitIcons.chevronLeft, "Previous month", constraints.canGoPrevMonth(month), .moveMonths(delta: -1, focusCell: false))
    let nextMonth = navBtn("next-month", KitIcons.chevronRightThin, "Next month", constraints.canGoNextMonth(month), .moveMonths(delta: 1, focusCell: false))
    let nextYear = navBtn("next-year", KitIcons.chevronsRight, "Next year", constraints.canGoNextYear(month), .moveYears(delta: 1, focusCell: false))

    let heading: El<State> = row()
        .key("\(prefix)-heading")
        .grow(1.0)
        .shrink(1.0)
        .minW(0.0)
        .center()
        .liveRegion(.polite)
        .child(text(month.title).font(k.ty.uiMedium).color(k.c.textStrong).unselectable())

    return row()
        .key("\(prefix)-header")
        .wFull()
        .centerY()
        .gap(2.0)
        .child(prevYear)
        .child(prevMonth)
        .child(heading)
        .child(nextMonth)
        .child(nextYear)
}

private func datePickerDayCell<State>(
    _ k: Kit,
    _ prefix: String,
    _ day: CalendarDay,
    a11yRow: Int,
    a11yCol: Int,
    isSelected: Bool,
    isToday: Bool,
    dayDisabled: Bool,
    widgetDisabled: Bool,
    isRoving: Bool
) -> El<State> {
    let c = k.c
    var cell: El<State> = row()
        .key(dayKey(prefix, day.date))
        .role(.gridCell)
        .label(day.date.fullLabel)
        .rowIndex(a11yRow)
        .columnIndex(a11yCol)
        // Upstream marks the selected day with `focus_selected(is_selected)`. In the Swift Runtime
        // `focusSelected` also moves keyboard focus onto any newly mounted selected node
        // (`checkFocusAndRevealSelected`), which would yank focus back to the selected day when
        // paging months by keyboard. `itemSelected` carries the same selected state to
        // `ElementInfo.itemSelected` / accessibility without the focus steal.
        // TODO(s5-kit api): switch back to `.focusSelected(isSelected)` once the core Runtime
        // matches upstream (no focus steal for re-mounted selected nodes outside focus groups).
        .itemSelected(isSelected)
        .size(datePickerCellW, datePickerCellH)
        .center()
        .rounded(k.radius.sm)

    if isToday {
        cell = cell.current(.date)
    }

    let fg: Color
    let font: TextStyle
    if isSelected && !dayDisabled {
        cell = cell.bg(c.bgContrast)
        if !widgetDisabled {
            cell = cell
                .hover(k.on(c.contrastHover, backdrop: c.bgContrast))
                .press(k.on(c.contrastPressed, backdrop: c.bgContrast))
        }
        (fg, font) = (c.textContrast, k.ty.uiMedium)
    } else if dayDisabled {
        cell = cell.opacity(0.45)
        (fg, font) = (c.textFaint, k.ty.uiCompact)
    } else if isToday {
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

    if widgetDisabled {
        cell = cell.disabled(true)
    } else {
        cell = cell
            .focusable(true)
            .tabIndex(isRoving ? 0 : -1)
            .focusRing(2.0, offset: 1.0, c.borderFocus)
        if dayDisabled {
            cell = cell.ariaDisabled(true)
        } else {
            cell = cell.hit()
        }
    }

    return cell.child(text("\(day.date.day)").font(font).color(fg).unselectable().a11yHidden())
}

/// Event wiring for `DatePicker` navigation buttons and day cells (upstream `PickerWiring`).
internal struct PickerWiring<State> {
    let lens: WritableKeyPath<State, DatePickerState?>
    let onSelect: ((inout State, DateValue, inout Tx) -> Void)?
    let onEscape: ((inout State, inout Tx) -> Void)?
    let firstDayOfWeek: Weekday
    let constraints: DateConstraints
    let prefix: String

    func dispatch(_ s: inout State, _ tx: inout Tx, _ event: DatePickerEvent) {
        guard var st = s[keyPath: lens] else { return }
        let effects = st.stepWithConstraints(event, firstDayOfWeek: firstDayOfWeek, constraints: constraints)
        s[keyPath: lens] = st
        for eff in effects {
            switch eff {
            case .focusDate(let d):
                tx.focus(dayKey(prefix, d), focusVisible: true)
            case .selected(let d):
                onSelect?(&s, d, &tx)
            case .dismiss:
                onEscape?(&s, &tx)
            }
        }
    }

    func bindNav(_ e: El<State>, _ event: DatePickerEvent) -> El<State> {
        let w = self
        return e.onClick { s, tx in w.dispatch(&s, &tx, event) }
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
            out = out.onClick { s, tx in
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
    if timeFieldHasCommandMods(ev.mods) {
        return false
    }
    let rtl = tx.keyDirection() == .rtl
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
    default: return false
    }
    w.dispatch(&s, &tx, event)
    return true
}

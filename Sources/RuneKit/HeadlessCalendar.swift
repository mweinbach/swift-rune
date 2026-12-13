import Rune

public extension Headless {
    typealias DatePicker<State> = RuneKit.DatePicker<State>
}

public enum CalendarNavAction: Sendable, Hashable, CaseIterable {
    case prevYear, prevMonth, nextMonth, nextYear
    public var keySuffix: String {
        switch self {
        case .prevYear: "prev-year"
        case .prevMonth: "prev-month"
        case .nextMonth: "next-month"
        case .nextYear: "next-year"
        }
    }
    public var label: String {
        switch self {
        case .prevYear: "Previous year"
        case .prevMonth: "Previous month"
        case .nextMonth: "Next month"
        case .nextYear: "Next year"
        }
    }
    public var defaultText: String {
        switch self {
        case .prevYear: "<<"
        case .prevMonth: "<"
        case .nextMonth: ">"
        case .nextYear: ">>"
        }
    }
    var event: DatePickerEvent {
        switch self {
        case .prevYear: .moveYears(delta: -1, focusCell: false)
        case .prevMonth: .moveMonths(delta: -1, focusCell: false)
        case .nextMonth: .moveMonths(delta: 1, focusCell: false)
        case .nextYear: .moveYears(delta: 1, focusCell: false)
        }
    }
}

public struct CalendarNavState: Sendable, Equatable {
    public let action: CalendarNavAction
    public let label: String
    public let enabled: Bool
    public let widgetDisabled: Bool
    public var active: Bool { enabled && !widgetDisabled }
}

public struct CalendarWeekdayState: Sendable, Equatable {
    public let weekday: Weekday
    public let colIndex: Int
    public var ariaColIndex: Int { colIndex + 1 }
}

public struct CalendarDayState: Sendable, Equatable {
    public let day: CalendarDay
    public let rowIndex: Int
    public let columnIndex: Int
    public let selected: Bool
    public let today: Bool
    public let dayDisabled: Bool
    public let widgetDisabled: Bool
    public let roving: Bool
    public let rangeRole: RangeRole
    public let rangePreview: Bool

    public var inRange: Bool { rangeRole.isInRange }
    public var isRangeStart: Bool { rangeRole.isStart }
    public var isRangeEnd: Bool { rangeRole.isEnd }
}

struct CalendarSlots<State> {
    var root: El<State>?
    var header: El<State>?
    var weekdays: El<State>?
    var grid: El<State>?
    var weekRow: ((Int) -> El<State>)?
    var nav: ((CalendarNavState) -> El<State>)?
    var heading: ((CalendarMonth) -> El<State>)?
    var weekday: ((CalendarWeekdayState) -> El<State>)?
    var day: ((CalendarDayState) -> El<State>)?
    var emptyCell: (() -> El<State>)?
}

public extension DatePicker {
    func onEditOpt(_ path: WritableKeyPath<State, DatePickerState?>) -> Self {
        onEditOptLens(.init(path))
    }
    func onEditOptLens(_ lens: Headless.OptionalLens<DatePickerState>) -> Self {
        var c = self; c.lens = lens; return c
    }
    func onEditLens(_ lens: Headless.Lens<DatePickerState>) -> Self {
        onEditOptLens(lens.appending(\DatePickerState.optionalSelf))
    }
    func onSelectHandler(_ handler: Headless.Notify<DateValue>) -> Self { onSelectTx(handler.call) }
    func onSelectRangeHandler(_ handler: Headless.Notify<DateRange>) -> Self { onSelectRangeTx(handler.call) }
    func onRangeAnchorHandler(_ handler: Headless.Notify<DateValue>) -> Self { onRangeAnchorTx(handler.call) }
    func onEscapeHandler(_ handler: TxHandler) -> Self { onEscape(handler.call) }
    func rootContainer(_ root: El<State>) -> Self { var c = self; c.slots.root = root; return c }
    func headerContainer(_ header: El<State>) -> Self { var c = self; c.slots.header = header; return c }
    func gridContainer(_ grid: El<State>) -> Self { var c = self; c.slots.grid = grid; return c }
    func weekdaysRow(_ row: El<State>) -> Self { var c = self; c.slots.weekdays = row; return c }
    func renderWeekRow(_ f: @escaping (Int) -> El<State>) -> Self { var c = self; c.slots.weekRow = f; return c }
    func renderNav(_ f: @escaping (CalendarNavState) -> El<State>) -> Self { var c = self; c.slots.nav = f; return c }
    func renderHeading(_ f: @escaping (CalendarMonth) -> El<State>) -> Self { var c = self; c.slots.heading = f; return c }
    func renderWeekday(_ f: @escaping (CalendarWeekdayState) -> El<State>) -> Self { var c = self; c.slots.weekday = f; return c }
    func renderDay(_ f: @escaping (CalendarDayState) -> El<State>) -> Self { var c = self; c.slots.day = f; return c }
    func renderEmptyCell(_ f: @escaping () -> El<State>) -> Self { var c = self; c.slots.emptyCell = f; return c }

    /// The caller supplies visual slots. Grid semantics, selection, focus and
    /// keyboard routing are applied after rendering each slot.
    func build() -> El<State> {
        let disabled = visualState == .disabled
        let constraints = DateConstraints.normalized(minValue, maxValue, isDisabledHandler)
        let prefix = key ?? "date-picker-\(snapshot.id)"
        let month = snapshot.viewMonth
        let grid = MonthGrid.build(month, firstDayOfWeekValue)
        let roving = grid.contains(snapshot.focused) ? snapshot.focused : month.firstDay
        let strings = labelsRef
        let rangeMode = snapshot.isRangeMode
        var wire: PickerWiring<State>?
        if !disabled, let lens {
            wire = PickerWiring(lens: lens, onSelect: onSelectHandler, onEscape: onEscapeHandler,
                                firstDayOfWeek: firstDayOfWeekValue, constraints: constraints, prefix: prefix,
                                rangeMode: rangeMode, labels: strings, onSelectRange: onSelectRangeHandler,
                                onRangeAnchor: onRangeAnchorHandler)
        }

        func nav(_ action: CalendarNavAction, _ enabled: Bool) -> El<State> {
            let name = strings?.navLabel(action) ?? action.label
            let info = CalendarNavState(action: action, label: name, enabled: enabled, widgetDisabled: disabled)
            let visual = slots.nav?(info) ?? row().child(text(action.defaultText).unselectable().a11yHidden())
            var result = visual.key("\(prefix)-\(action.keySuffix)").role(.button).disabled(!info.active)
            if result.a11yLabel?.allSatisfy(\.isWhitespace) != false { result = result.label(name) }
            if info.active {
                result = result.focusable().hit()
                if let wire { result = wire.bindNav(result, action.event) }
            }
            return result
        }
        let headingTitle = strings?.monthTitle(month) ?? month.title
        let heading = slots.heading?(month) ?? row().child(text(headingTitle).unselectable())
        let header = (slots.header ?? row()).key("\(prefix)-header")
            .child(nav(.prevYear, constraints.canGoPrevYear(month)))
            .child(nav(.prevMonth, constraints.canGoPrevMonth(month)))
            .child(heading.key("\(prefix)-heading").liveRegion(.polite))
            .child(nav(.nextMonth, constraints.canGoNextMonth(month)))
            .child(nav(.nextYear, constraints.canGoNextYear(month)))
        var labels = (slots.weekdays ?? row()).key("\(prefix)-weekdays").role(.row).rowIndex(1)
        for (colIndex, weekday) in grid.weekdays.enumerated() {
            let info = CalendarWeekdayState(weekday: weekday, colIndex: colIndex)
            let short = strings?.weekdayShort(weekday) ?? weekday.shortName
            let visual = slots.weekday?(info) ?? row().child(text(short).unselectable().a11yHidden())
            var column = visual.key("\(prefix)-wd-\(colIndex)").role(.columnHeader)
                .rowIndex(1).columnIndex(info.ariaColIndex)
            if column.a11yLabel?.allSatisfy(\.isWhitespace) != false {
                column = column.label(strings?.weekdayFull(weekday) ?? weekday.fullName)
            }
            labels = labels.child(column)
        }
        var gridCol = (slots.grid ?? col()).key("\(prefix)-grid").role(.grid)
            .rowCount(7).columnCount(7).child(labels)
        if let labelText, !labelText.allSatisfy(\.isWhitespace) {
            gridCol = gridCol.label(labelText)
        } else if gridCol.a11yLabel?.allSatisfy(\.isWhitespace) != false {
            gridCol = gridCol.label(strings?.gridLabel(month) ?? "Calendar, \(headingTitle)")
        }
        if rangeMode {
            gridCol = gridCol.multiselectable()
            if let status = snapshot.rangeState.status(strings ?? DateLabels()) {
                gridCol = gridCol.description(status)
            }
        }
        for (weekIndex, week) in grid.weeks.enumerated() {
            let rowIndex = weekIndex + 2
            var weekRow = (slots.weekRow?(weekIndex) ?? row()).key("\(prefix)-week-\(weekIndex)").role(.row).rowIndex(rowIndex)
            for (colIndex, cell) in week.enumerated() {
                guard let day = cell else {
                    weekRow = weekRow.child((slots.emptyCell?() ?? el()).a11yHidden())
                    continue
                }
                let dayDisabled = constraints.isDisabled(day.date)
                let (role, preview) = rangeMode ? snapshot.rangeState.dayRole(day.date) : (RangeRole.none, false)
                let selected = rangeMode
                    ? !dayDisabled && snapshot.rangeState.isSelected(day.date)
                    : snapshot.selected == day.date
                let info = CalendarDayState(
                    day: day, rowIndex: rowIndex, columnIndex: colIndex + 1, selected: selected,
                    today: todayValue == day.date, dayDisabled: dayDisabled, widgetDisabled: disabled,
                    roving: roving == day.date, rangeRole: role, rangePreview: preview
                )
                let visual = slots.day?(info) ?? row().child(text(String(day.date.day)).unselectable().a11yHidden())
                // A selected day can reappear when paging. Keep arrow focus on
                // the roving day, independently of the committed selection.
                var cellEl = visual.key(dayKey(prefix, day.date)).role(.gridCell)
                    .rowIndex(rowIndex).columnIndex(info.columnIndex).itemSelected(info.selected)
                if cellEl.a11yLabel?.allSatisfy(\.isWhitespace) != false {
                    cellEl = cellEl.label(strings?.dayLabel(day.date) ?? day.date.fullLabel)
                }
                if let description = role.description(preview: preview) { cellEl = cellEl.description(description) }
                if info.today { cellEl = cellEl.current(.date) }
                if disabled { cellEl = cellEl.disabled(true) }
                else {
                    cellEl = cellEl.focusable().tabIndex(info.roving ? 0 : -1)
                    cellEl = info.dayDisabled ? cellEl.ariaDisabled(true) : cellEl.hit()
                }
                if let wire { cellEl = wire.bindDay(cellEl, day.date, dayDisabled: info.dayDisabled) }
                weekRow = weekRow.child(cellEl)
            }
            gridCol = gridCol.child(weekRow)
        }
        return (slots.root ?? col()).key(prefix).disabled(disabled).child(header).child(gridCol)
    }
}

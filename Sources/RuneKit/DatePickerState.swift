import Foundation
import Rune

// Explicit state machines for `DatePicker`, `DateField`, and the calendar popover shared with
// `DateTimeField` (`crates/rune-headless/src/date_time/picker_state.rs`).

/// Focus phase of a `DatePickerState` (`rune_kit::DatePickerPhase`).
///
/// Both cases carry the roving-tabindex `focused` date so keyboard navigation always has a
/// valid anchor day.
public enum DatePickerPhase: Sendable, Hashable {
    /// No day cell currently holds keyboard focus; `focused` is the roving Tab stop.
    case idle(focused: DateValue)
    /// The day cell for `focused` currently holds keyboard focus.
    case focused(focused: DateValue)

    /// The roving-tabindex / currently focused date.
    public var focusedDate: DateValue {
        switch self {
        case .idle(let focused), .focused(let focused): return focused
        }
    }

    /// Whether a day cell in the grid currently holds keyboard focus.
    public var isFocused: Bool {
        if case .focused = self { return true }
        return false
    }
}

/// Input events for `DatePickerState.step` (`rune_kit::DatePickerEvent`).
public enum DatePickerEvent: Sendable, Hashable {
    /// Focus arrived on a day cell.
    case cellFocused(DateValue)
    /// Focus left a day cell.
    case cellBlurred(DateValue)
    case cellHovered(DateValue)
    case cellUnhovered(DateValue)
    /// Move focused date by signed `days` (Left `-1`, Right `+1`, Up `-7`, Down `+7`).
    case moveDays(Int32)
    /// Shift the calendar by signed `delta` months (`focusCell` moves focus to the target day).
    case moveMonths(delta: Int32, focusCell: Bool)
    /// Shift the calendar by signed `delta` years (`focusCell` moves focus to the target day).
    case moveYears(delta: Int32, focusCell: Bool)
    /// Jump focused date to the first day of its week (`Home`).
    case startOfWeek
    /// Jump focused date to the last day of its week (`End`).
    case endOfWeek
    /// Attempt to select `date` (via click, `Enter`, or `Space`).
    case select(DateValue)
    /// Dismiss request (`Escape`).
    case escape
}

/// Side effects returned by `DatePickerState.step` (`rune_kit::DatePickerEffect`).
public enum DatePickerEffect: Sendable, Hashable {
    /// Move keyboard focus to the grid cell for this date.
    case focusDate(DateValue)
    /// The user selected a valid, enabled date.
    case selected(DateValue)
    case rangeAnchor(DateValue)
    case rangeSelected(DateRange)
    case rangeCancelled
    /// The user pressed Escape to dismiss the picker.
    case dismiss
}

/// State for a standalone `DatePicker` month calendar (`rune_kit::DatePickerState`).
public struct DatePickerState: Sendable, Hashable {
    public let id: UInt64
    /// The currently displayed calendar month.
    public private(set) var viewMonth: CalendarMonth
    /// The currently selected date, if any.
    public private(set) var selected: DateValue?
    /// Current focus phase.
    public private(set) var phase: DatePickerPhase
    public private(set) var selectionMode = DateSelectionMode.single
    public private(set) var rangeState = CalendarRangeState()

    /// Creates a picker initialized with `selected`. When non-nil, the displayed month and
    /// roving focus start on it; when `nil`, they start on `2026-01-01` (use
    /// `forMonth(_:_:)` or `withFocus(_:_:)` to open on a specific month/day).
    public init(_ selected: DateValue? = nil) {
        self.init(selected: selected, focused: selected ?? defaultAnchorDate)
    }

    private init(selected: DateValue?, focused: DateValue) {
        self.id = nextFieldId()
        self.viewMonth = CalendarMonth.fromDate(focused)
        self.selected = selected
        self.phase = .idle(focused: focused)
    }

    /// Creates an unselected picker displaying `year`/`month` (clamped to valid civil bounds).
    public static func forMonth(_ year: Int32, _ month: UInt8) -> DatePickerState {
        let y = clampYear(year)
        let m = Swift.min(Swift.max(month, 1), 12)
        let anchor = DateValue(y, m, 1) ?? defaultAnchorDate
        return DatePickerState(selected: nil, focused: anchor)
    }

    /// Creates a picker with `selected` and roving focus starting at `focused`.
    public static func withFocus(_ selected: DateValue?, _ focused: DateValue) -> DatePickerState {
        DatePickerState(selected: selected, focused: focused)
    }

    /// Creates an inclusive two-pick calendar initially focused on the earlier endpoint.
    public static func newRange(_ selected: DateRange? = nil) -> Self {
        let range = selected?.normalized
        return withRangeFocus(range, range?.start ?? defaultAnchorDate)
    }

    public static func forMonthRange(_ year: Int32, _ month: UInt8) -> Self {
        var result = forMonth(year, month)
        result.setSelectionMode(.range)
        return result
    }

    public static func withRangeFocus(_ selected: DateRange?, _ focused: DateValue) -> Self {
        var result = withFocus(nil, focused)
        result.selectionMode = .range
        result.rangeState = CalendarRangeState(selected)
        return result
    }

    public var isRangeMode: Bool { selectionMode == .range }
    public var selectedRange: DateRange? { rangeState.selected }
    public var rangeAnchor: DateValue? { rangeState.anchor }
    public var previewRange: DateRange? { rangeState.previewRange }
    public var activeRange: DateRange? { rangeState.activeRange }

    public mutating func setSelectionMode(_ mode: DateSelectionMode) {
        selectionMode = mode
        if mode == .single {
            rangeState.clearAnchor()
            rangeState.clearPreview()
        }
    }

    public mutating func setSelectedRange(_ range: DateRange?) {
        rangeState.setSelected(range)
        if let range = rangeState.selected { focusDate(range.start) }
    }

    public mutating func clearRangeAnchor() {
        rangeState.clearAnchor()
    }

    private mutating func updateKeyboardPreview(_ target: DateValue, _ constraints: DateConstraints) {
        guard isRangeMode, rangeState.isSelecting else { return }
        rangeState.setPreviewFocus(constraints.isDisabled(target) ? nil : target)
    }

    /// Displayed year (`1...9999`).
    public var year: Int32 { viewMonth.year }

    /// Displayed month (`1...12`).
    public var month: UInt8 { viewMonth.month }

    /// The roving-tabindex / focused date in the calendar.
    public var focused: DateValue { phase.focusedDate }

    /// Whether a day cell currently holds keyboard focus.
    public var isFocused: Bool { phase.isFocused }

    /// Programmatically sets the selected date, syncing the displayed month and focused day
    /// when non-nil.
    public mutating func setSelected(_ date: DateValue?) {
        selected = date
        if let d = date {
            viewMonth = CalendarMonth.fromDate(d)
            setFocusedDate(d)
        }
    }

    /// Navigates the displayed calendar to `year`/`month` (clamped), keeping the focused day of
    /// month clamped to the new month's length.
    public mutating func setViewMonth(_ year: Int32, _ month: UInt8) {
        let y = clampYear(year)
        let m = Swift.min(Swift.max(month, 1), 12)
        viewMonth = CalendarMonth(unchecked: y, m)
        let maxD = DateValue.daysInMonth(y, m)
        let d = Swift.min(focused.day, maxD)
        if let next = DateValue(y, m, d) {
            setFocusedDate(next)
        }
    }

    /// Moves roving focus to `date` and syncs the displayed month to contain it.
    public mutating func focusDate(_ date: DateValue) {
        viewMonth = CalendarMonth.fromDate(date)
        setFocusedDate(date)
    }

    private mutating func setFocusedDate(_ date: DateValue) {
        switch phase {
        case .idle: phase = .idle(focused: date)
        case .focused: phase = .focused(focused: date)
        }
    }

    /// Advances the calendar state machine on `event` under optional `min`/`max` bounds.
    @discardableResult
    public mutating func step(
        _ event: DatePickerEvent,
        firstDayOfWeek: Weekday,
        min: DateValue?,
        max: DateValue?
    ) -> Effects<DatePickerEffect> {
        let constraints = DateConstraints.normalized(min, max, nil)
        return stepWithConstraints(event, firstDayOfWeek: firstDayOfWeek, constraints: constraints)
    }

    private func viewAnchoredBase() -> DateValue {
        let maxD = DateValue.daysInMonth(viewMonth.year, viewMonth.month)
        let d = Swift.min(focused.day, maxD)
        return DateValue(viewMonth.year, viewMonth.month, d) ?? viewMonth.firstDay
    }

    @discardableResult
    internal mutating func stepWithConstraints(
        _ event: DatePickerEvent,
        firstDayOfWeek: Weekday,
        constraints: DateConstraints
    ) -> Effects<DatePickerEffect> {
        switch event {
        case .cellFocused(let date):
            viewMonth = CalendarMonth.fromDate(date)
            phase = .focused(focused: date)
            updateKeyboardPreview(date, constraints)
            return .none
        case .cellBlurred(let date):
            if phase == .focused(focused: date) {
                phase = .idle(focused: date)
            }
            return .none
        case .cellHovered(let date):
            if isRangeMode { rangeState.setHovered(constraints.isDisabled(date) ? nil : date) }
            return .none
        case .cellUnhovered(let date):
            if isRangeMode { rangeState.clearHovered(date) }
            return .none
        case .moveDays(let days):
            let raw = focused.addDays(days) ?? (days < 0 ? minCivilDate : maxCivilDate)
            let target = constraints.clamp(raw)
            viewMonth = CalendarMonth.fromDate(target)
            phase = .focused(focused: target)
            updateKeyboardPreview(target, constraints)
            return .one(.focusDate(target))
        case .moveMonths(let delta, let focusCell):
            let base = focusCell ? focused : viewAnchoredBase()
            let raw = base.addMonths(delta) ?? (delta < 0 ? minCivilDate : maxCivilDate)
            let target = constraints.clamp(raw)
            viewMonth = CalendarMonth.fromDate(target)
            if focusCell {
                phase = .focused(focused: target)
                updateKeyboardPreview(target, constraints)
                return .one(.focusDate(target))
            }
            setFocusedDate(target)
            if isRangeMode { rangeState.setHovered(nil) }
            return .none
        case .moveYears(let delta, let focusCell):
            let base = focusCell ? focused : viewAnchoredBase()
            let raw = base.addYears(delta) ?? (delta < 0 ? minCivilDate : maxCivilDate)
            let target = constraints.clamp(raw)
            viewMonth = CalendarMonth.fromDate(target)
            if focusCell {
                phase = .focused(focused: target)
                updateKeyboardPreview(target, constraints)
                return .one(.focusDate(target))
            }
            setFocusedDate(target)
            if isRangeMode { rangeState.setHovered(nil) }
            return .none
        case .startOfWeek:
            let target = constraints.clamp(RuneKit.startOfWeek(focused, firstDayOfWeek))
            viewMonth = CalendarMonth.fromDate(target)
            phase = .focused(focused: target)
            updateKeyboardPreview(target, constraints)
            return .one(.focusDate(target))
        case .endOfWeek:
            let target = constraints.clamp(RuneKit.endOfWeek(focused, firstDayOfWeek))
            viewMonth = CalendarMonth.fromDate(target)
            phase = .focused(focused: target)
            updateKeyboardPreview(target, constraints)
            return .one(.focusDate(target))
        case .select(let date):
            if constraints.isDisabled(date) {
                return .none
            }
            viewMonth = CalendarMonth.fromDate(date)
            phase = .focused(focused: date)
            if isRangeMode {
                if let anchor = rangeAnchor, constraints.isDisabled(anchor) { rangeState.clearAnchor() }
                if let range = rangeState.pick(date) { return .one(.rangeSelected(range)) }
                return .one(.rangeAnchor(date))
            }
            selected = date
            return .one(.selected(date))
        case .escape:
            if isRangeMode, rangeState.cancelAnchor() { return .one(.rangeCancelled) }
            return .one(.dismiss)
        }
    }

    /// Optional view of this state, used to address a standalone picker and a popover-embedded
    /// picker through one `WritableKeyPath<State, DatePickerState?>` lens (the Swift analogue of
    /// upstream's `OptLensFn<DatePickerState>`). Writing `nil` is ignored.
    internal var optionalSelf: DatePickerState? {
        get { self }
        set { if let v = newValue { self = v } }
    }
}

/// Popover phase for a field with an attached calendar picker (`DateFieldState` and
/// `DateTimeFieldState`) (`rune_kit::DatePopoverPhase`).
///
/// Only `open` carries a `DatePickerState`, so closing drops stale navigation state.
public enum DatePopoverPhase: Sendable, Hashable {
    case closed
    case open(DatePickerState)

    public static let `default`: DatePopoverPhase = .closed

    public var isOpen: Bool {
        if case .open = self { return true }
        return false
    }

    /// The open picker state; writing replaces it only while open (writes of `nil` or while
    /// closed are ignored, matching upstream `picker_mut` returning `None` when closed).
    public var picker: DatePickerState? {
        get {
            if case .open(let p) = self { return p }
            return nil
        }
        set {
            guard case .open = self, let p = newValue else { return }
            self = .open(p)
        }
    }

    @discardableResult
    internal mutating func open(
        _ selected: DateValue?,
        today: DateValue?,
        min: DateValue?,
        max: DateValue?
    ) -> DateValue {
        let constraints = DateConstraints.normalized(min, max, nil)
        let anchor = constraints.clamp(selected ?? today ?? defaultAnchorDate)
        self = .open(DatePickerState.withFocus(selected, anchor))
        return anchor
    }

    internal mutating func close() {
        self = .closed
    }
}

import Foundation
import Rune

// Pure proleptic Gregorian month-grid math and date-range constraints for `DatePicker` and
// `DateField` (`crates/rune-kit/src/controls/date_picker/calendar.rs`, upstream 0f417b4a3).

/// Predicate for disabling individual dates (for example weekends or holidays).
public typealias DisabledDateFn = (DateValue) -> Bool

/// Default reference date when an empty picker or field opens with neither a selection nor a
/// `today` value (`2026-01-01`).
internal let defaultAnchorDate: DateValue = DateValue(2026, 1, 1)!

/// Earliest representable civil date (`0001-01-01`).
internal let minCivilDate: DateValue = DateValue(dateValueMinYear, 1, 1)!

/// Latest representable civil date (`9999-12-31`).
internal let maxCivilDate: DateValue = DateValue(dateValueMaxYear, 12, 31)!

/// A validated calendar month (`year` in `1...9999`, `month` in `1...12`) (`rune_kit::CalendarMonth`).
public struct CalendarMonth: Sendable, Hashable, Comparable {
    public var year: Int32
    public var month: UInt8

    internal init(unchecked year: Int32, _ month: UInt8) {
        self.year = year
        self.month = month
    }

    /// Creates a validated `CalendarMonth`, returning `nil` if `year` is outside `1...9999` or
    /// `month` is outside `1...12`.
    public init?(_ year: Int32, _ month: UInt8) {
        guard year >= dateValueMinYear, year <= dateValueMaxYear, month >= 1, month <= 12 else { return nil }
        self.init(unchecked: year, month)
    }

    /// Creates a validated `CalendarMonth` (`CalendarMonth::new`).
    public static func new(_ year: Int32, _ month: UInt8) -> CalendarMonth? {
        CalendarMonth(year, month)
    }

    /// Returns the month containing `date`.
    public static func fromDate(_ date: DateValue) -> CalendarMonth {
        CalendarMonth(unchecked: date.year, date.month)
    }

    /// First day of this month.
    public var firstDay: DateValue {
        DateValue(year, month, 1) ?? minCivilDate
    }

    /// Last day of this month (`28...31`).
    public var lastDay: DateValue {
        DateValue(year, month, DateValue.daysInMonth(year, month)) ?? minCivilDate
    }

    /// Shifts this month by signed `delta` months, returning `nil` if the result falls outside
    /// `0001-01...9999-12`.
    public func addMonths(_ delta: Int32) -> CalendarMonth? {
        let total = Int64(year) * 12 + (Int64(month) - 1) + Int64(delta)
        let q = total / 12
        let nextYear = (total % 12 != 0 && total < 0) ? q - 1 : q
        guard nextYear >= Int64(dateValueMinYear) && nextYear <= Int64(dateValueMaxYear) else { return nil }
        let nextMonth = UInt8(total - nextYear * 12 + 1)
        return CalendarMonth(unchecked: Int32(nextYear), nextMonth)
    }

    /// Shifts this month by signed `delta` years, returning `nil` if the result falls outside
    /// `0001-01...9999-12`.
    public func addYears(_ delta: Int32) -> CalendarMonth? {
        let nextYear = Int64(year) + Int64(delta)
        guard nextYear >= Int64(dateValueMinYear) && nextYear <= Int64(dateValueMaxYear) else { return nil }
        return CalendarMonth(unchecked: Int32(nextYear), month)
    }

    /// Formatted heading such as `"April 2026"`.
    public var title: String {
        "\(DateValue.monthName(month)) \(timeFieldPad4(year))"
    }

    public static func < (lhs: CalendarMonth, rhs: CalendarMonth) -> Bool {
        (lhs.year, lhs.month) < (rhs.year, rhs.month)
    }
}

/// One cell in a `MonthGrid` (`rune_kit::CalendarDay`).
public struct CalendarDay: Sendable, Hashable {
    /// The civil date shown in this cell.
    public var date: DateValue
    /// `true` when `date` belongs to the grid's primary month; `false` for leading/trailing days
    /// from the adjacent months.
    public var inMonth: Bool

    public init(date: DateValue, inMonth: Bool) {
        self.date = date
        self.inMonth = inMonth
    }
}

/// A 6-row x 7-column calendar month matrix aligned to `firstDayOfWeek` (`rune_kit::MonthGrid`).
///
/// Using a fixed 6 weeks keeps calendar height constant when paging between months. Cells are
/// `nil` only before `0001-01-01` or after `9999-12-31`.
public struct MonthGrid: Sendable, Hashable {
    public var month: CalendarMonth
    public var firstDayOfWeek: Weekday
    /// Seven column weekdays, starting at `firstDayOfWeek`.
    public var weekdays: [Weekday]
    /// Six weeks of seven optional cells.
    public var weeks: [[CalendarDay?]]

    /// Builds the 6 x 7 calendar grid for `month` starting each week on `firstDayOfWeek`.
    public static func build(_ month: CalendarMonth, _ firstDayOfWeek: Weekday) -> MonthGrid {
        let firstIdx = firstDayOfWeek.numDaysFromSunday
        let weekdays = (0..<7).map { Weekday.fromSundayIndex(firstIdx + UInt8($0)) }

        let first = month.firstDay
        let firstWd = first.weekday.numDaysFromSunday
        let leading = Int32((firstWd + 7 - firstIdx) % 7)

        var weeks: [[CalendarDay?]] = Array(repeating: Array(repeating: nil, count: 7), count: 6)
        for row in 0..<6 {
            for col in 0..<7 {
                let offset = Int32(row * 7 + col) - leading
                if let date = first.addDays(offset) {
                    let inMonth = date.year == month.year && date.month == month.month
                    weeks[row][col] = CalendarDay(date: date, inMonth: inMonth)
                }
            }
        }
        return MonthGrid(month: month, firstDayOfWeek: firstDayOfWeek, weekdays: weekdays, weeks: weeks)
    }

    /// Returns whether `date` appears anywhere in this 6 x 7 grid.
    public func contains(_ date: DateValue) -> Bool {
        weeks.contains { week in week.contains { $0?.date == date } }
    }
}

/// First day of the week containing `date`, clamped to `0001-01-01`.
internal func startOfWeek(_ date: DateValue, _ firstDayOfWeek: Weekday) -> DateValue {
    let wd = date.weekday.numDaysFromSunday
    let start = firstDayOfWeek.numDaysFromSunday
    let offset = Int32((wd + 7 - start) % 7)
    return date.addDays(-offset) ?? minCivilDate
}

/// Last day of the week containing `date`, clamped to `9999-12-31`.
internal func endOfWeek(_ date: DateValue, _ firstDayOfWeek: Weekday) -> DateValue {
    let wd = date.weekday.numDaysFromSunday
    let start = firstDayOfWeek.numDaysFromSunday
    let offset = Int32(6 - ((wd + 7 - start) % 7))
    return date.addDays(offset) ?? maxCivilDate
}

/// Normalized inclusive `min`/`max` bounds and optional custom disabled-date predicate.
internal struct DateConstraints {
    var min: DateValue?
    var max: DateValue?
    var disabled: DisabledDateFn?

    init(min: DateValue? = nil, max: DateValue? = nil, disabled: DisabledDateFn? = nil) {
        self.min = min
        self.max = max
        self.disabled = disabled
    }

    static func normalized(_ min: DateValue?, _ max: DateValue?, _ disabled: DisabledDateFn?) -> DateConstraints {
        var lo = min
        var hi = max
        if let a = min, let b = max, a > b {
            lo = a
            hi = a
        }
        return DateConstraints(min: lo, max: hi, disabled: disabled)
    }

    var isBounded: Bool { min != nil || max != nil }

    func inBounds(_ date: DateValue) -> Bool {
        (min.map { date >= $0 } ?? true) && (max.map { date <= $0 } ?? true)
    }

    func isDisabled(_ date: DateValue) -> Bool {
        !inBounds(date) || (disabled?(date) ?? false)
    }

    func clamp(_ date: DateValue) -> DateValue {
        var out = date
        if let lo = min, out < lo { out = lo }
        if let hi = max, out > hi { out = hi }
        return out
    }

    func canGoPrevMonth(_ month: CalendarMonth) -> Bool {
        guard let prev = month.addMonths(-1) else { return false }
        return min.map { prev.lastDay >= $0 } ?? true
    }

    func canGoNextMonth(_ month: CalendarMonth) -> Bool {
        guard let next = month.addMonths(1) else { return false }
        return max.map { next.firstDay <= $0 } ?? true
    }

    func canGoPrevYear(_ month: CalendarMonth) -> Bool {
        guard let prev = month.addYears(-1) else { return false }
        return min.map { prev.lastDay >= $0 } ?? true
    }

    func canGoNextYear(_ month: CalendarMonth) -> Bool {
        guard let next = month.addYears(1) else { return false }
        return max.map { next.firstDay <= $0 } ?? true
    }
}

/// Deterministic element key for a day cell inside a calendar keyed `prefix`.
internal func dayKey(_ prefix: String, _ date: DateValue) -> String {
    "\(prefix)-day-\(timeFieldPad4(date.year))-\(timeFieldPad2(date.month))-\(timeFieldPad2(date.day))"
}

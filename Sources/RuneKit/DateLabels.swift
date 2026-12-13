import Foundation

public typealias MonthTitleFormatter = (CalendarMonth, DateLabels) -> String
public typealias DayLabelFormatter = (DateValue, DateLabels) -> String
public typealias GridLabelFormatter = (CalendarMonth, DateLabels) -> String

/// Localized strings shared by calendars, date pickers and segmented fields.
/// Month tables run from January to December and weekday tables start on
/// Sunday, independently of the first day displayed by a given calendar.
public struct DateLabels {
    private var months = [
        "January", "February", "March", "April", "May", "June",
        "July", "August", "September", "October", "November", "December",
    ]
    private var shortMonths = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    ]
    private var shortDays = ["Su", "Mo", "Tu", "We", "Th", "Fr", "Sa"]
    private var fullDays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    private var titleFormatter: MonthTitleFormatter?
    private var dayFormatter: DayLabelFormatter?
    private var gridFormatter: GridLabelFormatter?
    private var prevYearLabel = "Previous year"
    private var prevMonthLabel = "Previous month"
    private var nextMonthLabel = "Next month"
    private var nextYearLabel = "Next year"
    public private(set) var calendarLabel = "Calendar"
    public private(set) var chooseDateLabel = "Choose date"
    private var yearLabel = "Year"
    private var monthLabel = "Month"
    private var dayText = "Day"
    private var hourLabel = "Hour"
    private var minuteLabel = "Minute"
    private var secondLabel = "Second"
    private var periodLabel = "AM/PM"
    public private(set) var amLabel = "AM"
    public private(set) var pmLabel = "PM"
    public private(set) var emptyValue = "empty"
    private var yearHint = "----"
    private var monthHint = "--"
    private var dayHint = "--"
    public private(set) var timePlaceholderText = "--"

    public init() {}

    private func with(_ edit: (inout Self) -> Void) -> Self {
        var copy = self
        edit(&copy)
        return copy
    }

    public func months(_ values: [String]) -> Self {
        precondition(values.count == 12, "Expected a label for each of 12 months")
        return with { $0.months = values }
    }

    public func monthsShort(_ values: [String]) -> Self {
        precondition(values.count == 12, "Expected a label for each of 12 months")
        return with { $0.shortMonths = values }
    }

    public func weekdaysShort(_ values: [String]) -> Self {
        precondition(values.count == 7, "Expected a label for each of 7 weekdays")
        return with { $0.shortDays = values }
    }

    public func weekdaysFull(_ values: [String]) -> Self {
        precondition(values.count == 7, "Expected a label for each of 7 weekdays")
        return with { $0.fullDays = values }
    }

    public func monthTitlePattern(_ pattern: String) -> Self {
        formatMonthTitle { month, labels in
            pattern
                .replacingOccurrences(of: "{month}", with: labels.monthName(month.month))
                .replacingOccurrences(of: "{month_short}", with: labels.monthShortName(month.month))
                .replacingOccurrences(of: "{year}", with: timeFieldPad4(month.year))
        }
    }

    public func dayLabelPattern(_ pattern: String) -> Self {
        formatDayLabel { date, labels in
            pattern
                .replacingOccurrences(of: "{weekday}", with: labels.weekdayFull(date.weekday))
                .replacingOccurrences(of: "{weekday_short}", with: labels.weekdayShort(date.weekday))
                .replacingOccurrences(of: "{month}", with: labels.monthName(date.month))
                .replacingOccurrences(of: "{month_short}", with: labels.monthShortName(date.month))
                .replacingOccurrences(of: "{day}", with: String(date.day))
                .replacingOccurrences(of: "{year}", with: timeFieldPad4(date.year))
        }
    }

    public func formatMonthTitle(_ f: @escaping MonthTitleFormatter) -> Self { with { $0.titleFormatter = f } }
    public func formatDayLabel(_ f: @escaping DayLabelFormatter) -> Self { with { $0.dayFormatter = f } }
    public func formatGridLabel(_ f: @escaping GridLabelFormatter) -> Self { with { $0.gridFormatter = f } }

    public func prevYear(_ s: String) -> Self { with { $0.prevYearLabel = s } }
    public func prevMonth(_ s: String) -> Self { with { $0.prevMonthLabel = s } }
    public func nextMonth(_ s: String) -> Self { with { $0.nextMonthLabel = s } }
    public func nextYear(_ s: String) -> Self { with { $0.nextYearLabel = s } }
    public func calendar(_ s: String) -> Self { with { $0.calendarLabel = s } }
    public func chooseDate(_ s: String) -> Self { with { $0.chooseDateLabel = s } }
    public func year(_ s: String) -> Self { with { $0.yearLabel = s } }
    public func month(_ s: String) -> Self { with { $0.monthLabel = s } }
    public func day(_ s: String) -> Self { with { $0.dayText = s } }
    public func hour(_ s: String) -> Self { with { $0.hourLabel = s } }
    public func minute(_ s: String) -> Self { with { $0.minuteLabel = s } }
    public func second(_ s: String) -> Self { with { $0.secondLabel = s } }
    public func period(_ s: String) -> Self { with { $0.periodLabel = s } }
    public func am(_ s: String) -> Self { with { $0.amLabel = s } }
    public func pm(_ s: String) -> Self { with { $0.pmLabel = s } }
    public func empty(_ s: String) -> Self { with { $0.emptyValue = s } }
    public func yearPlaceholder(_ s: String) -> Self { with { $0.yearHint = s } }
    public func monthPlaceholder(_ s: String) -> Self { with { $0.monthHint = s } }
    public func dayPlaceholder(_ s: String) -> Self { with { $0.dayHint = s } }
    public func timePlaceholder(_ s: String) -> Self { with { $0.timePlaceholderText = s } }

    public func monthName(_ month: UInt8) -> String {
        (1...12).contains(month) ? months[Int(month) - 1] : ""
    }

    public func monthShortName(_ month: UInt8) -> String {
        (1...12).contains(month) ? shortMonths[Int(month) - 1] : ""
    }

    public func weekdayShort(_ day: Weekday) -> String { shortDays[Int(day.numDaysFromSunday)] }
    public func weekdayFull(_ day: Weekday) -> String { fullDays[Int(day.numDaysFromSunday)] }

    public func monthTitle(_ month: CalendarMonth) -> String {
        titleFormatter?(month, self) ?? "\(monthName(month.month)) \(timeFieldPad4(month.year))"
    }

    public func dayLabel(_ date: DateValue) -> String {
        dayFormatter?(date, self)
            ?? "\(weekdayFull(date.weekday)), \(monthName(date.month)) \(date.day), \(timeFieldPad4(date.year))"
    }

    public func gridLabel(_ month: CalendarMonth) -> String {
        gridFormatter?(month, self) ?? "\(calendarLabel), \(monthTitle(month))"
    }

    public func navLabel(_ action: CalendarNavAction) -> String {
        switch action {
        case .prevYear: prevYearLabel
        case .prevMonth: prevMonthLabel
        case .nextMonth: nextMonthLabel
        case .nextYear: nextYearLabel
        }
    }

    public func dateSegmentLabel(_ segment: DateSegment) -> String {
        switch segment {
        case .year: yearLabel
        case .month: monthLabel
        case .day: dayText
        }
    }

    public func timeSegmentLabel(_ segment: TimeSegment) -> String {
        switch segment {
        case .hour: hourLabel
        case .minute: minuteLabel
        case .second: secondLabel
        case .period: periodLabel
        }
    }

    public func dateTimeSegmentLabel(_ segment: DateTimeSegment) -> String {
        switch segment {
        case .date(let date): dateSegmentLabel(date)
        case .time(let time): timeSegmentLabel(time)
        }
    }

    public func datePlaceholder(_ segment: DateSegment) -> String {
        switch segment {
        case .year: yearHint
        case .month: monthHint
        case .day: dayHint
        }
    }
}

public extension CalendarMonth {
    func titleWith(_ labels: DateLabels) -> String { labels.monthTitle(self) }
}

public extension DateValue {
    func fullLabelWith(_ labels: DateLabels) -> String { labels.dayLabel(self) }
}

#if !RuneKitCoreOnly || RuneKitWheelPicker
import Rune

public func clampDateToRange(_ date: DateValue, min: DateValue?, max: DateValue?) -> DateValue {
    let bounded = max.map { Swift.min(date, $0) } ?? date
    return min.map { Swift.max(bounded, $0) } ?? bounded
}

private func dateWheelBounds(_ min: DateValue?, _ max: DateValue?) -> (DateValue, DateValue) {
    let lo = min ?? DateValue(DateWheelState.defaultMinYear, 1, 1)!
    let hi = max ?? DateValue(DateWheelState.defaultMaxYear, 12, 31)!
    return lo <= hi ? (lo, hi) : (hi, lo)
}

/// A linked year, month and day picker. Column changes keep the day valid in
/// the new month before applying any explicit date bounds.
public struct DateWheelState: Sendable, Equatable {
    public static let defaultMinYear: Int32 = 1900
    public static let defaultMaxYear: Int32 = 2100

    public private(set) var value: DateValue
    public var year: WheelPickerState
    public var month: WheelPickerState
    public var day: WheelPickerState

    public init(_ date: DateValue = DateValue(2000, 1, 1)!) {
        value = date
        year = (Self.defaultMinYear...Self.defaultMaxYear).contains(date.year)
            ? .at(Int(date.year - Self.defaultMinYear)) : WheelPickerState()
        month = .at(Int(date.month) - 1)
        day = .at(Int(date.day) - 1)
    }

    @discardableResult
    public mutating func setValue(
        _ date: DateValue, min: DateValue? = nil, max: DateValue? = nil, animated: Bool = false
    ) -> DateValue {
        let (lo, hi) = dateWheelBounds(min, max)
        value = clampDateToRange(date, min: lo, max: hi)
        let years = Int(hi.year - lo.year) + 1
        let days = Int(DateValue.daysInMonth(value.year, value.month))
        year.scrollToIndex(Int(value.year - lo.year), len: years, looping: false, animated: animated)
        month.scrollToIndex(Int(value.month) - 1, len: 12, looping: true, animated: animated)
        day.scrollToIndex(Int(value.day) - 1, len: days, looping: true, animated: animated)
        return value
    }

    @discardableResult
    public mutating func setYear(_ year: Int32, min: DateValue? = nil, max: DateValue? = nil) -> DateValue {
        setValue(value.withYearClamped(year), min: min, max: max)
    }

    @discardableResult
    public mutating func setMonth(_ month: UInt8, min: DateValue? = nil, max: DateValue? = nil) -> DateValue {
        setValue(value.withMonthClamped(month), min: min, max: max)
    }

    @discardableResult
    public mutating func setDay(_ day: UInt8, min: DateValue? = nil, max: DateValue? = nil) -> DateValue {
        let last = DateValue.daysInMonth(value.year, value.month)
        return setValue(value.withDay(Swift.min(last, Swift.max(1, day))) ?? value, min: min, max: max)
    }

    @discardableResult
    public mutating func poll(
        _ now: Double, min: DateValue? = nil, max: DateValue? = nil, tx: inout Tx
    ) -> DateValue? {
        let (lo, hi) = dateWheelBounds(min, max)
        let previous = value
        if let index = year.poll(now, &tx) {
            let y = lo.year + Int32(Swift.min(index, Int(hi.year - lo.year)))
            value = clampDateToRange(value.withYearClamped(y), min: lo, max: hi)
        }
        if let index = month.poll(now, &tx) {
            value = clampDateToRange(value.withMonthClamped(UInt8(index % 12) + 1), min: lo, max: hi)
        }
        let days = Int(DateValue.daysInMonth(value.year, value.month))
        if let index = day.poll(now, &tx) {
            let d = UInt8(Swift.min(index, days - 1) + 1)
            value = clampDateToRange(value.withDay(d) ?? value, min: lo, max: hi)
        }
        guard value != previous else { return nil }
        if !day.isSettling, let index = day.selectedIndex, index >= days {
            day.snapToIndex(Int(value.day) - 1)
        }
        return value
    }
}

func buildMonthOptions(
    _ year: Int32, min: DateValue, max: DateValue, names: [String]? = nil, short: Bool = false
) -> [WheelOption<UInt8>] {
    (1...12).map { (month: UInt8) in
        let fallback = short ? DateValue.monthShortName(month) : DateValue.monthName(month)
        let label = names?.count == 12 ? names![Int(month) - 1] : fallback
        guard let first = DateValue(year, month, 1),
              let last = DateValue(year, month, DateValue.daysInMonth(year, month)) else {
            return WheelOption(month, label).disabled()
        }
        return WheelOption(month, label).disabled(last < min || first > max)
    }
}

func buildDayOptions(_ year: Int32, _ month: UInt8, min: DateValue, max: DateValue) -> [WheelOption<UInt8>] {
    let count = DateValue.daysInMonth(year, month)
    guard count > 0 else { return [] }
    return (1...count).map { day in
        let disabled = DateValue(year, month, day).map { $0 < min || $0 > max } ?? true
        return WheelOption(day, twoDigitWheelLabel(day)).disabled(disabled)
    }
}

public struct DateWheel<State>: WheelControl {
    public var wheelStyle = WheelStyle()
    private let model: DateWheelState
    private var lens: Headless.Lens<DateWheelState>?
    private var change: ((inout State, DateValue, inout Tx) -> Void)?
    private var key = "date-wheel"
    private var order = DateOrder.ymd
    private var lower: DateValue?
    private var upper: DateValue?
    private var monthNames: [String]?
    private var shortMonths = false
    private var loopYears = false
    private var loopMonths = true
    private var loopDays = true
    private var gap: Float = 8
    private var label = "Date"
    private var yearLabel = "Year"
    private var monthLabel = "Month"
    private var dayLabel = "Day"

    public init(_ model: DateWheelState, _ path: WritableKeyPath<State, DateWheelState>? = nil) {
        self.model = model
        lens = path.map(Headless.Lens.init)
    }

    private func with(_ modify: (inout Self) -> Void) -> Self {
        var copy = self
        modify(&copy)
        return copy
    }

    public func key(_ key: String) -> Self { with { $0.key = kitNonblank(key) ?? $0.key } }
    public func label(_ name: String) -> Self { with { $0.label = kitNonblank(name) ?? $0.label } }
    public func yearLabel(_ name: String) -> Self { with { $0.yearLabel = kitNonblank(name) ?? $0.yearLabel } }
    public func monthLabel(_ name: String) -> Self { with { $0.monthLabel = kitNonblank(name) ?? $0.monthLabel } }
    public func dayLabel(_ name: String) -> Self { with { $0.dayLabel = kitNonblank(name) ?? $0.dayLabel } }
    public func order(_ order: DateOrder) -> Self { with { $0.order = order } }
    public func monthNames(_ names: [String]) -> Self { with { if names.count == 12 { $0.monthNames = names } } }
    public func shortMonths(_ short: Bool = true) -> Self { with { $0.shortMonths = short } }
    public func loopYears(_ enabled: Bool = true) -> Self { with { $0.loopYears = enabled } }
    public func loopMonths(_ enabled: Bool) -> Self { with { $0.loopMonths = enabled } }
    public func loopDays(_ enabled: Bool) -> Self { with { $0.loopDays = enabled } }
    public func min(_ date: DateValue) -> Self { with { $0.lower = date } }
    public func max(_ date: DateValue) -> Self { with { $0.upper = date } }
    public func range(_ range: ClosedRange<DateValue>) -> Self { min(range.lowerBound).max(range.upperBound) }
    public func gap(_ gap: Float) -> Self { with { if gap.isFinite { $0.gap = Swift.max(0, gap) } } }
    public func onEdit(_ path: WritableKeyPath<State, DateWheelState>) -> Self { with { $0.lens = .init(path) } }
    public func onEdit(lens: Headless.Lens<DateWheelState>) -> Self { with { $0.lens = lens } }
    public func onChange(_ action: @escaping (inout State, DateValue) -> Void) -> Self {
        onChangeTx { app, value, _ in action(&app, value) }
    }
    public func onChangeTx(_ action: @escaping (inout State, DateValue, inout Tx) -> Void) -> Self {
        with { $0.change = action }
    }

    public func build(_ k: Kit) -> El<State> {
        let (lo, hi) = dateWheelBounds(lower, upper)
        let current = clampDateToRange(model.value, min: lo, max: hi)
        let segments = dateSegments(order)
        let columns = WheelColumns(model: model, lens: lens, change: change, style: wheelStyle,
                                   keys: segments.map { "\(key)-\($0.keySuffix)" })
        let controls: [El<State>] = segments.enumerated().map { index, segment in
            switch segment {
            case .year:
                let items = (lo.year...hi.year).map { year in
                    WheelOption(year, String(("000" + String(year)).suffix(4)))
                }
                return columns.column(k, index, \.year, items, current.year, label: yearLabel, looping: loopYears,
                                      edit: { $0.setYear($1, min: lo, max: hi) },
                                      fallback: { clampDateToRange(current.withYearClamped($0), min: lo, max: hi) })
            case .month:
                let items = buildMonthOptions(current.year, min: lo, max: hi, names: monthNames, short: shortMonths)
                return columns.column(k, index, \.month, items, current.month, label: monthLabel,
                                      looping: loopMonths, tabular: false,
                                      edit: { $0.setMonth($1, min: lo, max: hi) },
                                      fallback: { clampDateToRange(current.withMonthClamped($0), min: lo, max: hi) })
            case .day:
                let items = buildDayOptions(current.year, current.month, min: lo, max: hi)
                return columns.column(k, index, \.day, items, current.day, label: dayLabel, looping: loopDays,
                                      edit: { $0.setDay($1, min: lo, max: hi) },
                                      fallback: { clampDateToRange(current.withDay($0) ?? current, min: lo, max: hi) })
            }
        }
        return row().key(key).role(.group).label(label).gap(gap).itemsCenter().children(controls)
    }
}
#endif

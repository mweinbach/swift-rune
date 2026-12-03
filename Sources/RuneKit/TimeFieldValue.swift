import Foundation

// Validated local civil time, date, and combined date-time values for `TimeField` and
// `DateTimeField` (`crates/rune-kit/src/controls/time_field/value.rs`, upstream 0e48b55fc +
// 0f417b4a3).
//
// These types represent wall-clock values with no time zone or UTC offset; applications supply
// the time zone and decide how to resolve skipped or repeated local times around daylight-saving
// transitions.

/// Total seconds in a civil day (24 * 60 * 60).
internal let timeFieldSecondsPerDay: UInt32 = 86_400

/// Minimum supported civil year for `DateValue`.
internal let dateValueMinYear: Int32 = 1
/// Maximum supported civil year for `DateValue`.
internal let dateValueMaxYear: Int32 = 9999

/// Clock display and entry cycle for `TimeField` and `DateTimeField` (`rune_kit::HourCycle`).
public enum HourCycle: Sendable, Hashable, CaseIterable {
    /// 24-hour clock (`00`-`23`, no AM/PM segment).
    case h24
    /// 12-hour clock (`01`-`12` with an AM/PM segment).
    case h12

    public static let `default`: HourCycle = .h24
}

/// Day of the week for civil calendar grids (`DatePicker`) and `DateValue.weekday` (`rune_kit::Weekday`).
public enum Weekday: Sendable, Hashable, CaseIterable {
    case sunday
    case monday
    case tuesday
    case wednesday
    case thursday
    case friday
    case saturday

    public static let `default`: Weekday = .sunday

    /// Zero-based index from Sunday (`sunday = 0` .. `saturday = 6`).
    public var numDaysFromSunday: UInt8 {
        switch self {
        case .sunday: return 0
        case .monday: return 1
        case .tuesday: return 2
        case .wednesday: return 3
        case .thursday: return 4
        case .friday: return 5
        case .saturday: return 6
        }
    }

    /// Zero-based index from Monday (`monday = 0` .. `sunday = 6`).
    public var numDaysFromMonday: UInt8 {
        (numDaysFromSunday + 6) % 7
    }

    /// Resolves a Sunday-based day index modulo 7 (`0 = sunday`, `1 = monday`, ...).
    public static func fromSundayIndex(_ index: UInt8) -> Weekday {
        switch index % 7 {
        case 0: return .sunday
        case 1: return .monday
        case 2: return .tuesday
        case 3: return .wednesday
        case 4: return .thursday
        case 5: return .friday
        default: return .saturday
        }
    }

    /// The following day of the week.
    public var next: Weekday { Weekday.fromSundayIndex(numDaysFromSunday + 1) }

    /// The preceding day of the week.
    public var prev: Weekday { Weekday.fromSundayIndex(numDaysFromSunday + 6) }

    /// Two-letter English abbreviation for compact calendar column headers (`"Su"` .. `"Sa"`).
    public var shortName: String {
        switch self {
        case .sunday: return "Su"
        case .monday: return "Mo"
        case .tuesday: return "Tu"
        case .wednesday: return "We"
        case .thursday: return "Th"
        case .friday: return "Fr"
        case .saturday: return "Sa"
        }
    }

    /// Full English weekday name for screen-reader labels (`"Sunday"` .. `"Saturday"`).
    public var fullName: String {
        switch self {
        case .sunday: return "Sunday"
        case .monday: return "Monday"
        case .tuesday: return "Tuesday"
        case .wednesday: return "Wednesday"
        case .thursday: return "Thursday"
        case .friday: return "Friday"
        case .saturday: return "Saturday"
        }
    }
}

/// Segment order for `DateField` and the date portion of `DateTimeField` (`rune_kit::DateOrder`).
///
/// Defaults to `.ymd` (`YYYY-MM-DD`) to avoid `MM/DD` vs `DD/MM` ambiguity; call
/// `DateOrder.fromLocale(_:)` to pick a locale-appropriate order from a BCP 47 tag.
public enum DateOrder: Sendable, Hashable, CaseIterable {
    /// ISO order: `YYYY-MM-DD`.
    case ymd
    /// Month-day-year order: `MM/DD/YYYY`.
    case mdy
    /// Day-month-year order: `DD/MM/YYYY`.
    case dmy

    public static let `default`: DateOrder = .ymd

    /// Chooses a conventional date segment order from a BCP 47 locale tag (such as `"en-US"`,
    /// `"en-GB"`, `"de-DE"`, or `"ja-JP"`). Unrecognized or empty tags fall back to `.ymd`.
    public static func fromLocale(_ locale: String) -> DateOrder {
        let trimmed = locale.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .ymd
        }
        var parts = trimmed.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init).makeIterator()
        let lang = (parts.next() ?? "").lowercased()
        var region: String?
        while let p = parts.next() {
            if p.utf8.count == 2 && p.utf8.allSatisfy({ ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) }) {
                region = p.uppercased()
                break
            }
        }

        if let reg = region {
            switch reg {
            case "US", "PH", "FM", "MH", "PW":
                return .mdy
            case "CN", "JP", "KR", "TW", "HK", "SE", "HU", "LT", "CA":
                return .ymd
            default:
                return .dmy
            }
        }

        switch lang {
        case "en":
            return .mdy
        case "ja", "zh", "ko", "hu", "lt", "eu", "mn", "sv", "iso":
            return .ymd
        case "fr", "de", "es", "it", "pt", "nl", "pl", "ru", "uk", "da", "nb", "no",
             "fi", "tr", "cs", "sk", "ro", "el", "he", "ar", "id", "vi", "th":
            return .dmy
        default:
            return .ymd
        }
    }

    /// The visual separator placed between date segments for this order.
    internal var separator: String {
        switch self {
        case .ymd: return "-"
        case .mdy, .dmy: return "/"
        }
    }
}

@inline(__always)
private func pad2<T: BinaryInteger>(_ v: T) -> String {
    let s = String(v)
    return s.count >= 2 ? s : String(repeating: "0", count: 2 - s.count) + s
}

@inline(__always)
private func pad4<T: BinaryInteger>(_ v: T) -> String {
    let neg = v < 0
    let s = String(neg ? -Int64(v) : Int64(v))
    let padded = s.count >= 4 ? s : String(repeating: "0", count: 4 - s.count) + s
    return neg ? "-" + padded : padded
}

internal func timeFieldPad2<T: BinaryInteger>(_ v: T) -> String { pad2(v) }
internal func timeFieldPad4<T: BinaryInteger>(_ v: T) -> String { pad4(v) }

/// A validated local wall-clock time: hour (`0...23`), minute (`0...59`), and second (`0...59`)
/// (`rune_kit::TimeValue`).
///
/// Carries no time zone. Ordered chronologically from `00:00:00` to `23:59:59`.
public struct TimeValue: Sendable, Hashable, Comparable, CustomStringConvertible, LosslessStringConvertible {
    public let hour: UInt8
    public let minute: UInt8
    public let second: UInt8

    private init(unchecked hour: UInt8, _ minute: UInt8, _ second: UInt8) {
        self.hour = hour
        self.minute = minute
        self.second = second
    }

    /// `00:00:00` (12:00:00 AM).
    public static let midnight = TimeValue(unchecked: 0, 0, 0)
    /// `12:00:00` (12:00:00 PM).
    public static let noon = TimeValue(unchecked: 12, 0, 0)
    /// `23:59:59` (11:59:59 PM).
    public static let max = TimeValue(unchecked: 23, 59, 59)
    /// `Default` (`00:00:00`).
    public static let `default` = TimeValue.midnight

    /// Creates a validated `TimeValue`, returning `nil` if `hour > 23`, `minute > 59`, or
    /// `second > 59`.
    public init?(_ hour: UInt8, _ minute: UInt8, _ second: UInt8) {
        guard hour < 24 && minute < 60 && second < 60 else { return nil }
        self.init(unchecked: hour, minute, second)
    }

    /// Creates a validated `TimeValue` (`TimeValue::new`).
    public static func new(_ hour: UInt8, _ minute: UInt8, _ second: UInt8) -> TimeValue? {
        TimeValue(hour, minute, second)
    }

    /// Creates a validated `TimeValue` at minute precision (`second = 0`).
    public static func hm(_ hour: UInt8, _ minute: UInt8) -> TimeValue? {
        TimeValue(hour, minute, 0)
    }

    /// Creates a `TimeValue` from seconds since midnight (`0..<86_400`).
    public static func fromSeconds(_ totalSeconds: UInt32) -> TimeValue? {
        guard totalSeconds < timeFieldSecondsPerDay else { return nil }
        return TimeValue(
            unchecked: UInt8(totalSeconds / 3600),
            UInt8((totalSeconds % 3600) / 60),
            UInt8(totalSeconds % 60)
        )
    }

    /// Creates a `TimeValue` from seconds since midnight, wrapping modulo 24 hours.
    public static func fromSecondsWrapped(_ totalSeconds: Int64) -> TimeValue {
        let day = Int64(timeFieldSecondsPerDay)
        let r = totalSeconds % day
        let wrapped = UInt32(r < 0 ? r + day : r)
        return TimeValue(unchecked: UInt8(wrapped / 3600), UInt8((wrapped % 3600) / 60), UInt8(wrapped % 60))
    }

    /// Hour on the 12-hour clock (`1...12`) paired with `isPm` (`false` for AM, `true` for PM).
    public var hour12: (UInt8, Bool) {
        let pm = hour >= 12
        let h = hour % 12 == 0 ? 12 : hour % 12
        return (h, pm)
    }

    /// Whether this time is in the PM half of the day (`hour >= 12`).
    public var isPm: Bool { hour >= 12 }

    /// Seconds elapsed since midnight (`0..<86_400`).
    public var toSeconds: UInt32 {
        UInt32(hour) * 3600 + UInt32(minute) * 60 + UInt32(second)
    }

    /// Returns a copy with `hour` replaced (`0...23`).
    public func withHour(_ hour: UInt8) -> TimeValue? { TimeValue(hour, minute, second) }

    /// Returns a copy with `minute` replaced (`0...59`).
    public func withMinute(_ minute: UInt8) -> TimeValue? { TimeValue(hour, minute, second) }

    /// Returns a copy with `second` replaced (`0...59`).
    public func withSecond(_ second: UInt8) -> TimeValue? { TimeValue(hour, minute, second) }

    /// Returns a copy with 12-hour `hour12` (`1...12`) and AM/PM flag applied.
    public func withHour12(_ hour12: UInt8, pm: Bool) -> TimeValue? {
        guard hour12 >= 1 && hour12 <= 12 else { return nil }
        let h: UInt8
        switch (hour12, pm) {
        case (12, false): h = 0
        case (12, true): h = 12
        case (let x, false): h = x
        case (let x, true): h = x + 12
        }
        return TimeValue(h, minute, second)
    }

    /// Returns a copy with AM/PM set to `pm`, keeping the 12-hour clock hour, minute, and second.
    public func withPm(_ pm: Bool) -> TimeValue {
        let h: UInt8
        switch (hour >= 12, pm) {
        case (false, true): h = hour + 12
        case (true, false): h = hour - 12
        default: h = hour
        }
        return TimeValue(unchecked: h, minute, second)
    }

    /// Formats in 24-hour clock notation (`"09:30"` or `"09:30:05"`).
    public func format24(showSeconds: Bool) -> String {
        if showSeconds {
            return "\(pad2(hour)):\(pad2(minute)):\(pad2(second))"
        }
        return "\(pad2(hour)):\(pad2(minute))"
    }

    /// Formats in 12-hour clock notation (`"09:30 AM"` or `"09:30:05 PM"`).
    public func format12(showSeconds: Bool) -> String {
        let (h, pm) = hour12
        let period = pm ? "PM" : "AM"
        if showSeconds {
            return "\(pad2(h)):\(pad2(minute)):\(pad2(second)) \(period)"
        }
        return "\(pad2(h)):\(pad2(minute)) \(period)"
    }

    /// Formats according to `cycle` and `showSeconds`.
    public func format(_ cycle: HourCycle, showSeconds: Bool) -> String {
        switch cycle {
        case .h24: return format24(showSeconds: showSeconds)
        case .h12: return format12(showSeconds: showSeconds)
        }
    }

    /// Parses `"HH:MM"` or `"HH:MM:SS"` in 24-hour notation.
    public static func parse(_ s: String) -> TimeValue? {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        guard let h = parseU8Fixed(parts[0], 1...2), let m = parseU8Fixed(parts[1], 2...2) else { return nil }
        var sec: UInt8 = 0
        if parts.count == 3 {
            guard let v = parseU8Fixed(parts[2], 2...2) else { return nil }
            sec = v
        }
        return TimeValue(h, m, sec)
    }

    /// Parses a `TimeValue` (`FromStr`), throwing `ParseDateTimeError` on failure.
    public static func fromStr(_ s: String) throws(ParseDateTimeError) -> TimeValue {
        guard let v = parse(s) else { throw ParseDateTimeError() }
        return v
    }

    public init?(_ description: String) {
        guard let v = TimeValue.parse(description) else { return nil }
        self = v
    }

    /// `"HH:MM:SS"` (`Display`).
    public var description: String { "\(pad2(hour)):\(pad2(minute)):\(pad2(second))" }

    public static func < (lhs: TimeValue, rhs: TimeValue) -> Bool {
        (lhs.hour, lhs.minute, lhs.second) < (rhs.hour, rhs.minute, rhs.second)
    }
}

/// Error returned when parsing a `TimeValue`, `DateValue`, or `DateTimeValue` fails
/// (`rune_kit::ParseDateTimeError`).
public struct ParseDateTimeError: Error, Sendable, Hashable, CustomStringConvertible {
    public init() {}
    public var description: String { "invalid date or time format" }
}

/// A validated proleptic Gregorian civil calendar date (`year` `1...9999`, `month` `1...12`,
/// `day` `1...daysInMonth(year, month)`) (`rune_kit::DateValue`).
///
/// Carries no time zone. Ordered chronologically.
public struct DateValue: Sendable, Hashable, Comparable, CustomStringConvertible, LosslessStringConvertible {
    public let year: Int32
    public let month: UInt8
    public let day: UInt8

    private init(unchecked year: Int32, _ month: UInt8, _ day: UInt8) {
        self.year = year
        self.month = month
        self.day = day
    }

    /// Returns `true` if `year` is a leap year in the proleptic Gregorian calendar.
    public static func isLeapYear(_ year: Int32) -> Bool {
        (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
    }

    /// Number of days in `month` (`1...12`) of `year`, or `0` if `month` is outside `1...12`.
    public static func daysInMonth(_ year: Int32, _ month: UInt8) -> UInt8 {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2: return isLeapYear(year) ? 29 : 28
        default: return 0
        }
    }

    /// Creates a validated `DateValue`, returning `nil` if `year` is outside `1...9999`,
    /// `month` is outside `1...12`, or `day` is outside `1...daysInMonth(year, month)`.
    public init?(_ year: Int32, _ month: UInt8, _ day: UInt8) {
        guard year >= dateValueMinYear && year <= dateValueMaxYear else { return nil }
        let maxDay = DateValue.daysInMonth(year, month)
        guard maxDay != 0, day >= 1, day <= maxDay else { return nil }
        self.init(unchecked: year, month, day)
    }

    /// Creates a validated `DateValue` (`DateValue::new`).
    public static func new(_ year: Int32, _ month: UInt8, _ day: UInt8) -> DateValue? {
        DateValue(year, month, day)
    }

    /// Returns a copy with `year` replaced, returning `nil` if the date is invalid (for example
    /// Feb 29 on a non-leap year).
    public func withYear(_ year: Int32) -> DateValue? { DateValue(year, month, day) }

    /// Returns a copy with `year` replaced (clamped to `1...9999`), clamping `day` to the last
    /// day of the month when needed (for example `2024-02-29` -> `2025-02-28`).
    public func withYearClamped(_ year: Int32) -> DateValue {
        let y = clampYear(year)
        let maxDay = DateValue.daysInMonth(y, month)
        return DateValue(unchecked: y, month, Swift.min(day, maxDay))
    }

    /// Returns a copy with `month` replaced (`1...12`), returning `nil` if `day` exceeds the
    /// target month's length.
    public func withMonth(_ month: UInt8) -> DateValue? { DateValue(year, month, day) }

    /// Returns a copy with `month` replaced (clamped to `1...12`), clamping `day` to the target
    /// month's length (for example `2024-01-31` -> `2024-02-29`).
    public func withMonthClamped(_ month: UInt8) -> DateValue {
        let m = Swift.min(Swift.max(month, 1), 12)
        let maxDay = DateValue.daysInMonth(year, m)
        return DateValue(unchecked: year, m, Swift.min(day, maxDay))
    }

    /// Returns a copy with `day` replaced (`1...daysInMonth`).
    public func withDay(_ day: UInt8) -> DateValue? { DateValue(year, month, day) }

    /// Day of the week for this civil date in the proleptic Gregorian calendar.
    public var weekday: Weekday {
        // 1970-01-01 was a Thursday (index 4 from Sunday).
        let serial = daysFromCivil(year, month, day)
        let r = (serial + 4) % 7
        return Weekday.fromSundayIndex(UInt8(r < 0 ? r + 7 : r))
    }

    /// First day of this date's calendar month (`day = 1`).
    public var firstOfMonth: DateValue { DateValue(unchecked: year, month, 1) }

    /// Last day of this date's calendar month (`28...31`).
    public var lastOfMonth: DateValue { DateValue(unchecked: year, month, DateValue.daysInMonth(year, month)) }

    /// Full English month name for `month` (`1...12`), or `""` if out of range.
    public static func monthName(_ month: UInt8) -> String {
        switch month {
        case 1: return "January"
        case 2: return "February"
        case 3: return "March"
        case 4: return "April"
        case 5: return "May"
        case 6: return "June"
        case 7: return "July"
        case 8: return "August"
        case 9: return "September"
        case 10: return "October"
        case 11: return "November"
        case 12: return "December"
        default: return ""
        }
    }

    /// Abbreviated English month name for `month` (`1...12`), or `""` if out of range.
    public static func monthShortName(_ month: UInt8) -> String {
        switch month {
        case 1: return "Jan"
        case 2: return "Feb"
        case 3: return "Mar"
        case 4: return "Apr"
        case 5: return "May"
        case 6: return "Jun"
        case 7: return "Jul"
        case 8: return "Aug"
        case 9: return "Sep"
        case 10: return "Oct"
        case 11: return "Nov"
        case 12: return "Dec"
        default: return ""
        }
    }

    /// Human-readable full date label for assistive technology (e.g. `"Wednesday, April 15, 2026"`).
    public var fullLabel: String {
        "\(weekday.fullName), \(DateValue.monthName(month)) \(day), \(pad4(year))"
    }

    /// Adds signed `days` to this civil date, returning `nil` if the result falls outside
    /// `0001-01-01...9999-12-31`.
    public func addDays(_ days: Int32) -> DateValue? {
        let serial = daysFromCivil(year, month, day)
        let (next, overflow) = serial.addingReportingOverflow(Int64(days))
        guard !overflow else { return nil }
        guard let (y, m, d) = civilFromDays(next) else { return nil }
        return DateValue(y, m, d)
    }

    /// Adds signed `months` to this civil date, clamping `day` to the target month's length
    /// (for example `2024-01-31 + 1 month -> 2024-02-29`, `2100-01-31 + 1 month -> 2100-02-28`).
    /// Returns `nil` if the resulting year falls outside `1...9999`.
    public func addMonths(_ months: Int32) -> DateValue? {
        let total = Int64(year) * 12 + (Int64(month) - 1) + Int64(months)
        let nextYear = floorDiv(total, 12)
        guard nextYear >= Int64(dateValueMinYear) && nextYear <= Int64(dateValueMaxYear) else { return nil }
        let y = Int32(nextYear)
        let m = UInt8(total - nextYear * 12 + 1)
        let maxD = DateValue.daysInMonth(y, m)
        return DateValue(unchecked: y, m, Swift.min(day, maxD))
    }

    /// Adds signed `years` to this civil date, clamping Feb 29 to Feb 28 in non-leap years.
    /// Returns `nil` if the resulting year falls outside `1...9999`.
    public func addYears(_ years: Int32) -> DateValue? {
        let nextYear = Int64(year) + Int64(years)
        guard nextYear >= Int64(dateValueMinYear) && nextYear <= Int64(dateValueMaxYear) else { return nil }
        let y = Int32(nextYear)
        let maxD = DateValue.daysInMonth(y, month)
        return DateValue(unchecked: y, month, Swift.min(day, maxD))
    }

    /// Formats using `order` (`"2026-04-15"`, `"04/15/2026"`, or `"15/04/2026"`).
    public func format(_ order: DateOrder) -> String {
        switch order {
        case .ymd: return "\(pad4(year))-\(pad2(month))-\(pad2(day))"
        case .mdy: return "\(pad2(month))/\(pad2(day))/\(pad4(year))"
        case .dmy: return "\(pad2(day))/\(pad2(month))/\(pad4(year))"
        }
    }

    /// Parses ISO 8601 `"YYYY-MM-DD"`.
    public static func parse(_ s: String) -> DateValue? {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let yStr = parts[0]
        guard yStr.utf8.count == 4, yStr.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }), let year = Int32(yStr) else {
            return nil
        }
        guard let month = parseU8Fixed(parts[1], 2...2), let day = parseU8Fixed(parts[2], 2...2) else { return nil }
        return DateValue(year, month, day)
    }

    /// Parses a `DateValue` (`FromStr`), throwing `ParseDateTimeError` on failure.
    public static func fromStr(_ s: String) throws(ParseDateTimeError) -> DateValue {
        guard let v = parse(s) else { throw ParseDateTimeError() }
        return v
    }

    public init?(_ description: String) {
        guard let v = DateValue.parse(description) else { return nil }
        self = v
    }

    /// `"YYYY-MM-DD"` (`Display`).
    public var description: String { "\(pad4(year))-\(pad2(month))-\(pad2(day))" }

    public static func < (lhs: DateValue, rhs: DateValue) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }
}

/// A validated local civil date and time with no time zone (`rune_kit::DateTimeValue`).
///
/// Pairs `DateValue` and `TimeValue`; ordered chronologically.
public struct DateTimeValue: Sendable, Hashable, Comparable, CustomStringConvertible, LosslessStringConvertible {
    /// The date component.
    public let date: DateValue
    /// The time component.
    public let time: TimeValue

    /// Combines a validated `date` and `time`.
    public init(_ date: DateValue, _ time: TimeValue) {
        self.date = date
        self.time = time
    }

    /// Returns a copy with `date` replaced.
    public func withDate(_ date: DateValue) -> DateTimeValue { DateTimeValue(date, time) }

    /// Returns a copy with `time` replaced.
    public func withTime(_ time: TimeValue) -> DateTimeValue { DateTimeValue(date, time) }

    /// Formats using `order`, `cycle`, and `showSeconds`.
    public func format(_ order: DateOrder, _ cycle: HourCycle, showSeconds: Bool) -> String {
        "\(date.format(order)) \(time.format(cycle, showSeconds: showSeconds))"
    }

    /// Parses `"YYYY-MM-DDTHH:MM"`, `"YYYY-MM-DDTHH:MM:SS"`, or space-separated variants.
    public static func parse(_ s: String) -> DateTimeValue? {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let idx = trimmed.firstIndex(of: "T") ?? trimmed.firstIndex(of: " ")
        guard let idx else { return nil }
        let dateStr = String(trimmed[..<idx])
        let timeStr = String(trimmed[trimmed.index(after: idx)...])
        guard let d = DateValue.parse(dateStr), let t = TimeValue.parse(timeStr) else { return nil }
        return DateTimeValue(d, t)
    }

    /// Parses a `DateTimeValue` (`FromStr`), throwing `ParseDateTimeError` on failure.
    public static func fromStr(_ s: String) throws(ParseDateTimeError) -> DateTimeValue {
        guard let v = parse(s) else { throw ParseDateTimeError() }
        return v
    }

    public init?(_ description: String) {
        guard let v = DateTimeValue.parse(description) else { return nil }
        self = v
    }

    /// `"YYYY-MM-DDTHH:MM:SS"` (`Display`).
    public var description: String { "\(date)T\(time)" }

    public static func < (lhs: DateTimeValue, rhs: DateTimeValue) -> Bool {
        (lhs.date, lhs.time) < (rhs.date, rhs.time)
    }
}

internal func clampYear(_ year: Int32) -> Int32 {
    if year < dateValueMinYear { return dateValueMinYear }
    if year > dateValueMaxYear { return dateValueMaxYear }
    return year
}

private func parseU8Fixed(_ raw: Substring, _ lenRange: ClosedRange<Int>) -> UInt8? {
    guard lenRange.contains(raw.utf8.count), raw.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return nil }
    return UInt8(raw)
}

@inline(__always)
private func floorDiv(_ a: Int64, _ b: Int64) -> Int64 {
    let q = a / b
    return (a % b != 0 && ((a < 0) != (b < 0))) ? q - 1 : q
}

/// Howard Hinnant's proleptic Gregorian days-since-1970-01-01 conversion.
private func daysFromCivil(_ year: Int32, _ month: UInt8, _ day: UInt8) -> Int64 {
    let m = Int64(month)
    let y = Int64(year) - (m <= 2 ? 1 : 0)
    let era = (y >= 0 ? y : y - 399) / 400
    let yoe = y - era * 400
    let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + Int64(day) - 1
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
    return era * 146_097 + doe - 719_468
}

/// Inverse of `daysFromCivil`. Returns `nil` when the resulting year does not fit `Int32`.
private func civilFromDays(_ zIn: Int64) -> (Int32, UInt8, UInt8)? {
    let z = zIn + 719_468
    let era = (z >= 0 ? z : z - 146_096) / 146_097
    let doe = z - era * 146_097
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
    let y = yoe + era * 400
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
    let mp = (5 * doy + 2) / 153
    let d = doy - (153 * mp + 2) / 5 + 1
    let m = mp + (mp < 10 ? 3 : -9)
    let year = y + (m <= 2 ? 1 : 0)
    guard year >= Int64(Int32.min) && year <= Int64(Int32.max) else { return nil }
    return (Int32(year), UInt8(m), UInt8(d))
}

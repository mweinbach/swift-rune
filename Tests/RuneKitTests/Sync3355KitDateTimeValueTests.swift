import Foundation
import Testing
@testable import RuneKit
@testable import Rune

/// Pure value / calendar / picker-state tests for the date-time controls
/// (upstream `time_field/value_tests.rs` + `date_picker/calendar_tests.rs`, 0e48b55fc + 0f417b4a3).
@Suite("Sync 3355 Kit DateTime Value Tests (upstream 0e48b55fc, 0f417b4a3)")
struct Sync3355KitDateTimeValueTests {

    // MARK: - time_field/value_tests.rs

    @Test("time_value_validation_and_12h_conversion")
    func timeValueValidationAnd12hConversion() throws {
        #expect(TimeValue(24, 0, 0) == nil)
        #expect(TimeValue(0, 60, 0) == nil)
        #expect(TimeValue(0, 0, 60) == nil)
        #expect(TimeValue.fromSeconds(86_400) == nil)

        let midnight = TimeValue.midnight
        #expect(midnight.hour12 == (12, false))
        #expect(midnight.format24(showSeconds: false) == "00:00")
        #expect(midnight.format12(showSeconds: false) == "12:00 AM")
        #expect(midnight.withPm(true) == TimeValue.noon)

        let noon = TimeValue.noon
        #expect(noon.hour12 == (12, true))
        #expect(noon.format12(showSeconds: true) == "12:00:00 PM")
        #expect(noon.withPm(false) == TimeValue.midnight)

        let afternoon = try #require(TimeValue(14, 5, 9))
        #expect(afternoon.hour12 == (2, true))
        #expect(afternoon.format(.h24, showSeconds: true) == "14:05:09")
        #expect(afternoon.format(.h12, showSeconds: true) == "02:05:09 PM")
        #expect(afternoon.description == "14:05:09")
        #expect(TimeValue.fromSeconds(afternoon.toSeconds) == afternoon)

        // withHour12 validates 1...12 and converts AM/PM cleanly.
        #expect(midnight.withHour12(0, pm: false) == nil)
        #expect(midnight.withHour12(13, pm: true) == nil)
        #expect(midnight.withHour12(12, pm: false) == TimeValue.midnight)
        #expect(midnight.withHour12(12, pm: true) == TimeValue.noon)
        #expect(midnight.withHour12(1, pm: true) == TimeValue.hm(13, 0))
        #expect(midnight.withHour12(11, pm: true) == TimeValue.hm(23, 0))

        // Wrapping seconds.
        #expect(TimeValue.fromSecondsWrapped(-60) == TimeValue.hm(23, 59))
        #expect(TimeValue.fromSecondsWrapped(86_405) == TimeValue(0, 0, 5))
    }

    @Test("time_value_parse_and_ordering")
    func timeValueParseAndOrdering() throws {
        #expect(try TimeValue.fromStr("09:30") == TimeValue.hm(9, 30))
        #expect(try TimeValue.fromStr("9:05:45") == TimeValue(9, 5, 45))
        #expect(throws: ParseDateTimeError.self) { try TimeValue.fromStr("24:00") }
        #expect(throws: ParseDateTimeError.self) { try TimeValue.fromStr("12:60") }
        #expect(throws: ParseDateTimeError.self) { try TimeValue.fromStr("12:3") }
        #expect(throws: ParseDateTimeError.self) { try TimeValue.fromStr("abc") }
        #expect(ParseDateTimeError().description == "invalid date or time format")

        #expect(try #require(TimeValue.hm(8, 59)) < #require(TimeValue.hm(9, 0)))
        #expect(try #require(TimeValue(9, 0, 0)) < #require(TimeValue(9, 0, 1)))
    }

    @Test("date_value_leap_years_clamping_and_arithmetic")
    func dateValueLeapYearsClampingAndArithmetic() throws {
        #expect(DateValue.isLeapYear(2024))
        #expect(DateValue.isLeapYear(2000))
        #expect(!DateValue.isLeapYear(1900))
        #expect(!DateValue.isLeapYear(2026))

        #expect(DateValue(2024, 2, 29) != nil)
        #expect(DateValue(2025, 2, 29) == nil)
        #expect(DateValue(2026, 4, 31) == nil)
        #expect(DateValue(0, 1, 1) == nil)
        #expect(DateValue(10_000, 1, 1) == nil)

        let jan31Leap = try #require(DateValue(2024, 1, 31))
        #expect(jan31Leap.withMonth(2) == nil)
        #expect(jan31Leap.withMonthClamped(2) == DateValue(2024, 2, 29))

        let feb29 = try #require(DateValue(2024, 2, 29))
        #expect(feb29.withYear(2025) == nil)
        #expect(feb29.withYearClamped(2025) == DateValue(2025, 2, 28))
        #expect(feb29.addDays(1) == DateValue(2024, 3, 1))
        #expect(feb29.addDays(-1) == DateValue(2024, 2, 28))
        #expect(DateValue(2025, 12, 31)?.addDays(1) == DateValue(2026, 1, 1))
        #expect(DateValue(2026, 1, 1)?.addDays(-1) == DateValue(2025, 12, 31))

        let d = try #require(DateValue(2026, 4, 5))
        #expect(d.format(.ymd) == "2026-04-05")
        #expect(d.format(.mdy) == "04/05/2026")
        #expect(d.format(.dmy) == "05/04/2026")
        #expect(try DateValue.fromStr("2026-04-05") == d)
        #expect(throws: ParseDateTimeError.self) { try DateValue.fromStr("2026-02-29") }
    }

    @Test("date_time_value_parse_format_and_ordering")
    func dateTimeValueParseFormatAndOrdering() throws {
        let dt = try DateTimeValue.fromStr("2026-04-15T14:30:05")
        #expect(dt.date == DateValue(2026, 4, 15))
        #expect(dt.time == TimeValue(14, 30, 5))
        #expect(dt.description == "2026-04-15T14:30:05")
        #expect(dt.format(.mdy, .h12, showSeconds: false) == "04/15/2026 02:30 PM")
        #expect(try DateTimeValue.fromStr("2026-04-15 09:05").time == TimeValue.hm(9, 5))

        let earlier = DateTimeValue(try #require(DateValue(2026, 4, 15)), try #require(TimeValue.hm(9, 0)))
        #expect(earlier < dt)
    }

    // MARK: - date_picker/calendar_tests.rs

    @Test("leap_years_and_century_rules")
    func leapYearsAndCenturyRules() {
        #expect(DateValue.isLeapYear(2000))
        #expect(!DateValue.isLeapYear(1900))
        #expect(!DateValue.isLeapYear(2100))
        #expect(DateValue.isLeapYear(2024))
        #expect(!DateValue.isLeapYear(2025))
        #expect(!DateValue.isLeapYear(2026))

        #expect(DateValue(2000, 2, 29) != nil)
        #expect(DateValue(2024, 2, 29) != nil)
        #expect(DateValue(2100, 2, 29) == nil)
        #expect(DateValue(1900, 2, 29) == nil)
        #expect(DateValue.daysInMonth(2000, 2) == 29)
        #expect(DateValue.daysInMonth(2100, 2) == 28)
        #expect(DateValue.daysInMonth(2024, 2) == 29)
    }

    @Test("weekday_matches_proleptic_gregorian_calendar")
    func weekdayMatchesProlepticGregorianCalendar() {
        #expect(DateValue(1, 1, 1)?.weekday == .monday)
        #expect(DateValue(1970, 1, 1)?.weekday == .thursday)
        #expect(DateValue(2000, 1, 1)?.weekday == .saturday)
        #expect(DateValue(2000, 2, 29)?.weekday == .tuesday)
        #expect(DateValue(2024, 2, 29)?.weekday == .thursday)
        #expect(DateValue(2026, 4, 3)?.weekday == .friday)
        #expect(DateValue(2026, 12, 2)?.weekday == .wednesday)
        #expect(DateValue(2100, 2, 28)?.weekday == .sunday)
        #expect(DateValue(2100, 3, 1)?.weekday == .monday)
    }

    @Test("month_and_year_arithmetic_rolls_over_and_clamps_month_end")
    func monthAndYearArithmeticRollsOverAndClampsMonthEnd() throws {
        #expect(DateValue(2024, 1, 31)?.addMonths(1) == DateValue(2024, 2, 29))
        #expect(DateValue(2025, 1, 31)?.addMonths(1) == DateValue(2025, 2, 28))
        #expect(DateValue(2000, 1, 31)?.addMonths(1) == DateValue(2000, 2, 29))
        #expect(DateValue(2100, 1, 31)?.addMonths(1) == DateValue(2100, 2, 28))
        #expect(DateValue(2026, 12, 31)?.addMonths(1) == DateValue(2027, 1, 31))
        #expect(DateValue(2026, 1, 15)?.addMonths(-1) == DateValue(2025, 12, 15))
        #expect(DateValue(2026, 3, 31)?.addMonths(-13) == DateValue(2025, 2, 28))

        let feb29 = try #require(DateValue(2024, 2, 29))
        #expect(feb29.addYears(1) == DateValue(2025, 2, 28))
        #expect(feb29.addYears(4) == DateValue(2028, 2, 29))
        #expect(feb29.addYears(-4) == DateValue(2020, 2, 29))
        #expect(DateValue(2000, 2, 29)?.addYears(100) == DateValue(2100, 2, 28))

        // Civil bounds 0001-01...9999-12 return nil past edges.
        #expect(try #require(DateValue(1, 1, 15)).addMonths(-1) == nil)
        #expect(try #require(DateValue(9999, 12, 15)).addMonths(1) == nil)
        #expect(try #require(DateValue(1, 5, 1)).addYears(-1) == nil)
        #expect(try #require(DateValue(9999, 5, 1)).addYears(1) == nil)
    }

    @Test("month_grid_aligns_columns_to_first_day_of_week_and_handles_edges")
    func monthGridAlignsColumnsToFirstDayOfWeekAndHandlesEdges() throws {
        // April 2026 starts on Wednesday (2026-04-01) and has 30 days.
        let april = try #require(CalendarMonth(2026, 4))

        // Sunday-first: Wed is column 3 -> 3 leading March days (Mar 29, 30, 31).
        let sun = MonthGrid.build(april, .sunday)
        #expect(sun.weekdays[0] == .sunday)
        #expect(sun.weekdays[6] == .saturday)
        let c0 = try #require(sun.weeks[0][0])
        #expect(c0.date == DateValue(2026, 3, 29))
        #expect(!c0.inMonth)
        let apr1 = try #require(sun.weeks[0][3])
        #expect(apr1.date == DateValue(2026, 4, 1))
        #expect(apr1.inMonth)
        // Every cell is strictly +1 day from the previous cell and matches its column weekday.
        let flat = sun.weeks.flatMap { $0 }.compactMap { $0 }
        #expect(flat.count == 42)
        for (idx, day) in flat.enumerated() {
            #expect(day.date.weekday == sun.weekdays[idx % 7])
            if idx > 0 {
                #expect(flat[idx - 1].date.addDays(1) == day.date)
            }
        }

        // Monday-first: Wed is column 2 -> 2 leading March days (Mar 30, 31).
        let mon = MonthGrid.build(april, .monday)
        #expect(mon.weekdays[0] == .monday)
        #expect(mon.weekdays[6] == .sunday)
        #expect(mon.weeks[0][0]?.date == DateValue(2026, 3, 30))
        #expect(mon.weeks[0][2]?.date == DateValue(2026, 4, 1))

        // February 2024 (leap year) includes Feb 29 and rolls straight to Mar 1.
        let feb24 = MonthGrid.build(try #require(CalendarMonth(2024, 2)), .sunday)
        #expect(feb24.contains(try #require(DateValue(2024, 2, 29))))

        // February 2100 (non-leap century) skips Feb 29 and rolls Feb 28 -> Mar 1.
        let feb2100 = MonthGrid.build(try #require(CalendarMonth(2100, 2)), .monday)
        #expect(feb2100.contains(try #require(DateValue(2100, 2, 28))))
        #expect(feb2100.weeks[0][0]?.date == DateValue(2100, 2, 1))
        #expect(feb2100.weeks[4][0]?.date == DateValue(2100, 3, 1))

        // Civil edge months 0001-01 and 9999-12 leave out-of-range padding cells as nil.
        let first = MonthGrid.build(try #require(CalendarMonth(1, 1)), .sunday)
        #expect(first.weeks[0][0] == nil) // 0001-01-01 is Monday -> Sunday slot is nil
        #expect(first.weeks[0][1]?.date == DateValue(1, 1, 1))

        let last = MonthGrid.build(try #require(CalendarMonth(9999, 12)), .sunday)
        #expect(last.contains(try #require(DateValue(9999, 12, 31))))
        #expect(last.weeks[5][6] == nil)
    }

    @Test("start_and_end_of_week_respect_first_day_of_week")
    func startAndEndOfWeekRespectFirstDayOfWeek() throws {
        // 2026-04-15 is Wednesday.
        let wed = try #require(DateValue(2026, 4, 15))
        #expect(startOfWeek(wed, .sunday) == DateValue(2026, 4, 12))
        #expect(endOfWeek(wed, .sunday) == DateValue(2026, 4, 18))
        #expect(startOfWeek(wed, .monday) == DateValue(2026, 4, 13))
        #expect(endOfWeek(wed, .monday) == DateValue(2026, 4, 19))
    }

    @Test("date_order_from_locale_maps_common_bcp47_tags")
    func dateOrderFromLocaleMapsCommonBcp47Tags() {
        #expect(DateOrder.default == .ymd)
        #expect(DateOrder.fromLocale("") == .ymd)
        #expect(DateOrder.fromLocale("iso") == .ymd)
        #expect(DateOrder.fromLocale("ja-JP") == .ymd)
        #expect(DateOrder.fromLocale("zh_CN") == .ymd)
        #expect(DateOrder.fromLocale("sv-SE") == .ymd)
        #expect(DateOrder.fromLocale("en-US") == .mdy)
        #expect(DateOrder.fromLocale("en") == .mdy)
        #expect(DateOrder.fromLocale("en-GB") == .dmy)
        #expect(DateOrder.fromLocale("de-DE") == .dmy)
        #expect(DateOrder.fromLocale("fr") == .dmy)
    }

    @Test("picker_state_machine_respects_bounds_and_disabling")
    func pickerStateMachineRespectsBoundsAndDisabling() throws {
        let min = try #require(DateValue(2026, 4, 10))
        let max = try #require(DateValue(2026, 4, 20))
        var st = DatePickerState(DateValue(2026, 4, 15))

        // Move back 7 days clamps to min (April 10).
        var eff = st.step(.moveDays(-7), firstDayOfWeek: .sunday, min: min, max: max)
        #expect(st.focused == min)
        #expect(Array(eff) == [.focusDate(min)])

        // Move forward 1 month clamps to max (April 20).
        eff = st.step(.moveMonths(delta: 1, focusCell: true), firstDayOfWeek: .sunday, min: min, max: max)
        #expect(st.focused == max)
        #expect(Array(eff) == [.focusDate(max)])

        // Selecting out-of-bounds date emits no effect and keeps previous selection.
        eff = st.step(.select(try #require(DateValue(2026, 4, 25))), firstDayOfWeek: .sunday, min: min, max: max)
        #expect(eff.isEmpty)
        #expect(st.selected == DateValue(2026, 4, 15))
    }

    // MARK: - Segment machine math (`machine.rs`)

    @Test("step_segment wraps, clamps, and snaps to step multiples")
    func stepSegmentMath() {
        #expect(stepSegment(23, 1, 0, 23, 1, true) == 0)
        #expect(stepSegment(0, -1, 0, 23, 1, true) == 23)
        #expect(stepSegment(23, 1, 0, 23, 1, false) == 23)
        #expect(stepSegment(45, 1, 0, 59, 15, true) == 0)
        #expect(stepSegment(0, 1, 0, 59, 15, true) == 15)
        #expect(stepSegment(7, 1, 0, 59, 15, true) == 15)
        #expect(stepSegment(7, -1, 0, 59, 15, true) == 0)
        #expect(stepSegment(0, -1, 0, 59, 15, true) == 45)
        #expect(stepSegment(5, 1, 5, 5, 1, true) == 5)
    }

    @Test("glyphs added for TimeField / DatePicker match upstream bodies")
    func dateTimeGlyphs() {
        #expect(KitIcons.clock.body?.contains("<circle cx=\"8\" cy=\"8\" r=\"6\"") == true)
        #expect(KitIcons.calendar.body?.contains("rx=\"1.5\"") == true)
        #expect(KitIcons.chevronLeft.paths == ["M9.5 5L6.5 8L9.5 11"])
        #expect(KitIcons.chevronRightThin.paths == ["M6.5 5L9.5 8L6.5 11"])
        #expect(KitIcons.chevronsLeft.paths == ["M8.5 5L5.5 8L8.5 11M11.5 5L8.5 8L11.5 11"])
        #expect(KitIcons.chevronsRight.paths == ["M4.5 5L7.5 8L4.5 11M7.5 5L10.5 8L7.5 11"])
        // Upstream keeps these out of the 32-glyph proof list.
        #expect(KitIcons.allBuiltIn.count == 32)
    }
}

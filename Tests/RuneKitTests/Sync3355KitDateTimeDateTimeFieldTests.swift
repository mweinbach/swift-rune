import Foundation
import Testing
@testable import RuneKit
@testable import Rune

/// Runtime tests for `DateTimeField` (upstream `time_field/date_time_tests.rs`, 0e48b55fc + 0f417b4a3).
@MainActor
@Suite("Sync 3355 Kit DateTime DateTimeField Tests (upstream 0e48b55fc, 0f417b4a3)")
struct Sync3355KitDateTimeDateTimeFieldTests {
    typealias Driver = Sync3355KitDateTimeTimeFieldTests.Driver

    struct Harness {
        var dt: DateTimeFieldState
        var order: DateOrder = .ymd
        var cycle: HourCycle = .h24
        var showSeconds = false
        var min: DateTimeValue?
        var max: DateTimeValue?
        var pickerOpen = false
        var pickerToggles = 0
        var changes: [DateTimeValue?] = []
        var commits: [DateTimeValue?] = []

        init(_ val: DateTimeValue?) {
            dt = DateTimeFieldState(val)
        }
    }

    private func dtv(_ y: Int32, _ mo: UInt8, _ d: UInt8, _ h: UInt8, _ mi: UInt8) -> DateTimeValue {
        DateTimeValue(DateValue(y, mo, d)!, TimeValue.hm(h, mi)!)
    }

    private func mount(_ h: Harness) -> Driver<Harness> {
        let rt = Runtime(state: h, viewport: Vec2(420, 140), pixelScale: 1.0, systemDark: true) { s, _ -> El<Harness> in
            let k = Kit.neutral(dark: true)
            var f = DateTimeField<Harness>(s.dt, \.dt)
                .key("dt")
                .label("Schedule")
                .dateOrder(s.order)
                .hourCycle(s.cycle)
                .showSeconds(s.showSeconds)
                .datePickerOpen(s.pickerOpen)
                .datePickerControls("cal-popover")
                .onDatePickerToggle { s, _ in
                    s.pickerOpen.toggle()
                    s.pickerToggles += 1
                }
                .onChange { s, v in s.changes.append(v) }
                .onCommit { s, v in s.commits.append(v) }
            if let min = s.min {
                f = f.min(min)
            }
            if let max = s.max {
                f = f.max(max)
            }
            return col().p(16.0).child(f.build(k))
        }
        return Driver(rt)
    }

    @Test("combined_digit_entry_crosses_date_into_time_segments")
    func combinedDigitEntryCrossesDateIntoTimeSegments() {
        let d = mount(Harness(nil))
        d.click("dt-year")

        // Type full date + time continuously: 2026 -> 04 -> 15 -> 14 -> 30.
        d.type("2026")
        #expect(d.focusedKey() == "dt-month")
        d.type("04")
        #expect(d.focusedKey() == "dt-day")
        d.type("15")
        #expect(d.focusedKey() == "dt-hour")
        d.type("14")
        #expect(d.focusedKey() == "dt-minute")
        d.type("30")

        let expected = dtv(2026, 4, 15, 14, 30)
        #expect(d.rt.state.dt.value == expected)
        #expect(d.rt.state.changes.last ?? nil == expected)
    }

    @Test("stepping_month_and_year_clamps_leap_days")
    func steppingMonthAndYearClampsLeapDays() {
        let d = mount(Harness(dtv(2024, 1, 31, 10, 0)))

        // 2024-01-31 -> step Month up -> 2024-02-29 (leap year).
        d.click("dt-month")
        d.send(.arrowUp)
        #expect(d.rt.state.dt.date == DateValue(2024, 2, 29))

        // 2024-02-29 -> step Year up -> 2025-02-28 (non-leap year).
        d.send(.arrowLeft)
        #expect(d.focusedKey() == "dt-year")
        d.send(.arrowUp)
        #expect(d.rt.state.dt.date == DateValue(2025, 2, 28))
        #expect(d.rt.state.dt.time == TimeValue.hm(10, 0))
    }

    @Test("combined_min_max_clamps_across_date_and_time")
    func combinedMinMaxClampsAcrossDateAndTime() {
        let min = dtv(2026, 5, 10, 9, 0)
        let max = dtv(2026, 5, 10, 17, 0)
        var h = Harness(dtv(2026, 5, 10, 10, 0))
        h.min = min
        h.max = max
        let d = mount(h)

        // Stepping day down clamps back to min date+time.
        d.click("dt-day")
        d.send(.arrowDown)
        #expect(d.rt.state.dt.value == min)

        // Stepping hour past 17:00 clamps to max.
        d.click("dt-hour")
        d.send(.end)
        #expect(d.rt.state.dt.value == max)
    }

    @Test("date_picker_popover_hook_and_set_date_preserve_time")
    func datePickerPopoverHookAndSetDatePreserveTime() throws {
        var h = Harness(dtv(2026, 4, 15, 16, 45))
        h.cycle = .h12
        h.showSeconds = true
        let d = mount(h)

        let picker = try #require(d.info("dt-picker"))
        #expect(picker.role == .button)
        #expect(picker.label == "Choose date")
        #expect(picker.expanded == false)

        // Pressing calendar button toggles popover state.
        d.click("dt-picker")
        #expect(d.rt.state.pickerToggles == 1)
        #expect(d.rt.state.pickerOpen)
        #expect(d.info("dt-picker")?.expanded == true)

        // Simulating a calendar popover pick updates date while preserving time (16:45).
        let picked = try #require(DateValue(2026, 6, 1))
        d.update { $0.dt.setDate(picked) }
        #expect(d.rt.state.dt.value == DateTimeValue(picked, TimeValue.hm(16, 45)!))

        // Verify all segment a11y labels and roles.
        #expect(d.info("dt")?.role == .group)
        #expect(d.info("dt")?.label == "Schedule")
        for (key, name) in [
            ("dt-year", "Year"),
            ("dt-month", "Month"),
            ("dt-day", "Day"),
            ("dt-hour", "Hour"),
            ("dt-minute", "Minute"),
            ("dt-second", "Second"),
            ("dt-period", "AM/PM"),
        ] {
            let info = try #require(d.info(key))
            #expect(info.role == .spinbutton, "\(key)")
            #expect(info.label == name, "\(key)")
        }

        // Accessibility SetValue on Day and Increment on Hour.
        #expect(d.action("dt-day", .setValue, .number(20.0)))
        #expect(d.rt.state.dt.date == DateValue(2026, 6, 20))

        #expect(d.action("dt-hour", .increment))
        #expect(d.rt.state.dt.time == TimeValue.hm(17, 45))
    }

    @Test("date_order_mdy_and_dmy_navigate_in_visual_order")
    func dateOrderMdyAndDmyNavigateInVisualOrder() {
        var h = Harness(dtv(2026, 4, 15, 9, 0))
        h.order = .mdy
        let d = mount(h)

        d.click("dt-month")
        d.send(.arrowRight)
        #expect(d.focusedKey() == "dt-day")
        d.send(.arrowRight)
        #expect(d.focusedKey() == "dt-year")
        d.send(.arrowRight)
        #expect(d.focusedKey() == "dt-hour")

        d.update { $0.order = .dmy }
        d.click("dt-day")
        d.send(.arrowRight)
        #expect(d.focusedKey() == "dt-month")
        d.send(.arrowRight)
        #expect(d.focusedKey() == "dt-year")
    }

    @Test("build_with_picker_opens_calendar_popover_picks_date_and_preserves_time")
    func buildWithPickerOpensCalendarPopoverPicksDateAndPreservesTime() throws {
        struct PickerApp {
            var dt: DateTimeFieldState
            var min: DateTimeValue?
            var max: DateTimeValue?
            var changes: [DateTimeValue?] = []
            var commits: [DateTimeValue?] = []
        }

        let initial = dtv(2026, 4, 15, 14, 30)
        let min = dtv(2026, 4, 10, 9, 0)
        let max = dtv(2026, 4, 20, 12, 0)
        let app = PickerApp(dt: DateTimeFieldState(initial), min: min, max: max)
        let rt = Runtime(state: app, viewport: Vec2(480, 420), pixelScale: 1.0, systemDark: true) { s, _ -> El<PickerApp> in
            let k = Kit.neutral(dark: true)
            var layer: [El<PickerApp>] = []
            var f = DateTimeField<PickerApp>(s.dt, \.dt)
                .key("sched")
                .label("Meeting")
                .today(DateValue(2026, 4, 15)!)
                .firstDayOfWeek(.monday)
                .onChange { s, v in s.changes.append(v) }
                .onCommit { s, v in s.commits.append(v) }
            if let min = s.min {
                f = f.min(min)
            }
            if let max = s.max {
                f = f.max(max)
            }
            let fieldEl = f.buildWithPicker(k, layer: &layer)
            return RuneKit.root(col().p(24.0).child(fieldEl), layer)
        }
        let d = Driver(rt)

        #expect(!rt.state.dt.isPickerOpen)
        d.click("sched-picker")
        #expect(rt.state.dt.isPickerOpen)
        #expect(d.info("sched-calendar-grid")?.role == .grid)

        // Out-of-bounds date (April 25) is ignored.
        d.click("sched-calendar-day-2026-04-25")
        #expect(rt.state.dt.isPickerOpen)
        #expect(rt.state.dt.value == initial)

        // Clicking April 18 updates the date while preserving 14:30 and closes the popover.
        d.click("sched-calendar-day-2026-04-18")
        let expected = dtv(2026, 4, 18, 14, 30)
        #expect(!rt.state.dt.isPickerOpen)
        #expect(rt.state.dt.value == expected)
        #expect(rt.state.changes.last ?? nil == expected)
        #expect(rt.state.commits.last ?? nil == expected)

        // Clicking max date (April 20) clamps combined time 14:30 down to max 12:00.
        d.click("sched-picker")
        d.click("sched-calendar-day-2026-04-20")
        #expect(!rt.state.dt.isPickerOpen)
        #expect(rt.state.dt.value == max)

        // Opening and pressing Escape closes without mutating the value.
        d.click("sched-picker")
        #expect(rt.state.dt.isPickerOpen)
        d.send(.escape)
        #expect(!rt.state.dt.isPickerOpen)
        #expect(rt.state.dt.value == max)
    }
}

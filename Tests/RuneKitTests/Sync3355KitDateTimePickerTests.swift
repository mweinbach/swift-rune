import Foundation
import Testing
@testable import RuneKit
@testable import Rune

/// Runtime tests for `DatePicker` and `DateField` (upstream `date_picker/picker_tests.rs` +
/// `date_picker/field_tests.rs`, 0f417b4a3).
@MainActor
@Suite("Sync 3355 Kit DateTime DatePicker + DateField Tests (upstream 0f417b4a3)")
struct Sync3355KitDateTimePickerTests {
    typealias Driver = Sync3355KitDateTimeTimeFieldTests.Driver

    private func findA11yNode(_ node: AccessibilityNode, key: String) -> AccessibilityNode? {
        if node.id == key { return node }
        for child in node.children {
            if let hit = findA11yNode(child, key: key) { return hit }
        }
        return nil
    }

    // MARK: - picker_tests.rs

    struct PickerHarness {
        var picker: DatePickerState
        var today: DateValue?
        var min: DateValue?
        var max: DateValue?
        var firstDay: Weekday = .sunday
        var disableWeekends = false
        var selectedEvents: [DateValue] = []
        var escapes = 0

        init(_ selected: DateValue?) {
            picker = DatePickerState(selected)
        }
    }

    private func mountPicker(_ h: PickerHarness) -> Driver<PickerHarness> {
        let rt = Runtime(state: h, viewport: Vec2(360, 360), pixelScale: 1.0, systemDark: true) { s, _ -> El<PickerHarness> in
            let k = Kit.neutral(dark: true)
            var p = DatePicker<PickerHarness>(s.picker, \.picker)
                .key("cal")
                .firstDayOfWeek(s.firstDay)
                .onSelect { s, d in s.selectedEvents.append(d) }
                .onEscape { s, _ in s.escapes += 1 }
            if let t = s.today {
                p = p.today(t)
            }
            if let min = s.min {
                p = p.min(min)
            }
            if let max = s.max {
                p = p.max(max)
            }
            if s.disableWeekends {
                p = p.isDisabled { d in d.weekday == .saturday || d.weekday == .sunday }
            }
            return col().p(16.0).child(p.build(k))
        }
        return Driver(rt)
    }

    @Test("month_and_year_navigation_buttons_and_bounds")
    func monthAndYearNavigationButtonsAndBounds() {
        var h = PickerHarness(DateValue(2026, 4, 15))
        h.min = DateValue(2026, 3, 1)
        h.max = DateValue(2026, 5, 31)
        let d = mountPicker(h)

        // Year navigation is disabled because 2025-04 and 2027-04 are outside [2026-03, 2026-05].
        #expect(d.info("cal-prev-year")?.focusable == false)
        #expect(d.info("cal-next-year")?.focusable == false)
        #expect(d.info("cal-prev-month")?.focusable == true)
        #expect(d.info("cal-next-month")?.focusable == true)

        // Clicking next-month moves to May 2026 and disables next-month.
        d.click("cal-next-month")
        #expect(d.rt.state.picker.year == 2026)
        #expect(d.rt.state.picker.month == 5)
        #expect(d.info("cal-next-month")?.focusable == false)

        // Clicking prev-month twice moves to March 2026 and disables prev-month.
        d.click("cal-prev-month")
        d.click("cal-prev-month")
        #expect(d.rt.state.picker.month == 3)
        #expect(d.info("cal-prev-month")?.focusable == false)
    }

    @Test("keyboard_arrows_page_home_end_enter_and_escape")
    func keyboardArrowsPageHomeEndEnterAndEscape() {
        var h = PickerHarness(DateValue(2026, 4, 15))
        h.firstDay = .monday
        let d = mountPicker(h)

        // Focus April 15 (Wednesday) via click, then navigate by keyboard.
        d.click("cal-day-2026-04-15")
        #expect(d.rt.state.selectedEvents == [DateValue(2026, 4, 15)!])

        // Right -> Apr 16, Down -> Apr 23, Left -> Apr 22, Up -> Apr 15.
        d.send(.arrowRight)
        #expect(d.focusedKey() == "cal-day-2026-04-16")
        d.send(.arrowDown)
        #expect(d.focusedKey() == "cal-day-2026-04-23")
        d.send(.arrowLeft)
        #expect(d.focusedKey() == "cal-day-2026-04-22")
        d.send(.arrowUp)
        #expect(d.focusedKey() == "cal-day-2026-04-15")

        // Home / End respect Monday-first week (Apr 13...Apr 19).
        d.send(.home)
        #expect(d.focusedKey() == "cal-day-2026-04-13")
        d.send(.end)
        #expect(d.focusedKey() == "cal-day-2026-04-19")

        // PageDown -> May 19, PageUp -> Apr 19, Shift+PageDown -> 2027-04-19, Shift+PageUp -> 2026-04-19.
        d.send(.pageDown)
        #expect(d.focusedKey() == "cal-day-2026-05-19")
        #expect(d.rt.state.picker.month == 5)
        d.send(.pageUp)
        #expect(d.focusedKey() == "cal-day-2026-04-19")

        d.send(.pageDown, mods: Mods(shift: true))
        #expect(d.focusedKey() == "cal-day-2027-04-19")
        #expect(d.rt.state.picker.year == 2027)
        d.send(.pageUp, mods: Mods(shift: true))
        #expect(d.focusedKey() == "cal-day-2026-04-19")

        // Enter selects focused date.
        d.send(.enter)
        #expect(d.rt.state.picker.selected == DateValue(2026, 4, 19))
        #expect(d.rt.state.selectedEvents.last == DateValue(2026, 4, 19))

        // Escape triggers onEscape.
        d.send(.escape)
        #expect(d.rt.state.escapes == 1)
    }

    @Test("disabled_dates_min_max_today_and_a11y_grid_roles")
    func disabledDatesMinMaxTodayAndA11yGridRoles() throws {
        var h = PickerHarness(DateValue(2026, 4, 15))
        h.today = DateValue(2026, 4, 16)
        h.min = DateValue(2026, 4, 10)
        h.max = DateValue(2026, 4, 20)
        h.disableWeekends = true
        let d = mountPicker(h)

        // Grid, columnheader, and gridcell roles.
        #expect(d.info("cal-grid")?.role == .grid)
        #expect(d.info("cal-wd-0")?.role == .columnHeader)
        #expect(d.info("cal-wd-0")?.label == "Sunday")
        let sel = try #require(d.info("cal-day-2026-04-15"))
        #expect(sel.role == .gridCell)
        #expect(sel.label == "Wednesday, April 15, 2026")
        #expect(sel.itemSelected)

        // Today cell exposes aria-current="date" in the accessibility tree.
        let tree = d.rt.accessibilitySnapshot()
        let todayNode = try #require(findA11yNode(tree, key: "cal-day-2026-04-16"))
        #expect(todayNode.label == "Thursday, April 16, 2026")
        #expect(todayNode.current == .date)

        // Out-of-bounds day (Apr 9) and weekend day (Apr 18, Saturday) cannot be selected by click or Enter.
        d.click("cal-day-2026-04-09")
        #expect(d.rt.state.picker.selected == DateValue(2026, 4, 15))
        d.click("cal-day-2026-04-18")
        #expect(d.rt.state.picker.selected == DateValue(2026, 4, 15))
        #expect(d.rt.state.selectedEvents.isEmpty)

        // Navigating via keyboard onto a disabled weekend cell and pressing Enter refuses selection.
        d.click("cal-day-2026-04-17") // Friday (enabled)
        #expect(d.rt.state.picker.selected == DateValue(2026, 4, 17))
        d.send(.arrowRight) // Saturday (disabled)
        #expect(d.focusedKey() == "cal-day-2026-04-18")
        d.send(.enter)
        #expect(d.rt.state.picker.selected == DateValue(2026, 4, 17))
    }

    // MARK: - field_tests.rs

    struct FieldHarness {
        var date: DateFieldState
        var order: DateOrder = .ymd
        var min: DateValue?
        var max: DateValue?
        var today: DateValue? = DateValue(2026, 4, 15)
        var firstDay: Weekday = .sunday
        var disableWeekends = false
        var readOnly = false
        var disabled = false
        var changes: [DateValue?] = []
        var commits: [DateValue?] = []

        init(_ val: DateValue?) {
            date = DateFieldState(val)
        }
    }

    private func mountField(_ h: FieldHarness) -> Driver<FieldHarness> {
        let rt = Runtime(state: h, viewport: Vec2(460, 420), pixelScale: 1.0, systemDark: true) { s, _ -> El<FieldHarness> in
            let k = Kit.neutral(dark: true)
            var layer: [El<FieldHarness>] = []
            var f = DateField<FieldHarness>(s.date, \.date)
                .key("due")
                .label("Due date")
                .dateOrder(s.order)
                .firstDayOfWeek(s.firstDay)
                .readOnly(s.readOnly)
                .disabled(s.disabled)
                .onChange { s, v in s.changes.append(v) }
                .onCommit { s, v in s.commits.append(v) }
            if let t = s.today {
                f = f.today(t)
            }
            if let min = s.min {
                f = f.min(min)
            }
            if let max = s.max {
                f = f.max(max)
            }
            if s.disableWeekends {
                f = f.isDateDisabled { d in d.weekday == .saturday || d.weekday == .sunday }
            }
            let field = f.build(k, layer: &layer)
            return RuneKit.root(col().p(24.0).child(field), layer)
        }
        return Driver(rt)
    }

    @Test("ymd_digit_typing_auto_advances_and_clamps_bounds")
    func ymdDigitTypingAutoAdvancesAndClampsBounds() {
        var h = FieldHarness(nil)
        h.min = DateValue(2026, 4, 1)
        h.max = DateValue(2026, 4, 30)
        let d = mountField(h)

        d.click("due-year")
        d.type("2026")
        #expect(d.focusedKey() == "due-month")
        d.type("04")
        #expect(d.focusedKey() == "due-day")
        d.type("03")

        let expected = DateValue(2026, 4, 3)
        #expect(d.rt.state.date.value == expected)
        #expect(d.rt.state.changes.last ?? nil == expected)

        // Typing out-of-range month marks invalid, and Enter clamps to max.
        d.click("due-month")
        d.type("06")
        #expect(d.rt.state.date.isInvalid)
        d.send(.enter)
        #expect(!d.rt.state.date.isInvalid)
        #expect(d.rt.state.date.value == DateValue(2026, 4, 30))
    }

    @Test("stepping_clamps_leap_days_and_supports_mdy_dmy_and_a11y")
    func steppingClampsLeapDaysAndSupportsMdyDmyAndA11y() {
        let d = mountField(FieldHarness(DateValue(2024, 1, 31)))

        // 2024-01-31 -> Month Up -> 2024-02-29 -> Year Up -> 2025-02-28.
        d.click("due-month")
        d.send(.arrowUp)
        #expect(d.rt.state.date.value == DateValue(2024, 2, 29))
        d.send(.arrowLeft)
        #expect(d.focusedKey() == "due-year")
        d.send(.arrowUp)
        #expect(d.rt.state.date.value == DateValue(2025, 2, 28))

        // Backspace clears segment when allowEmpty is true.
        d.click("due-day")
        d.send(.backspace)
        #expect(d.rt.state.date.value == nil)

        // Accessibility SetValue restores day and sets value.
        #expect(d.action("due-day", .setValue, .number(14.0)))
        #expect(d.rt.state.date.value == DateValue(2025, 2, 14))

        // MDY visual navigation order.
        d.update { $0.order = .mdy }
        d.click("due-month")
        d.send(.arrowRight)
        #expect(d.focusedKey() == "due-day")
        d.send(.arrowRight)
        #expect(d.focusedKey() == "due-year")
    }

    @Test("calendar_popover_opens_navigates_selects_and_closes_on_escape")
    func calendarPopoverOpensNavigatesSelectsAndClosesOnEscape() {
        let d = mountField(FieldHarness(DateValue(2026, 4, 15)))

        // Initially closed.
        #expect(!d.rt.state.date.isPickerOpen)
        #expect(d.info("due-picker")?.expanded == false)

        // Click calendar button -> opens Popover and focuses selected day.
        d.click("due-picker")
        #expect(d.rt.state.date.isPickerOpen)
        #expect(d.info("due-picker")?.expanded == true)
        #expect(d.info("due-calendar-grid")?.role == .grid)
        #expect(d.focusedKey() == "due-calendar-day-2026-04-15")

        // Arrow right twice -> April 17, then Enter selects and closes popover, returning focus to button.
        d.send(.arrowRight)
        d.send(.arrowRight)
        #expect(d.focusedKey() == "due-calendar-day-2026-04-17")
        d.send(.enter)
        #expect(!d.rt.state.date.isPickerOpen)
        #expect(d.rt.state.date.value == DateValue(2026, 4, 17))
        #expect(d.rt.state.changes.last ?? nil == DateValue(2026, 4, 17))
        #expect(d.rt.state.commits.last ?? nil == DateValue(2026, 4, 17))
        #expect(d.focusedKey() == "due-picker")

        // Re-open with Alt+Down from a segment, then Escape closes without changing value.
        d.click("due-day")
        d.send(.arrowDown, mods: Mods(alt: true))
        #expect(d.rt.state.date.isPickerOpen)
        d.send(.escape)
        #expect(!d.rt.state.date.isPickerOpen)
        #expect(d.rt.state.date.value == DateValue(2026, 4, 17))
        #expect(d.focusedKey() == "due-picker")
    }

    @Test("disabled_and_read_only_refuse_edits_and_popover")
    func disabledAndReadOnlyRefuseEditsAndPopover() {
        var h = FieldHarness(DateValue(2026, 4, 15))
        h.readOnly = true
        let d = mountField(h)

        #expect(d.info("due-picker")?.focusable == false)
        d.click("due-day")
        d.send(.arrowUp)
        #expect(d.rt.state.date.value == DateValue(2026, 4, 15))
        #expect(!d.rt.state.date.isPickerOpen)
    }

    @Test("outside_click_closes_popover_and_disabled_date_marks_invalid")
    func outsideClickClosesPopoverAndDisabledDateMarksInvalid() throws {
        var h = FieldHarness(DateValue(2026, 4, 15))
        h.disableWeekends = true
        let d = mountField(h)

        // Open popover, then click far outside on the scrim -> closes without changing value.
        d.click("due-picker")
        #expect(d.rt.state.date.isPickerOpen)
        d.rt.pointerDown(at: Vec2(440, 400), at: d.t)
        d.rt.pointerUp(at: Vec2(440, 400), at: d.t)
        d.tick()
        #expect(!d.rt.state.date.isPickerOpen)
        #expect(d.rt.state.date.value == DateValue(2026, 4, 15))

        // Typing Saturday 2026-04-18 into the day segment marks the field invalid and never accepts
        // the disabled weekend date into value or onChange.
        let saturday = try #require(DateValue(2026, 4, 18))
        d.click("due-day")
        d.type("18")
        #expect(d.rt.state.date.isInvalid)
        #expect(d.rt.state.date.value != saturday)
        #expect(!d.rt.state.changes.contains(saturday))
    }
}

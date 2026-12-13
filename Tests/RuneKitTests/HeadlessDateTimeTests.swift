import Rune
import RuneKit
import Testing

@MainActor
@Suite("Headless segmented editors and calendar")
struct HeadlessDateTimeTests {
    private typealias Driver<State> = Sync3355KitDateTimeTimeFieldTests.Driver<State>

    @Test func publicPhaseReducerAndPickingKeys() throws {
        var phase: SegmentEditPhase<TimeSegment> = .idle
        let first: SegmentEditEvent<TimeSegment> = .digit(
            segment: .hour, digit: 0, maxDigits: 2, min: 1, max: 12, zeroToMax: true
        )
        #expect(stepSegmentPhase(&phase, first).isEmpty)
        #expect(phase.typingFor(.hour)?.1 == 1)
        #expect(Array(stepSegmentPhase(&phase, first)) == [.applyDigit(segment: .hour, value: 12, advance: true)])
        #expect(phase.activeSegment == .hour)
        #expect(Array(stepSegmentPhase(&phase, .fieldBlurred)) == [.commitField])
        #expect(!phase.isFocused)
        let day = try #require(DateValue(2026, 4, 15))
        #expect(pickerKeyEvent(.init(key: .arrowRight), direction: .rtl, cellDate: day) == .moveDays(-1))
        #expect(pickerKeyEvent(.init(key: .pageUp, mods: .init(shift: true)), direction: .ltr, cellDate: day)
            == .moveYears(delta: -1, focusCell: true))
        #expect(pickerKeyEvent(.init(key: .escape, mods: .init(ctrl: true)), direction: .ltr, cellDate: day) == nil)
        #expect(pickerKeyEvent(.init(key: .space), direction: .ltr, cellDate: day) == .select(day))
        #expect(dateTimeSegments(.dmy, .h12, showSeconds: true).map(\.keySuffix)
            == ["day", "month", "year", "hour", "minute", "second", "period"])
    }

    @Test func timeSlotsUseDynamicLensesKeyboardAndAccessibility() throws {
        struct Model {
            var times = [TimeFieldState(TimeValue(9, 0, 0)), TimeFieldState(TimeValue(8, 0, 0))]
            var index = 0
            var twelve = false
            var readOnly = false
            var disabled = false
            var rtl = false
            var commits: [TimeValue?] = []
            var changes: [TimeValue?] = []
        }
        let lens = Headless.Lens<TimeFieldState>(
            get: { (state: Model) in state.times[state.index] },
            set: { state, value in state.times[state.index] = value }
        )
        let change = Headless.Notify<TimeValue?> { (s: inout Model, value, _) in s.changes.append(value) }
        let rt = Runtime(state: Model(), viewport: Vec2(420, 180), pixelScale: 1) { state, _ in
            let field = Headless.TimeField<Model>(state.times[state.index]).key("alarm").label("Alarm")
                .hour12(state.twelve).showSeconds(true).readOnly(state.readOnly).disabled(state.disabled)
                .container(row().key("shell").gap(4)).segmentsContainer(row().key("parts").gap(3))
                .leading(text("From")).trailing(text("local"))
                .renderSegment { part in
                    row().size(36, 24).child(text(part.display).key("display").a11yHidden())
                }
                .renderSeparator { text($0 == .colon ? "·" : " ").a11yHidden() }
                .onEditLens(lens).onChangeHandler(change).onCommit { $0.commits.append($1) }
                .build()
            return col().p(8).dir(state.rtl ? .rtl : .ltr).child(field)
        }
        let driver = Driver(rt)
        #expect(driver.info("shell")?.role == .group)
        #expect(driver.info("shell")?.label == "Alarm")
        #expect(driver.info("parts") != nil)
        #expect(driver.info("alarm-hour")?.role == .spinbutton)
        #expect(driver.info("alarm-hour")?.label == "Hour")
        #expect(driver.a11yVal("alarm-hour") == "09")
        driver.click("alarm-hour")
        #expect(driver.focusedKey() == "alarm-hour")
        driver.type("143045")
        #expect(rt.state.times[0].value == TimeValue(14, 30, 45))
        #expect(driver.focusedKey() == "alarm-second")
        driver.update { $0.rtl = true }
        driver.send(.arrowRight)
        #expect(driver.focusedKey() == "alarm-minute")
        driver.send(.arrowLeft)
        #expect(driver.focusedKey() == "alarm-second")
        driver.update { $0.twelve = true }
        #expect(driver.action("alarm-minute", .setValue, .number(45)))
        #expect(rt.state.times[0].value == TimeValue(14, 45, 45))
        #expect(driver.action("alarm-period", .increment))
        #expect(rt.state.times[0].value == TimeValue(2, 45, 45))
        #expect(rt.state.commits.last == TimeValue(2, 45, 45))
        #expect(rt.state.changes.last == TimeValue(2, 45, 45))
        driver.update { $0.readOnly = true; $0.rtl = false }
        rt.settleAll()
        driver.tick()
        driver.click("alarm-hour")
        #expect(driver.focusedKey() == "alarm-hour")
        driver.send(.arrowUp)
        #expect(rt.state.times[0].value == TimeValue(2, 45, 45))
        driver.send(.arrowRight)
        #expect(driver.focusedKey() == "alarm-minute")
        driver.update { $0.readOnly = false; $0.index = 1 }
        #expect(driver.action("alarm-minute", .increment))
        #expect(rt.state.times[1].value == TimeValue(8, 1, 0))
        #expect(rt.state.times[0].value == TimeValue(2, 45, 45))
        driver.update { $0.disabled = true }
        #expect(driver.info("alarm-hour")?.focusable == false)
    }

    @Test func calendarSlotsRetainGridRolesAndRovingState() throws {
        struct Model {
            var picker = DatePickerState(DateValue(2026, 4, 15))
            var selected: [DateValue] = []
            var escapes = 0
        }
        let start = try #require(DateValue(2026, 4, 15))
        let rt = Runtime(state: Model(), viewport: Vec2(380, 320), pixelScale: 1) { state, _ in
            Headless.DatePicker<Model>(state.picker).key("calendar").today(start).min(DateValue(2026, 4, 1)!)
                .isDisabled { $0.weekday == .sunday }
                .rootContainer(col().gap(8)).headerContainer(row().gap(6))
                .weekdaysRow(row()).gridContainer(col()).renderWeekRow { _ in row() }
                .renderHeading { text($0.title).w(110) }
                .renderNav { info in row().size(30, 22).child(text(info.action.defaultText)) }
                .renderWeekday { info in row().size(32, 22).child(text(info.weekday.shortName)) }
                .renderDay { info in row().size(32, 24).child(text(String(info.day.date.day)).a11yHidden()) }
                .renderEmptyCell { el().size(32, 24) }
                .onEdit(\.picker).onSelect { $0.selected.append($1) }
                .onEscapeHandler(TxHandler { (s: inout Model) in s.escapes += 1 }).build()
        }
        let driver = Driver(rt)
        #expect(driver.info("calendar-grid")?.role == .grid)
        #expect(driver.info("calendar-wd-0")?.role == .columnHeader)
        #expect(driver.info("calendar-wd-0")?.label == "Sunday")
        #expect(driver.info("calendar-prev-month")?.focusable == false)
        #expect(driver.info(dayKey("calendar", start))?.role == .gridCell)
        driver.click("calendar-day-2026-04-12")
        #expect(rt.state.selected.isEmpty)
        driver.click(dayKey("calendar", start))
        #expect(rt.state.selected == [start])
        driver.send(.arrowRight)
        #expect(driver.focusedKey() == "calendar-day-2026-04-16")
        driver.send(.enter)
        #expect(rt.state.picker.selected == DateValue(2026, 4, 16))
        #expect(rt.state.selected == [start, DateValue(2026, 4, 16)!])
        driver.send(.end)
        #expect(rt.state.picker.focused == DateValue(2026, 4, 18))
        driver.send(.pageDown)
        #expect(rt.state.picker.viewMonth == CalendarMonth(2026, 5))
        #expect(rt.state.picker.focused == DateValue(2026, 5, 18))
        driver.send(.pageUp)
        #expect(driver.focusedKey() == "calendar-day-2026-04-18")
        driver.send(.escape)
        #expect(rt.state.escapes == 1)
    }

    @Test func embeddedCalendarCommitsAndRestoresFocus() throws {
        struct Model {
            var date: DateFieldState
            var due: DateTimeFieldState
            var changes: [DateTimeValue?] = []
        }
        let day = try #require(DateValue(2026, 4, 15)), time = try #require(TimeValue.hm(14, 30))
        let initial = Model(date: DateFieldState(day), due: DateTimeFieldState(DateTimeValue(day, time)))
        let rt = Runtime(state: initial, viewport: Vec2(480, 480), pixelScale: 1) { state, _ in
            var layer: [El<Model>] = []
            let field = Headless.DateField(state.date, \Model.date).key("from").label("Start date")
                .renderSegment { row().size(36, 20).child(text($0.display).a11yHidden()) }
                .renderPickerButton { _ in row().size(20, 20).child(text("v").a11yHidden()) }
                .build(layer: &layer)
            let due = Headless.DateTimeField(state.due, \Model.due).key("due").label("Due")
                .renderSegment { row().size(36, 20).child(text($0.display).a11yHidden()) }
                .renderPickerButton { _ in row().size(20, 20).child(text("v").a11yHidden()) }
                .onChange { $0.changes.append($1) }.buildWithPicker(layer: &layer)
            return RuneKit.root(col().p(8).gap(12).child(field).child(due), layer)
        }
        let driver = Driver(rt)
        driver.click("from-year")
        driver.send(.arrowDown, mods: Mods(alt: true))
        #expect(rt.state.date.isPickerOpen)
        #expect(driver.focusedKey() == dayKey("from-calendar", day))
        driver.send(.escape)
        #expect(!rt.state.date.isPickerOpen)
        #expect(driver.focusedKey() == "from-picker")
        driver.click("due-picker")
        #expect(rt.state.due.isPickerOpen)
        driver.send(.arrowRight)
        driver.send(.enter)
        let expected = DateTimeValue(DateValue(2026, 4, 16)!, time)
        #expect(!rt.state.due.isPickerOpen)
        #expect(rt.state.due.value == expected)
        #expect(rt.state.changes == [expected])
        #expect(driver.focusedKey() == "due-picker")
    }

    @Test func defaultsCustomPopoverAndNoBindingFallback() throws {
        let day = try #require(DateValue(2026, 4, 15))
        struct Model { var date = DateFieldState(); var keys = 0 }
        var model = Model()
        model.date.setValue(day)
        _ = model.date.openPicker(nil)
        let (field, popover) = Headless.DateField(model.date, \Model.date).key("date").buildParts()
        var spec = try #require(popover)
        #expect(field.keyId == "date")
        #expect(spec.calendarKey == "date-calendar" && spec.isOpen)
        #expect(spec.closeTxHandler != nil && spec.dismiss("outside", escape: false) != nil)
        let taken = spec.takePicker()
        let picker = try #require(taken)
        let again = spec.takePicker()
        #expect(again == nil)
        #expect(picker.build().keyId == "date-calendar")
        let rt = Runtime(state: Model(), viewport: Vec2(360, 480), pixelScale: 1) { state, _ in
            var layer: [El<Model>] = []
            let time = Headless.TimeField<Model>(.empty()).key("t").onKey { state, _, _ in
                state.keys += 1
                return true
            }.build()
            return RuneKit.root(col().gap(12)
                .child(time)
                .child(Headless.DateField<Model>(state.date).key("d").build(layer: &layer))
                .child(Headless.DateTimeField<Model>(.empty()).key("dt").build())
                .child(Headless.DatePicker<Model>(DatePickerState(day)).key("cal").build()), layer)
        }
        let driver = Driver(rt)
        #expect(driver.info("t-hour")?.role == .spinbutton)
        #expect(driver.info("d-year")?.role == .spinbutton)
        #expect(driver.info("dt-minute")?.role == .spinbutton)
        #expect(driver.info("cal-grid")?.role == .grid)
        driver.click("t-hour")
        driver.send(.arrowUp)
        #expect(rt.state.keys == 1)
    }
}

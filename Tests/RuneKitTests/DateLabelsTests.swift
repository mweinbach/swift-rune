import Rune
import RuneKit
import Testing

@MainActor
@Suite("Localized calendar labels and segmented controls")
struct DateLabelsTests {
    private typealias Driver = Sync3355KitDateTimeTimeFieldTests.Driver<Model>
    private struct Model {
        var picker = DatePickerState.forMonth(2026, 4)
        var date = DateFieldState(nil)
        var time = TimeFieldState(TimeValue(13, 15, 30))
        var both = DateTimeFieldState(nil)
    }

    private func japanese() -> DateLabels {
        DateLabels()
            .months((1...12).map { "\($0)月" })
            .monthsShort((1...12).map { String($0) })
            .weekdaysShort(["日", "月", "火", "水", "木", "金", "土"])
            .weekdaysFull(["日曜日", "月曜日", "火曜日", "水曜日", "木曜日", "金曜日", "土曜日"])
            .monthTitlePattern("{year}年{month}")
            .dayLabelPattern("{year}年{month}{day}日 ({weekday})")
            .prevYear("前年").prevMonth("前月").nextMonth("翌月").nextYear("翌年")
            .calendar("カレンダー").chooseDate("日付を選択")
            .year("年").month("月").day("日").hour("時").minute("分").second("秒")
            .period("午前/午後").am("午前").pm("午後").empty("空")
            .yearPlaceholder("年年年年").monthPlaceholder("月月").dayPlaceholder("日日")
            .timePlaceholder("＊＊")
    }

    @Test func defaultLabelsPreserveCivilDateNamesVerbatim() throws {
        let labels = DateLabels()
        for month in UInt8(1)...12 {
            let sample = try #require(CalendarMonth(2001, month))
            #expect(labels.monthTitle(sample) == sample.title)
            #expect(labels.gridLabel(sample) == "Calendar, \(sample.title)")
            #expect(labels.dayLabel(sample.firstDay) == sample.firstDay.fullLabel)
        }
        #expect(labels.monthName(0).isEmpty && labels.monthShortName(13).isEmpty)
        for day in Weekday.allCases {
            #expect(labels.weekdayFull(day) == day.fullName)
            #expect(labels.weekdayShort(day) == day.shortName)
        }
        for action in CalendarNavAction.allCases { #expect(labels.navLabel(action) == action.label) }
        for part in dateTimeSegments(.ymd, .h12, showSeconds: true) {
            #expect(labels.dateTimeSegmentLabel(part) == part.label)
        }
        #expect(labels.datePlaceholder(.year) == "----")
        #expect(labels.datePlaceholder(.day) == "--")
        #expect(labels.timePlaceholderText == "--")
        #expect(labels.amLabel == "AM" && labels.pmLabel == "PM")
    }

    @Test func patternTokensAndCustomFormattersReceiveActiveTables() throws {
        let day = try #require(DateValue(2026, 4, 15))
        let month = CalendarMonth.fromDate(day)
        let jp = japanese()
        #expect(month.titleWith(jp) == "2026年4月")
        #expect(day.fullLabelWith(jp) == "2026年4月15日 (水曜日)")
        #expect(jp.gridLabel(month) == "カレンダー, 2026年4月")
        #expect(jp.monthTitlePattern("{month_short}/{year}").monthTitle(month) == "4/2026")
        #expect(jp.dayLabelPattern("{weekday_short}/{day}/{month_short}").dayLabel(day) == "水/15/4")
        let sample = try #require(DateValue(8, 2, 29))
        #expect(sample.fullLabelWith(jp).hasPrefix("0008年2月29日"))
        let es = DateLabels()
            .months(["enero", "febrero", "marzo", "abril", "mayo", "junio",
                     "julio", "agosto", "septiembre", "octubre", "noviembre", "diciembre"])
            .formatMonthTitle { "\($1.monthName($0.month)) de \($0.year)" }
            .formatDayLabel { "\($0.day) de \($1.monthName($0.month)) de \($0.year)" }
            .formatGridLabel { "\($1.calendarLabel) \($1.monthTitle($0))" }
            .calendar("Calendario")
        #expect(month.titleWith(es) == "abril de 2026")
        #expect(day.fullLabelWith(es) == "15 de abril de 2026")
        #expect(es.gridLabel(month) == "Calendario abril de 2026")
    }

    @Test(arguments: [false, true])
    func labelsApplyAcrossCalendarsAndEmbeddedFields(styled: Bool) throws {
        let labels = japanese()
        let day = try #require(DateValue(2026, 4, 15))
        let runtime = Runtime(state: Model(), viewport: Vec2(640, 860), pixelScale: 1) { state, _ -> El<Model> in
            var layer: [El<Model>] = []
            let kit = Kit.neutral(dark: false)
            let date = DateField<Model>(key: "date", state.date, \.date).labels(labels).today(day)
            let time = TimeField<Model>(key: "time", state.time, \.time).labels(labels).hour12(true).showSeconds(true)
            let pair = DateTimeField<Model>(key: "both", state.both, \.both).labels(labels).hour12(true)
            let picker = DatePicker<Model>(key: "cal", state.picker, \.picker).labels(labels)
            let view: El<Model> = col().p(16).gap(6)
                .child(styled ? date.build(kit, layer: &layer) : date.build(layer: &layer))
                .child(styled ? time.build(kit) : time.build())
                .child(styled ? pair.buildWithPicker(kit, layer: &layer) : pair.buildWithPicker(layer: &layer))
                .child(styled ? picker.build(kit) : picker.build())
            return RuneKit.root(view, layer)
        }
        let d = Driver(runtime)
        #expect(d.info("cal-grid")?.label == "カレンダー, 2026年4月")
        #expect(d.info("cal-prev-year")?.label == "前年")
        #expect(d.info("cal-prev-month")?.label == "前月")
        #expect(d.info("cal-next-month")?.label == "翌月")
        #expect(d.info("cal-next-year")?.label == "翌年")
        #expect(d.info("cal-wd-0")?.label == "日曜日")
        #expect(d.info("cal-wd-3")?.label == "水曜日")
        #expect(d.info(dayKey("cal", day))?.label == "2026年4月15日 (水曜日)")
        #expect(d.info("date-picker")?.label == "日付を選択")
        #expect(d.info("date-year")?.label == "年")
        #expect(d.info("date-month")?.label == "月")
        #expect(d.info("date-day")?.label == "日")
        #expect(d.info("date-year")?.a11yValue == "空")
        #expect(d.info("time-hour")?.label == "時")
        #expect(d.info("time-minute")?.label == "分")
        #expect(d.info("time-second")?.label == "秒")
        #expect(d.info("time-period")?.label == "午前/午後")
        #expect(d.info("time-period")?.a11yValue == "午後")
        #expect(d.info("both-year")?.label == "年")
        #expect(d.info("both-minute")?.a11yValue == "空")
        #expect(d.info("both-period")?.a11yValue == "空")
        #expect(d.info("both-picker")?.label == "日付を選択")
        let texts = runtime.elements().compactMap(\.text)
        for value in ["2026年4月", "水", "年年年年", "月月", "日日", "＊＊", "午後"] {
            #expect(texts.contains(value))
        }
        d.click("date-picker")
        #expect(runtime.state.date.isPickerOpen)
        #expect(d.info("date-calendar-grid")?.label == "日付を選択")
        #expect(d.info(dayKey("date-calendar", day))?.label == "2026年4月15日 (水曜日)")
        #expect(d.info("date-calendar-next-month")?.label == "翌月")
        d.send(.escape)
        #expect(!runtime.state.date.isPickerOpen)
    }

    @Test func renderedSlotNamesWinAndBlankNamesFallBackToLocalization() throws {
        let labels = japanese()
        let runtime = Runtime(state: Model(), viewport: Vec2(480, 600), pixelScale: 1) { state, _ -> El<Model> in
            let picker = DatePicker<Model>(key: "cal", state.picker)
                .labels(labels)
                .gridContainer(col().label("Timing"))
                .renderNav { nav in row().size(24, 20).label("Nav \(nav.label)") }
                .renderWeekday { day in row().size(24, 20).label("Column \(day.weekday.shortName)") }
                .renderDay { day in row().size(24, 20).label("Number \(day.day.date.day)") }
                .build()
            let (field, _) = DateField<Model>(key: "date", state.date).labels(labels)
                .renderSegment { part in
                    row().size(40, 20).label(part.segment == .year ? "Custom year" : "  ")
                        .child(text(part.label).a11yHidden())
                }
                .renderPickerButton { _ in row().size(40, 20).label("Trigger") }
                .buildParts()
            return col().child(picker).child(field)
        }
        let d = Driver(runtime)
        #expect(d.info("cal-grid")?.label == "Timing")
        #expect(d.info("cal-next-year")?.label == "Nav 翌年")
        #expect(d.info("cal-wd-1")?.label == "Column Mo")
        #expect(d.info(dayKey("cal", DateValue(2026, 4, 15)!))?.label == "Number 15")
        #expect(d.info("date-year")?.label == "Custom year")
        #expect(d.info("date-month")?.label == "月")
        #expect(d.info("date-picker")?.label == "Trigger")
    }
}

import Rune
import Testing
@testable import RuneKit

@MainActor
@Suite("Calendar ranges and two-pick selection")
struct DateRangeTests {
    private typealias Driver = Sync3355KitDateTimeTimeFieldTests.Driver<Model>

    private struct Model {
        var picker = DatePickerState.forMonthRange(2026, 4)
        var anchors: [DateValue] = []
        var ranges: [DateRange] = []
        var singles: [DateValue] = []
        var disabled: DateValue?
        var escapes = 0
    }

    private func date(_ day: UInt8, _ month: UInt8 = 4) -> DateValue {
        DateValue(2026, month, day)!
    }

    @Test func endpointsAndNormalization() throws {
        let first = date(30, 3)
        let last = date(2)
        var range = DateRange(last, first)
        #expect(range.start == first)
        #expect(range.end == last)
        #expect(range.role(first) == .start)
        #expect(range.role(last) == .end)
        #expect(range.role(date(1)) == .middle)
        #expect(range.role(date(3)) == .none)
        #expect(range.contains(first) && range.contains(last))
        #expect(range.intoInclusive() == first...last)
        #expect(range.description == "2026-03-30..=2026-04-02")
        range.start = last
        range.end = first
        #expect(range.normalized == DateRange(first, last))
        #expect(range.contains(date(1)))
        #expect(range.role(last) == .end)
        #expect(range.description == "2026-03-30..=2026-04-02")
        let single = DateRange.single(first)
        #expect(single.isSingle)
        #expect(single.role(first) == .single)
        #expect(RangeRole.single.isStart && RangeRole.single.isEnd && RangeRole.single.isEndpoint)
        #expect(!RangeRole.middle.isStart && !RangeRole.middle.isEndpoint && RangeRole.middle.isInRange)
        #expect(!RangeRole.none.isInRange)
        #expect(DatePickerState.newRange(range).focused == first)
    }

    @Test func committedValueSurvivesCancellationAndKeyboardPreviewDisplacesHover() {
        let previous = DateRange(date(2), date(4))
        var state = CalendarRangeState(previous)
        #expect(state.pick(date(10)) == nil)
        #expect(state.selected == previous)
        #expect(state.isSelected(date(10)))
        #expect(!state.isSelected(date(3)))
        state.setHovered(date(5))
        state.clearHovered(date(6))
        #expect(state.previewRange == DateRange(date(5), date(10)))
        #expect(state.dayRole(date(5)).role == .start)
        #expect(state.dayRole(date(10)).role == .end)
        #expect(state.dayRole(date(7)).preview)
        #expect(!state.dayRole(date(3)).preview)
        state.setPreviewFocus(date(13))
        #expect(state.hovered == nil)
        #expect(state.activeRange == DateRange(date(10), date(13)))
        #expect(state.cancelAnchor() == true)
        #expect(state.cancelAnchor() == false)
        #expect(state.previewRange == nil)
        #expect(state.activeRange == previous)
        #expect(state.isSelected(date(3)))
        #expect(state.commitWith(date(8)) == .single(date(8)))
        state.startAnchor(date(17))
        #expect(state.pick(date(10)) == DateRange(date(10), date(17)))
        state.startAnchor(date(8))
        state.setHovered(date(7))
        state.clearPreview()
        #expect(state.previewRange == .single(date(8)))
    }

    @Test func stateMachineRevalidatesTheAnchorAndClampsNavigation() {
        var picker = DatePickerState.newRange()
        let bounds = DateConstraints.normalized(date(3), date(15), { $0.day == 11 })
        func step(_ event: DatePickerEvent) -> [DatePickerEffect] {
            Array(picker.stepWithConstraints(event, firstDayOfWeek: .monday, constraints: bounds))
        }
        #expect(step(.select(date(2))).isEmpty)
        #expect(step(.select(date(15))) == [.rangeAnchor(date(15))])
        #expect(step(.moveDays(30)) == [.focusDate(date(15))])
        #expect(step(.moveDays(-4)) == [.focusDate(date(11))])
        #expect(picker.previewRange == .single(date(15)))
        #expect(step(.select(date(11))).isEmpty)
        #expect(step(.moveDays(-60)) == [.focusDate(date(3))])
        #expect(step(.select(date(3))) == [.rangeSelected(DateRange(date(3), date(15)))])
        #expect(step(.select(date(3))) == [.rangeAnchor(date(3))])
        #expect(step(.escape) == [.rangeCancelled])
        #expect(step(.escape) == [.dismiss])
        picker.step(.select(date(1)), firstDayOfWeek: .monday, min: nil, max: nil)
        #expect(step(.select(date(8))) == [.rangeAnchor(date(8))])
        #expect(step(.select(date(8))) == [.rangeSelected(.single(date(8)))])
        picker.setSelectedRange(DateRange(date(9), date(6)))
        #expect(picker.focused == date(6))
        #expect(step(.select(date(15))) == [.rangeAnchor(date(15))])
        picker.setSelectionMode(.single)
        #expect(picker.previewRange == nil)
        #expect(picker.selectedRange == DateRange(date(6), date(9)))
        #expect(step(.select(date(12))) == [.selected(date(12))])
        #expect(picker.selected == date(12))
    }

    private func mount(styled: Bool, model: Model = Model()) -> Driver {
        let rt = Runtime(state: model, viewport: Vec2(400, 400), pixelScale: 1) { s, _ in
            let picker = DatePicker<Model>(key: "rp", s.picker, \.picker)
                .min(DateValue(2026, 4, 1)!).max(DateValue(2026, 5, 29)!)
                .isDisabled { $0 == s.disabled }
                .onRangeAnchorHandler(.init { (s: inout Model, date, _) in s.anchors.append(date) })
                .onSelectRangeTx { s, range, _ in s.ranges.append(range) }
                .onEscape { s, _ in s.escapes += 1 }
                .onSelect { s, value in s.singles.append(value) }
            let grid = styled ? picker.build(.neutral(dark: true)) : picker
                .renderDay { day in
                    row().size(32, 28)
                        .child(text(String(day.day.date.day)).a11yHidden())
                        .description(day.inRange ? "in" : "out")
                }.build()
            return col().p(8).child(grid)
        }
        return Driver(rt)
    }

    private func hover(_ driver: Driver, _ date: DateValue) throws {
        let rect = try #require(driver.info(dayKey("rp", date))?.rect)
        driver.rt.pointerMove(to: Vec2(rect[0] + rect[2] / 2, rect[1] + rect[3] / 2), at: driver.t)
        driver.tick()
    }

    private func node(_ tree: AccessibilityNode, _ key: String) -> AccessibilityNode? {
        if tree.id == key { return tree }
        for child in tree.children {
            if let hit = node(child, key) { return hit }
        }
        return nil
    }

    private func hasPoliteMessage(_ tree: AccessibilityNode, _ message: String) -> Bool {
        if tree.liveRegion == .polite && tree.label?.contains(message) == true { return true }
        return tree.children.contains { hasPoliteMessage($0, message) }
    }

    @Test(arguments: [false, true])
    func hoverReverseCommitAndKeyboardMonthJump(styled: Bool) throws {
        let driver = mount(styled: styled)
        let rt = driver.rt
        #expect(node(rt.accessibilityTree(), "rp-grid")?.isMultiselectable == true)
        driver.click(dayKey("rp", date(12)))
        #expect(rt.state.anchors == [date(12)])
        #expect(hasPoliteMessage(rt.accessibilityTree(), "Range start Sunday, April 12, 2026. Select end date."))
        #expect(driver.info("rp-grid")?.a11yDescription == "Range start Sunday, April 12, 2026, select end date")
        try hover(driver, date(16))
        #expect(rt.state.picker.previewRange == DateRange(date(12), date(16)))
        #expect(driver.info(dayKey("rp", date(16)))?.a11yDescription == "Range end preview")
        #expect(driver.info(dayKey("rp", date(14)))?.itemSelected == false)
        rt.pointerLeave(at: driver.t)
        driver.tick()
        #expect(rt.state.picker.previewRange == .single(date(12)))
        try hover(driver, date(8))
        #expect(driver.info(dayKey("rp", date(10)))?.a11yDescription == "In range preview")
        #expect(driver.info(dayKey("rp", date(12)))?.itemSelected == true)
        driver.click(dayKey("rp", date(8)))
        let expected = DateRange(date(8), date(12))
        #expect(rt.state.ranges == [expected])
        #expect(rt.state.picker.selectedRange == expected)
        #expect(driver.info(dayKey("rp", date(8)))?.a11yDescription == "Range start")
        #expect(driver.info(dayKey("rp", date(12)))?.a11yDescription == "Range end")
        let tree = rt.accessibilityTree()
        for day: UInt8 in 8...12 {
            let key = dayKey("rp", date(day))
            #expect(driver.info(key)?.itemSelected == true)
            #expect(node(tree, key)?.isSelected == true)
        }
        #expect(hasPoliteMessage(tree, "Selected range Wednesday, April 8, 2026 to Sunday, April 12, 2026"))
        driver.send(.text(" "))
        #expect(rt.state.picker.rangeAnchor == date(8))
        driver.send(.pageDown)
        let crossMonth = DateRange(date(8), date(8, 5))
        #expect(rt.state.picker.previewRange == crossMonth)
        driver.send(.enter)
        #expect(rt.state.picker.selectedRange == crossMonth)
        #expect(driver.info(dayKey("rp", date(1, 5)))?.itemSelected == true)
        #expect(driver.info(dayKey("rp", date(9, 5)))?.itemSelected == false)
        driver.send(.space)
        driver.send(.escape)
        #expect(rt.state.picker.selectedRange == crossMonth && rt.state.picker.rangeAnchor == nil)
        #expect(rt.state.escapes == 0 && rt.state.singles.isEmpty)
        #expect(hasPoliteMessage(rt.accessibilityTree(), "Cancelled range selection"))
        driver.send(.escape)
        #expect(rt.state.escapes == 1)
    }

    @Test func disabledMiddleIsAnnouncedWithoutBecomingSelected() throws {
        let driver = mount(styled: true, model: Model(disabled: date(12)))
        driver.click(dayKey("rp", date(10)))
        driver.click(dayKey("rp", date(14)))
        #expect(driver.info(dayKey("rp", date(12)))?.itemSelected == false)
        #expect(driver.info(dayKey("rp", date(12)))?.a11yDescription == "In selected range")
        driver.click(dayKey("rp", date(18)))
        driver.click(dayKey("rp", date(18)))
        #expect(driver.rt.state.picker.selectedRange == DateRange.single(date(18)))
        #expect(driver.info(dayKey("rp", date(18)))?.a11yDescription == "Range start and end")
    }

    @Test func singleDateModeHasNoRangeSemantics() throws {
        let driver = mount(styled: true, model: Model(picker: .forMonth(2026, 4)))
        #expect(node(driver.rt.accessibilityTree(), "rp-grid")?.isMultiselectable != true)
        try hover(driver, date(9))
        driver.click(dayKey("rp", date(9)))
        #expect(driver.rt.state.singles == [date(9)])
        #expect(driver.rt.state.anchors.isEmpty && driver.rt.state.ranges.isEmpty)
        #expect(driver.rt.state.picker.previewRange == nil)
        #expect(driver.info(dayKey("rp", date(9)))?.a11yDescription == nil)
    }
}

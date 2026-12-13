import Testing
import RuneHeadless

@Suite struct HeadlessDateTimeImportTests {
    @Test func unstyledFieldsCalendarAndEditReducersAreAvailableStandalone() throws {
        struct Model {
            var time = TimeFieldState.empty()
            var date = DateFieldState.empty()
            var due = DateTimeFieldState.empty()
        }
        let model = Model()
        let time = TimeField<Model>(model.time).key("clock").onEditLens(Lens(\Model.time))
        #expect(time.build().keyId == "clock")
        let date = DateField(model.date, \Model.date).key("date")
        #expect(date.buildParts().1?.pickerButtonKey == "date-picker")
        let due = DateTimeField(model.due, \Model.due).key("due").dateOrder(.dmy).hourCycle(.h12)
        #expect(due.build().keyId == "due")
        let start = try #require(DateValue(2026, 4, 15))
        #expect(startOfWeek(start, .monday) == DateValue(2026, 4, 13))
        let picker = DatePicker<Model>(DatePickerState(start)).key("dates")
        #expect(picker.build().keyId == "dates")
        #expect(dateSegments(.mdy) == [.month, .day, .year])
        #expect(timeSegments(.h12, showSeconds: true) == [.hour, .minute, .second, .period])
        var phase: SegmentEditPhase<DateSegment> = .idle
        stepSegmentPhase(&phase, .segmentFocused(.month))
        #expect(phase.activeSegment == .month)
    }
}

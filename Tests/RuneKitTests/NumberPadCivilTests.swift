#if !RuneKitCoreOnly || RuneKitNumberPad
import Rune
@testable import RuneKit
import Testing

@Suite("Civil date and time keypad buffers")
struct NumberPadCivilTests {
    private func type<Buffer: PadEntryBuffer>(_ digits: String, into draft: inout Buffer) {
        for digit in digits.utf8 {
            let outcome = draft.pushDigit(digit - 48)
            #expect(outcome != .rejected, "Failed to enter \(digits) at \(draft.formatted())")
        }
    }

    @Test func leapDatesAndYearLastFeasibility() {
        var draft = DatePadBuffer(.dmy)
        #expect(draft.activeSegment == .day)
        #expect(draft.formatted() == "__/__/____")
        #expect(draft.disabledDigit(4))
        #expect(draft.disabledDigit(10))
        #expect(draft.popDigit() == .noop)
        #expect(draft.clear() == .noop)
        #expect(draft.apply(.sign) == .rejected)
        #expect(draft.apply(.decimal) == .rejected)
        #expect(draft.apply(.action) == .submitted)
        type("29", into: &draft)
        #expect(draft.activeSegment == .month)
        type("02", into: &draft)
        #expect(draft.activeSegment == .year)
        type("202", into: &draft)
        #expect(draft.formattedWith("•") == "29/02/202•")
        for next: UInt8 in 0...9 {
            #expect(draft.disabledDigit(next) == (next % 4 != 0))
        }
        #expect(draft.pushDigit(3) == .rejected)
        #expect(draft.pushDigit(4) == .completed(DateValue(2024, 2, 29)!))
        #expect(draft.activeSegment == nil)
        #expect(draft.value == DateValue(2024, 2, 29))
        #expect(draft.digits == [2, 9, 0, 2, 2, 0, 2, 4])
        #expect(draft.disabledDigits.allSatisfy { $0 })
        #expect(draft.pushDigit(7) == .rejected)
        #expect(draft.popDigit() == .changed(nil))
        #expect(draft.value == nil)
        #expect(draft.clear() == .cleared)
        type("2902190", into: &draft)
        #expect(draft.disabledDigit(0))
        #expect(!draft.disabledDigit(4))
        #expect(!draft.disabledDigit(8))
        var nonLeap = DatePadBuffer(.mdy).min(DateValue(1896, 3, 1)).max(DateValue(1904, 2, 28))
        type("022", into: &nonLeap)
        #expect(nonLeap.disabledDigit(9))
        nonLeap.setBounds(min: DateValue(1996, 3, 1), max: DateValue(2004, 2, 28))
        #expect(!nonLeap.disabledDigit(9))
        type("92000", into: &nonLeap)
        #expect(nonLeap.value == DateValue(2000, 2, 29))
    }

    @Test func boundsAtMonthAndYearTransitions() {
        let start = DateValue(2024, 3, 15)!
        let end = DateValue(2026, 11, 20)!
        var draft = DatePadBuffer().min(start).max(end)
        #expect(draft.disabledDigits == (0...9).map { $0 != 2 })
        type("20240", into: &draft)
        #expect(draft.disabledDigit(1))
        #expect(draft.disabledDigit(2))
        #expect(!draft.disabledDigit(3))
        type("3", into: &draft)
        #expect(draft.disabledDigit(0))
        type("1", into: &draft)
        #expect(draft.disabledDigit(4))
        #expect(draft.pushDigit(5) == .completed(start))
        #expect(draft.formatted() == "2024-03-15")
        draft.setBounds(min: end, max: start)
        #expect(draft.value == nil)
        draft.setValue(nil)
        #expect(draft.disabledDigits == Array(repeating: true, count: 10))
        let mdy = DatePadBuffer.fromValue(.mdy, DateValue(1992, 4, 9))
        #expect(mdy.formatted() == "04/09/1992")
        #expect(mdy.value == DateValue(1992, 4, 9))
    }

    @Test func everyPrefixMatchesReachabilityInShortCalendarWindows() {
        // Independent oracle across a non-leap century and a leap century, with
        // both ends of each interval falling in partial months.
        for year: Int32 in [1900, 2000] {
            let lo = DateValue(year, 2, 26)!
            let hi = DateValue(year, 3, 2)!
            var possible = [lo, DateValue(year, 2, 27)!, DateValue(year, 2, 28)!]
            if year == 2000 { possible.append(DateValue(year, 2, 29)!) }
            possible += [DateValue(year, 3, 1)!, hi]
            for order in DateOrder.allCases {
                let choices = possible.map { DatePadBuffer.fromValue(order, $0).digits }
                for digits in choices {
                    var buffer = DatePadBuffer(order).min(lo).max(hi)
                    for digit in digits {
                        let prefix = buffer.digits
                        let enabled = choices.filter { $0.starts(with: prefix) }.map { $0[prefix.count] }
                        let mask = (UInt8(0)...9).map { !enabled.contains($0) }
                        #expect(buffer.disabledDigits == mask)
                        buffer.pushDigit(digit)
                    }
                    #expect(buffer.isComplete)
                }
            }
        }
    }

    @Test func timePrecisionBoundsAndMidnightRollover() {
        var draft = TimePadBuffer().showSeconds()
        #expect(draft.capacity == 6)
        #expect(draft.activeSegment == .hour)
        #expect(draft.disabledDigit(3))
        type("2", into: &draft)
        #expect(draft.disabledDigit(4))
        type("3", into: &draft)
        #expect(draft.activeSegment == .minute)
        #expect(draft.disabledDigit(6))
        type("59", into: &draft)
        #expect(draft.activeSegment == .second)
        type("5", into: &draft)
        #expect(draft.pushDigit(8) == .completed(TimeValue(23, 59, 58)!))
        #expect(draft.formatted() == "23:59:58")
        #expect(draft.stepMinutes(1) == TimeValue(0, 0, 58))
        #expect(draft.stepMinutes(-1) == TimeValue(23, 59, 58))
        draft = draft.showSeconds(false)
        #expect(draft.formatted() == "23:59")
        draft.setBounds(min: .hm(9, 0), max: .hm(17, 0))
        draft.setValue(.hm(16, 45))
        #expect(draft.stepMinutes(60) == .hm(17, 0))
        #expect(draft.stepMinutes(-600) == .hm(9, 0))
        var am = TimePadBuffer(.h12)
        #expect(am.disabledDigits == (0...9).map { $0 > 1 })
        type("123", into: &am)
        #expect(am.pushDigit(0) == .completed(TimeValue.hm(0, 30)!))
        #expect(am.formatted() == "12:30 AM")
        #expect(am.togglePm() == true)
        #expect(am.value == .hm(12, 30))
        #expect(am.formatted() == "12:30 PM")
        let sub = TimePadBuffer().min(TimeValue(9, 30, 15)).max(TimeValue(9, 30, 45))
        #expect(sub.disabledDigits == Array(repeating: true, count: 10))
        var seconds = sub.showSeconds()
        type("0930", into: &seconds)
        #expect(seconds.disabledDigits == (0...9).map { !(1...4).contains($0) })
        type("4", into: &seconds)
        #expect(seconds.disabledDigit(6))
        #expect(!seconds.disabledDigit(5))
    }

    @Test func dateTimeBoundaryReevaluatesClockWhenDayChanges() {
        let start = DateTimeValue(DateValue(2026, 6, 10)!, .hm(14, 0)!)
        let end = DateTimeValue(DateValue(2026, 6, 12)!, .hm(10, 30)!)
        var draft = DateTimePadBuffer().min(start).max(end)
        type("20260610", into: &draft)
        #expect(draft.activeSegment == .time(.hour))
        #expect(draft.disabledDigit(0))
        #expect(!draft.disabledDigit(2))
        type("1", into: &draft)
        #expect(draft.disabledDigit(3))
        #expect(!draft.disabledDigit(4))
        type("40", into: &draft)
        #expect(draft.pushDigit(5) == .completed(DateTimeValue(start.date, .hm(14, 5)!)))
        #expect(draft.formatted() == "2026-06-10 14:05")
        for _ in 0..<5 { #expect(draft.popDigit() == .changed(nil)) }
        #expect(draft.activeSegment == .date(.day))
        #expect(draft.date.len == 7)
        type("2", into: &draft)
        #expect(draft.disabledDigit(2))
        type("1030", into: &draft)
        #expect(draft.value == end)
        #expect(draft.clear() == .cleared)
        #expect(draft.clear() == .noop)
        #expect(draft.isEmpty)
        draft.setBounds(min: end, max: start)
        #expect(draft.disabledDigits.allSatisfy { $0 })
    }

    @Test func segmentMasksUseTypedPrefixAndActiveBoundary() {
        let day = DateValue(2024, 2, 29)!
        var field = DateFieldState(day)
        #expect(!dateDisabledDigits(field).contains(true))
        field.phase = .typing(segment: .day, buffer: 2, digits: 1)
        #expect(dateDisabledDigits(field, min: DateValue(2024, 2, 26)) == (0...9).map { $0 < 6 })
        field.phase = .focused(segment: .month)
        #expect(dateDisabledDigits(field, min: day)[1] == false)
        field.phase = .typing(segment: .year, buffer: 202, digits: 3)
        #expect(dateDisabledDigits(field, min: day, max: day) == (0...9).map { $0 != 4 })
        var clock = TimeFieldState(.hm(9, 30))
        clock.phase = .focused(segment: .period)
        #expect(timeDisabledDigits(clock, cycle: .h12).allSatisfy { $0 })
        clock.phase = .typing(segment: .minute, buffer: 3, digits: 1)
        #expect(timeDisabledDigits(clock, min: .hm(9, 35)) == (0...9).map { $0 < 5 })
        var dateTime = DateTimeFieldState(DateTimeValue(day, .hm(9, 30)!))
        dateTime.phase = .typing(segment: .time(.minute), buffer: 3, digits: 1)
        let min = DateTimeValue(day, .hm(9, 34)!)
        #expect(dateTimeDisabledDigits(dateTime, min: min) == (0...9).map { $0 < 4 })
        dateTime.phase = .typing(segment: .date(.day), buffer: 2, digits: 1)
        #expect(dateTimeDisabledDigits(dateTime, min: min) == (0...9).map { $0 != 9 })
    }
}
#endif

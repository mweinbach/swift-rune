#if !RuneKitCoreOnly || RuneKitWheelPicker
import Foundation
import Rune
@testable import RuneKit
import Testing

@MainActor
@Suite("Date and time wheel columns")
struct WheelCivilTests {
    @Test func dateClampReconcilesMonthLengthBeforeApplyingBounds() {
        let lo = DateValue(2023, 3, 10)!
        let hi = DateValue(2026, 11, 20)!
        var state = DateWheelState(DateValue(2024, 2, 29)!)
        let year = state.setYear(2025, min: lo, max: hi)
        #expect(year == DateValue(2025, 2, 28))
        #expect(state.day.selectedIndex == 27)
        for (y, d) in [(Int32(2024), UInt8(29)), (2025, 28)] {
            state.setValue(DateValue(y, 1, 31)!, min: lo, max: hi)
            let month = state.setMonth(2, min: lo, max: hi)
            #expect(month == DateValue(y, 2, d))
        }
        #expect(clampDateToRange(DateValue(2023, 1, 1)!, min: lo, max: hi) == lo)
        #expect(clampDateToRange(DateValue(2026, 12, 31)!, min: lo, max: hi) == hi)
        state.setValue(DateValue(2023, 2, 1)!, min: hi, max: lo)
        #expect(state.value == lo)
        #expect(state.year.selectedIndex == 0)
        #expect(state.month.selectedIndex == 2)
        #expect(state.day.selectedIndex == 9)
        let months = buildMonthOptions(2023, min: lo, max: hi, short: true)
        #expect(months[0].disabled && months[1].disabled && !months[2].disabled)
        #expect(months[2].label == "Mar")
        let days = buildDayOptions(2023, 3, min: lo, max: hi)
        #expect(days[8].disabled && !days[9].disabled)
        #expect(days[8].label == "09")
    }

    @Test func minuteGridAndRollover() {
        #expect(normalizeMinuteStep(0) == 1)
        #expect(normalizeMinuteStep(90) == 59)
        #expect(minuteOptions(15).map(\.value) == [0, 15, 30, 45])
        #expect(snapMinuteStep(22, step: 15) == (1, 15))
        #expect(snapMinuteStep(23, step: 15) == (2, 30))
        #expect(snapMinuteStep(20, step: 8) == (2, 16))
        for step in UInt8(1)...59 {
            let options = minuteOptions(step)
            for m in UInt8(0)...59 {
                let closest = options.indices.min { a, b in
                    abs(Int(options[a].value) - Int(m)) < abs(Int(options[b].value) - Int(m))
                }!
                #expect(snapMinuteStep(m, step: step) == (closest, options[closest].value))
            }
        }
        var state = TimeWheelState(.hm(23, 55)!)
        let midnight = state.stepMinuteWithRollover(1, minuteStep: 5, rolloverHour: true, cycle: .h24)
        #expect(midnight == .midnight)
        let priorDay = state.stepMinuteWithRollover(-1, minuteStep: 15, rolloverHour: true, cycle: .h24)
        #expect(priorDay == .hm(23, 45))
        state.setValue(.hm(11, 45)!, cycle: .h12, minuteStep: 15)
        let noon = state.stepMinuteWithRollover(1, minuteStep: 15, rolloverHour: true, cycle: .h12)
        #expect(noon == .noon)
        #expect(state.value.isPm)
        #expect(state.period.selectedIndex == 1)
        let sameHour = state.stepMinuteWithRollover(-1, minuteStep: 15, rolloverHour: false, cycle: .h12)
        #expect(sameHour == .hm(12, 45))
        state.setValue(TimeValue(2, 45, 19)!, cycle: .h12, minuteStep: 15)
        let reverse = state.stepMinuteWithRollover(-16, minuteStep: 15, rolloverHour: true, cycle: .h12)
        #expect(reverse == TimeValue(22, 45, 19))
    }

    @Test func settlingColumnsNotifyOnlyAfterLanding() {
        var tx = Tx()
        var date = DateWheelState(DateValue(2024, 2, 29)!)
        date.year.scrollToIndex(125, len: 201, looping: false, animated: true)
        var time = TimeWheelState(.hm(9, 0)!)
        time.minute.scrollToIndex(3, len: 4, looping: true, animated: true)
        var dates: [DateValue] = []
        var times: [TimeValue] = []
        for frame in 0...240 {
            let now = Double(frame) / 60
            if let adjusted = date.poll(now, tx: &tx) { dates.append(adjusted) }
            if let adjusted = time.poll(now, minuteStep: 15, max: .hm(9, 30)!, tx: &tx) {
                times.append(adjusted)
            }
        }
        #expect(dates == [DateValue(2025, 2, 28)!])
        #expect(date.day.selectedIndex == 27)
        #expect(times == [TimeValue.hm(9, 30)!])
        #expect(!time.minute.isSettling)
    }

    private struct App {
        var date = DateWheelState(DateValue(2024, 2, 29)!)
        var dates: [DateValue] = []
        var time = TimeWheelState(.hm(14, 45)!)
        var cycle = HourCycle.h12
        var times: [TimeValue] = []
    }

    private final class Driver {
        let rt: Runtime<App>
        var time: Double = 0

        init(_ app: App = App(), _ build: @escaping (App) -> El<App>) {
            rt = Runtime(state: app, viewport: Vec2(340, 260), pixelScale: 1, systemDark: true) { s, _ in
                col().size(340, 260).child(build(s))
            }
            rt.frame(at: 0)
        }

        func tick() {
            time += 1.0 / 60
            rt.frame(at: time)
        }

        func info(_ key: String) throws -> ElementInfo {
            try #require(rt.elements().first { !$0.exiting && $0.key == key }, "missing \(key)")
        }

        func point(_ key: String) throws -> Vec2 {
            let box = try info(key).rect
            return Vec2(box[0] + box[2] * 0.5, box[1] + box[3] * 0.5)
        }

        func click(_ key: String) throws {
            let p = try point(key)
            rt.pointerDown(at: p, at: time)
            rt.pointerUp(at: p, at: time)
            tick()
        }

        func key(_ key: Key, mods: Mods = .none) {
            _ = rt.keyDown(KeyEvent(key: key, mods: mods), at: time)
            tick()
        }

        var focused: String? { rt.elements().first { !$0.exiting && $0.focused }?.key }
        func tree(_ key: String) throws -> [String: Any] {
            let data = Data(rt.accessibilityJSON(pretty: false).utf8)
            let raw = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            func find(_ node: [String: Any]) -> [String: Any]? {
                if node["key"] as? String == key { return node }
                for child in node["children"] as? [[String: Any]] ?? [] {
                    if let match = find(child) { return match }
                }
                return nil
            }
            return try #require(find(raw), "missing \(key)")
        }
    }

    @Test func reorderedDateColumnFocusAndLeapDayClamp() throws {
        let d = Driver { s in
            DateWheel(s.date, \App.date).key("dob").label("Birth date").order(.dmy)
                .range(DateValue(2020, 1, 1)!...DateValue(2026, 12, 31)!).shortMonths()
                .onChange { app, date in app.dates.append(date) }
                .build(.neutral(dark: true))
        }
        let day = try d.info("dob-day")
        let month = try d.info("dob-month")
        let year = try d.info("dob-year")
        #expect(day.rect[0] < month.rect[0] && month.rect[0] < year.rect[0])
        let group = try d.tree("dob")
        #expect(group["name"] as? String == "Birth date")
        let yearNode = try d.tree("dob-year")
        #expect(yearNode["name"] as? String == "Year")
        for (part, value) in [("year", "2024"), ("month", "Feb"), ("day", "29")] {
            let node = try d.tree("dob-" + part)
            #expect(node["value"] as? String == value)
        }
        try d.click("dob-day")
        #expect(d.focused == "dob-day")
        d.key(.arrowRight)
        #expect(d.focused == "dob-month")
        d.key(.arrowRight)
        #expect(d.focused == "dob-year")
        d.key(.arrowDown)
        #expect(d.rt.state.date.value == DateValue(2025, 2, 28))
        #expect(d.rt.state.dates == [DateValue(2025, 2, 28)!])
    }

    @Test func switchingHourCycleRetainsTimeAndRemovesPeriod() throws {
        let d = Driver { s in
            TimeWheel(s.time, \App.time).key("alarm").label("Alarm time")
                .hourCycle(s.cycle).minuteStep(15).minuteRollover()
                .onChangeTx { app, time, _ in app.times.append(time) }
                .build(.neutral(dark: true))
        }
        let group = try d.tree("alarm")
        #expect(group["name"] as? String == "Alarm time")
        for (part, value) in [("hour", "02"), ("minute", "45"), ("period", "PM")] {
            let node = try d.tree("alarm-" + part)
            #expect(node["value"] as? String == value)
        }
        try d.click("alarm-minute")
        d.key(.arrowDown)
        #expect(d.rt.state.time.value == .hm(15, 0))
        d.key(.arrowRight)
        #expect(d.focused == "alarm-period")
        d.key(.arrowUp)
        #expect(d.rt.state.time.value == .hm(3, 0))
        d.rt.update { app, _ in app.cycle = .h24 }
        d.tick()
        let hour = try d.tree("alarm-hour")
        #expect(hour["value"] as? String == "03")
        #expect(!d.rt.accessibilityJSON().contains("alarm-period"))
        try d.click("alarm-hour")
        d.key(.arrowDown)
        #expect(d.rt.state.time.value == .hm(4, 0))
        #expect(d.rt.state.times == [.hm(15, 0)!, .hm(3, 0)!, .hm(4, 0)!])
    }

    @Test func boundedHourSkipsDisabledChoicesAndPreservesSeconds() throws {
        let d = Driver { s in
            TimeWheel(s.time).key("bounded").hour12().minuteStep(15).role(.listBox)
                .range(TimeValue(13, 30, 10)!...TimeValue(15, 0, 5)!)
                .onEdit(lens: .init(\App.time))
                .onChange { app, time in app.times.append(time) }
                .build(.neutral(dark: true))
        }
        try d.click("bounded-hour")
        d.key(.arrowDown)
        #expect(d.rt.state.time.value == TimeValue(15, 0, 5))
        d.key(.arrowDown)
        #expect(d.rt.state.time.value == TimeValue(13, 30, 10))
        d.key(.arrowRight)
        d.key(.arrowDown)
        #expect(d.rt.state.time.value == TimeValue(13, 45, 10))
    }
}
#endif

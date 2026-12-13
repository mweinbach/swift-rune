#if !RuneKitCoreOnly || RuneKitNumberPad
import Foundation
import Rune
import RuneKit
import Testing

@MainActor
@Suite("Number pad runtime")
struct NumberPadRuntimeTests {
    private struct App {
        var pin = ""
        var changes: [String] = []
        var completed: [String] = []
        var keys: [PadKey] = []
        var submits = 0
        var disabled = false
        var hold = NumberPadState()
        var date = DateFieldState()
        var time = TimeFieldState()
        var dateBuffer = DatePadBuffer()
        var timeBuffer = TimePadBuffer()
        var stampBuffer = DateTimePadBuffer()
        var kit = Kit.neutral(dark: true)
    }

    private final class Driver {
        let rt: Runtime<App>
        var time: Double = 0

        init(_ app: App = App(), _ build: @escaping (App) -> El<App>) {
            rt = Runtime(state: app, viewport: Vec2(380, 740), pixelScale: 1, systemDark: true) { s, _ in build(s) }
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

        func touch(_ key: String) throws {
            let p = try point(key)
            rt.touchDown(id: 1, at: p, time: time)
            time += 0.04
            rt.touchUp(id: 1, at: p, time: time)
            tick()
        }

        func key(_ key: Key, mods: Mods = .none) {
            _ = rt.keyDown(KeyEvent(key: key, mods: mods), at: time)
            tick()
        }

        var focused: String? { rt.elements().first { !$0.exiting && $0.focused }?.key }

        func update(_ body: (inout App) -> Void) {
            rt.update(at: time) { state, _ in body(&state) }
            tick()
        }
    }

    @Test func stringBoundPinSupportsPointerTouchCompletionAndSubmit() throws {
        let d = Driver { s in
            col().w(300).child(
                NumberPad.bind(s.pin, \App.pin).key("pin").maxLen(4).action(label: "Done")
                    .onChange { state, value, _ in state.changes.append(value) }
                    .onComplete { state, value, _ in state.completed.append(value) }
                    .onKey { state, key, _ in state.keys.append(key) }
                    .onSubmit { state, _ in state.submits += 1 }
                    .build(s.kit)
            )
        }
        try d.click("pin-1")
        try d.click("pin-2")
        try d.touch("pin-3")
        #expect(d.rt.state.pin == "123")
        #expect(d.rt.state.completed.isEmpty)
        #expect(d.rt.takeHaptics().contains(.impact(.light)))
        try d.click("pin-4")
        #expect(d.rt.state.completed == ["1234"])
        #expect(d.rt.state.changes == ["1", "12", "123", "1234"])
        #expect(d.rt.takeHaptics().contains(.success))
        try d.click("pin-5")
        #expect(d.rt.state.pin == "1234")
        #expect(d.rt.state.completed == ["1234"])
        #expect(d.rt.state.keys.last == .digit(5))
        #expect(d.rt.takeHaptics().isEmpty)
        try d.click("pin-backspace")
        #expect(d.rt.state.pin == "123")
        try d.click("pin-action")
        #expect(d.rt.state.keys.last == .action)
        #expect(d.rt.state.submits == 1)
    }

    @Test func disabledMaskPredicateAndPadStateAccumulate() throws {
        let d = Driver { s in
            col().w(310).child(
                NumberPad<App>().key("pad").disabled(s.disabled)
                    .disabledDigits([false, true]).disabledDigits((0...9).map { $0 == 7 })
                    .disabledKeys { $0 == .digit(3) || $0 == .backspace }
                    .keyState(.digit(4), .disabled).keyState(.digit(4), .hover)
                    .haptics(false).onKey { state, key, _ in state.keys.append(key) }.build(s.kit)
            )
        }
        for key in ["1", "3", "7", "backspace"] { try d.click("pad-" + key) }
        #expect(d.rt.state.keys.isEmpty)
        try d.click("pad-2")
        try d.click("pad-4")
        #expect(d.rt.state.keys == [.digit(2), .digit(4)])
        #expect(d.rt.takeHaptics().isEmpty)
        d.update { $0.disabled = true }
        try d.click("pad-2")
        #expect(d.rt.state.keys == [.digit(2), .digit(4)])
        #expect(try d.info("pad").disabled)
    }

    @Test func finalPerKeyOverrideControlsBothVisualsAndDispatch() throws {
        let d = Driver { s in
            col().w(310).child(
                NumberPad<App>().key("pad")
                    .keyState(.digit(2), .disabled).keyState(.digit(2), .rest)
                    .keyState(.digit(3), .rest).keyState(.digit(3), .disabled)
                    .onKey { state, key, _ in state.keys.append(key) }.build(s.kit)
            )
        }
        #expect(try d.info("pad-2").disabled == false)
        #expect(try d.info("pad-3").disabled)
        try d.click("pad-2")
        try d.click("pad-3")
        #expect(d.rt.state.keys == [.digit(2)])
    }

    @Test func actionPlacementAndEqualGridTracks() throws {
        let d = Driver { s in
            col().w(316).gap(16)
                .child(NumberPad<App>().key("auto").gap(8).decimal().action(label: "Submit amount").build(s.kit))
                .child(NumberPad<App>().key("br").gap(8).action(label: "OK").actionPlacement(.bottomRight).build(s.kit))
        }
        for key in ["auto-1", "auto-2", "auto-3"] {
            let rect = try d.info(key).rect
            #expect(abs(rect[2] - 100) < 0.5)
            #expect(abs(rect[3] - 52) < 0.5)
        }
        let action = try d.info("auto-action").rect
        let zero = try d.info("auto-0").rect
        #expect(action[1] > zero[1] + zero[3] - 0.5)
        #expect(abs(action[2] - 316) < 0.5)
        let left = try d.info("br-backspace").rect
        let center = try d.info("br-0").rect
        let right = try d.info("br-action").rect
        #expect(left[0] < center[0] && center[0] < right[0])
    }

    @Test func heldClearSuppressesOnlyTrailingTapAndCancelsOutside() throws {
        let d = Driver(App(pin: "9876")) { s in
            col().w(310).child(NumberPad.bind(s.pin, \App.pin).key("hold")
                .holdState(s.hold, \.hold).backspaceHold(.clear).build(s.kit))
        }
        try d.click("hold-backspace")
        #expect(d.rt.state.pin == "987")
        let point = try d.point("hold-backspace")
        d.rt.pointerDown(at: point, at: d.time)
        d.tick()
        #expect(d.rt.state.hold.isHolding)
        let due = try #require(d.rt.state.hold.due?.due)
        d.time = due + 0.01
        let emitted = d.rt.state.hold.poll(d.time)
        #expect(emitted == [.clear])
        d.rt.state.pin = "42"
        d.rt.pointerUp(at: point, at: d.time)
        d.tick()
        #expect(d.rt.state.pin == "42")
        try d.click("hold-backspace")
        #expect(d.rt.state.pin == "4")
        d.rt.pointerDown(at: point, at: d.time)
        d.tick()
        d.rt.pointerMove(to: Vec2(20, 20), at: d.time)
        d.tick()
        #expect(!d.rt.state.hold.isHolding)
        d.rt.pointerUp(at: Vec2(20, 20), at: d.time)
    }

    @Test func focusRoutingKeepsSegmentFocusAndRespectsPrefixMasks() throws {
        let d = Driver { s in
            var overlays: [El<App>] = []
            let date = DateField(s.date, \App.date).key("birth").label("Birth date")
                .dateOrder(.ymd).build(s.kit, layer: &overlays)
            let time = TimeField(s.time, \App.time).key("alarm").label("Alarm").hourCycle(.h12).build(s.kit)
            let pad = NumberPad<App>.forDateField(s.date, min: DateValue(1900, 1, 1), max: DateValue(2026, 12, 31))
                .key("kp").build(s.kit)
            return Kit.root(col().w(340).gap(12).child(date).child(time).child(pad), overlays: overlays)
        }
        try d.click("birth-year")
        #expect(d.focused == "birth-year")
        for digit in 0...9 {
            let button = try d.info("kp-\(digit)")
            #expect(button.disabled == !(1...2).contains(digit))
        }
        for digit in [1, 9, 9, 2] { try d.click("kp-\(digit)") }
        #expect(d.focused == "birth-month")
        try d.click("kp-1")
        #expect(dateDisabledDigits(d.rt.state.date) == (0...9).map { $0 >= 3 })
        try d.click("kp-1")
        #expect(d.focused == "birth-day")
        try d.click("kp-3")
        // The 3_ prefix can only complete as 30 in November.
        #expect(dateDisabledDigits(d.rt.state.date) == (0...9).map { $0 != 0 })
        try d.click("kp-0")
        #expect(d.rt.state.date.value == DateValue(1992, 11, 30))
        // In December the same prefix also admits the 31st.
        try d.click("birth-month")
        try d.click("kp-1")
        try d.click("kp-2")
        #expect(d.focused == "birth-day")
        try d.click("kp-3")
        #expect(dateDisabledDigits(d.rt.state.date) == (0...9).map { $0 >= 2 })
        try d.click("kp-1")
        #expect(d.rt.state.date.value == DateValue(1992, 12, 31))
        try d.click("alarm-period")
        #expect(timeDisabledDigits(d.rt.state.time, cycle: .h12).allSatisfy { $0 })
    }

    @Test func accessibleLabelsHideLetterSubtitles() throws {
        let d = Driver { s in
            col().w(316).child(NumberPad<App>().key("ak").label("Passcode keypad").letters()
                .decimal().decimalSeparator(",").negative().clearKey().action(label: "Confirm")
                .disabledKeys { $0 == .digit(9) }.build(s.kit))
        }
        let json = d.rt.accessibilityJSON(pretty: false)
        let tree = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        func node(_ key: String, in value: [String: Any]) -> [String: Any]? {
            if value["key"] as? String == key { return value }
            for child in value["children"] as? [[String: Any]] ?? [] {
                if let found = node(key, in: child) { return found }
            }
            return nil
        }
        let group = try #require(node("ak", in: tree))
        #expect(group["role"] as? String == "group")
        #expect(group["name"] as? String == "Passcode keypad")
        for digit in 0...9 {
            let button = try #require(node("ak-\(digit)", in: tree))
            #expect(button["role"] as? String == "button")
            #expect(button["name"] as? String == String(digit))
        }
        let states = node("ak-9", in: tree)?["states"] as? [String]
        #expect(states?.contains("disabled") == true)
        for (key, label) in [("backspace", "Delete"), ("clear", "Clear"), ("decimal", "Decimal separator"),
                             ("sign", "Negative sign"), ("action", "Confirm")] {
            #expect(node("ak-" + key, in: tree)?["name"] as? String == label)
        }
        #expect(!json.contains("ABC"))
        #expect(d.rt.elements().contains { $0.text == "ABC" })
    }

    @Test func statelessHoverAndPressAvoidViewCommits() throws {
        final class Counter { var runs = 0 }
        let counter = Counter()
        let d = Driver { state in
            counter.runs += 1
            return col().w(300).child(NumberPad<App>().key("zp").haptics(false).build(state.kit))
        }
        d.rt.settleAll()
        d.tick()
        let before = counter.runs
        let point = try d.point("zp-1")
        d.rt.pointerMove(to: point, at: d.time)
        d.tick()
        #expect(counter.runs == before)
        d.rt.pointerDown(at: point, at: d.time)
        d.tick()
        #expect(counter.runs == before)
        #expect(try d.info("zp-1").scale < 1)
        d.rt.pointerUp(at: point, at: d.time)
        d.tick()
        #expect(counter.runs == before)
    }

    @Test func forcedStateAndIncreasedContrastBacking() throws {
        func mount(_ kit: Kit) -> Driver {
            Driver(App(kit: kit)) { s in
                col().w(300).child(NumberPad<App>().key("hc").appearance(.minimal)
                    .keyState(.digit(5), .pressed).build(s.kit))
            }
        }
        let base = Kit.neutral(dark: true)
        let d = mount(base)
        #expect(abs(try d.info("hc-5").scale - 0.97) < 0.001)
        #expect(try d.info("hc-1").fill.a == 0)
        #expect(try d.info("hc-1").borderColor == nil)
        let contrast = mount(base.increasedContrast())
        #expect(try contrast.info("hc-1").fill.a > 0.99)
        #expect(try contrast.info("hc-1").borderColor != nil)
        var forced = base
        forced.forced = .white
        let forcedDriver = mount(forced)
        #expect(try forcedDriver.info("hc-1").borderColor != nil)
    }

    @Test func keyboardNavigationSkipsDisabledAndActivatesFocus() {
        let d = Driver { s in
            col().w(300).child(NumberPad<App>().key("kb").focusableKeys().decimal()
                .disabledKeys { $0 == .digit(6) }.action(label: "Go")
                .onKey { state, key, _ in state.keys.append(key) }.build(s.kit))
        }
        d.key(.tab)
        #expect(d.focused == "kb-1")
        d.key(.arrowRight)
        #expect(d.focused == "kb-2")
        d.key(.arrowDown)
        #expect(d.focused == "kb-5")
        d.key(.text("8"))
        d.key(.text("6"))
        d.key(.text("."))
        d.key(.backspace)
        #expect(d.rt.state.keys == [.digit(8), .decimal, .backspace])
        d.key(.arrowRight)
        #expect(d.focused == "kb-5")
        d.key(.enter)
        #expect(d.rt.state.keys.last == .digit(5))
        d.key(.arrowDown)
        d.key(.arrowDown)
        d.key(.arrowDown)
        #expect(d.focused == "kb-action")
        d.key(.enter)
        #expect(d.rt.state.keys.last == .action)
    }

    @Test func civilBindingsReportCommittedSnapshotsBeforeKeyCallbacks() throws {
        let d = Driver { s in
            col().w(300).gap(8)
                .child(NumberPad.bindDate(s.dateBuffer, \App.dateBuffer).key("date").size(.mini)
                    .onDateChange { state, value, _ in state.changes.append(value?.description ?? "partial") }
                    .onDateComplete { state, value, _ in state.completed.append(value.description) }
                    .onKey { state, key, _ in state.keys.append(key) }
                    .build(s.kit))
                .child(NumberPad.bindTime(s.timeBuffer, \App.timeBuffer).key("time").size(.mini)
                    .onTimeChange { state, value, _ in state.changes.append(value?.description ?? "partial") }
                    .onTimeComplete { state, value, _ in state.completed.append(value.description) }
                    .build(s.kit))
                .child(NumberPad.bindDateTime(s.stampBuffer, \App.stampBuffer).key("stamp").size(.mini)
                    .onDateTimeChange { state, value, _ in state.changes.append(value?.description ?? "partial") }
                    .onDateTimeComplete { state, value, _ in state.completed.append(value.description) }
                    .build(s.kit))
        }
        d.update { app in
            app.dateBuffer.setValue(DateValue(2024, 2, 29))
            app.dateBuffer.popDigit()
            app.timeBuffer.setValue(TimeValue.hm(19, 45))
            app.timeBuffer.popDigit()
            app.stampBuffer.setValue(DateTimeValue(DateValue(2025, 1, 1)!, TimeValue.hm(0, 0)!))
            app.stampBuffer.popDigit()
        }
        for key in ["date-9", "time-5", "stamp-0"] { try d.click(key) }
        let expected = [DateValue(2024, 2, 29)!.description, TimeValue.hm(19, 45)!.description,
                        DateTimeValue(DateValue(2025, 1, 1)!, TimeValue.hm(0, 0)!).description]
        #expect(d.rt.state.completed == expected)
        #expect(d.rt.state.changes == expected)
        #expect(d.rt.state.keys == [.digit(9)])
        #expect(try d.info("date-2").disabled)
        try d.click("date-backspace")
        #expect(d.rt.state.changes.last == "partial")
        #expect(d.rt.state.keys == [.digit(9), .backspace])
        #expect(try !d.info("date-2").disabled)
    }

    @Test func lensAndCallbacksCanMutateSameValueAfterCompletion() throws {
        let lens = Headless.Lens<String>(get: { (state: App) in state.pin }, set: { $0.pin = $1 })
        let d = Driver { state in
            col().w(300).child(
                NumberPad<App>.bind(state.pin, lens: lens).maxLen(1).key("pad").clearKey()
                    .hapticsConfig(.init(key: .selection, clear: .impact(.heavy), complete: nil))
                    .onChange { app, value, _ in app.changes.append(value); app.pin = "[" + value + "]" }
                    .onComplete { app, value, _ in app.completed.append(value) }
                    .onKey { app, key, _ in app.keys.append(key) }.build(state.kit)
            )
        }
        try d.click("pad-7")
        #expect(d.rt.state.pin == "[7]")
        #expect(d.rt.state.completed == ["7"])
        #expect(d.rt.takeHaptics().contains(.selection))
        try d.click("pad-clear")
        #expect(d.rt.state.changes == ["7", ""])
        #expect(d.rt.state.keys == [.digit(7), .clear])
        #expect(d.rt.takeHaptics().contains(.impact(.heavy)))
    }
}
#endif

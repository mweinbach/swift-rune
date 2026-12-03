import Foundation
import Testing
@testable import RuneKit
@testable import Rune

/// Runtime tests for `TimeField` (upstream `time_field/time_tests.rs`, 0e48b55fc).
@MainActor
@Suite("Sync 3355 Kit DateTime TimeField Tests (upstream 0e48b55fc)")
struct Sync3355KitDateTimeTimeFieldTests {

    struct Harness {
        var time: TimeFieldState
        var cycle: HourCycle = .h24
        var showSeconds = false
        var minuteStep: UInt8 = 1
        var secondStep: UInt8 = 1
        var min: TimeValue?
        var max: TimeValue?
        var allowEmpty = true
        var readOnly = false
        var disabled = false
        var rtl = false
        var changes: [TimeValue?] = []
        var commits: [TimeValue?] = []
        var focusEvents: [Bool] = []

        init(_ val: TimeValue?) {
            time = TimeFieldState(val)
        }
    }

    /// Small driver mirroring upstream's `mount` / `focus_seg` / `send_key` / `type_str` helpers.
    final class Driver<S> {
        let rt: Runtime<S>
        var t: Double = 0.0

        init(_ rt: Runtime<S>) {
            self.rt = rt
            rt.frame(at: 0.0)
        }

        func tick() {
            t += 1.0 / 60.0
            rt.frame(at: t)
        }

        func info(_ key: String) -> ElementInfo? {
            rt.elements().first { !$0.exiting && $0.key == key }
        }

        func focusedKey() -> String? {
            rt.elements().first { !$0.exiting && $0.focused }?.key
        }

        func a11yVal(_ key: String) -> String? {
            info(key)?.a11yValue
        }

        func click(_ key: String) {
            guard let r = info(key)?.rect else {
                Issue.record("missing element keyed \(key)")
                return
            }
            let p = Vec2(r[0] + r[2] * 0.5, r[1] + r[3] * 0.5)
            rt.pointerDown(at: p, at: t)
            rt.pointerUp(at: p, at: t)
            tick()
        }

        func send(_ key: Key, mods: Mods = .none) {
            _ = rt.keyDown(KeyEvent(key: key, mods: mods), at: t)
            tick()
        }

        func type(_ s: String) {
            for ch in s {
                send(.text(String(ch)))
            }
        }

        func update(_ body: (inout S) -> Void) {
            rt.update(at: t) { s, _ in body(&s) }
            tick()
        }

        func action(_ key: String, _ action: AccessibilityAction, _ value: AccessibilityActionValue? = nil) -> Bool {
            let ok = rt.accessibilityAction(key, action, value: value, at: t)
            tick()
            return ok
        }
    }

    private func mount(_ h: Harness) -> Driver<Harness> {
        let rt = Runtime(state: h, viewport: Vec2(360, 160), pixelScale: 1.0, systemDark: true) { s, _ -> El<Harness> in
            let k = Kit.neutral(dark: true)
            var tf = TimeField<Harness>(s.time, \.time)
                .key("tf")
                .label("Alarm time")
                .description("Local wall-clock time")
                .hourCycle(s.cycle)
                .showSeconds(s.showSeconds)
                .minuteStep(s.minuteStep)
                .secondStep(s.secondStep)
                .allowEmpty(s.allowEmpty)
                .readOnly(s.readOnly)
                .disabled(s.disabled)
                .onChange { s, v in s.changes.append(v) }
                .onCommit { s, v in s.commits.append(v) }
                .onFocusChange { s, f, _ in s.focusEvents.append(f) }
            if let min = s.min {
                tf = tf.min(min)
            }
            if let max = s.max {
                tf = tf.max(max)
            }
            var root: El<Harness> = col()
                .p(16.0)
                .gap(12.0)
                .child(tf.build(k))
                .child(el().key("after").size(80.0, 24.0).focusable(true))
            if s.rtl {
                root = root.dir(.rtl)
            }
            return root
        }
        return Driver(rt)
    }

    @Test("twenty_four_hour_digit_entry_auto_advances_and_clamps")
    func twentyFourHourDigitEntryAutoAdvancesAndClamps() {
        let d = mount(Harness(nil))
        d.click("tf-hour")
        #expect(d.rt.state.time.isFocused)

        // Typing 1 then 4 sets 14 and auto-advances to minute.
        d.type("14")
        #expect(d.rt.state.time.value == nil, "still missing minute")
        #expect(d.focusedKey() == "tf-minute")

        // Typing 3 then 5 sets minute 35 and emits complete TimeValue.
        d.type("35")
        #expect(d.rt.state.time.value == TimeValue.hm(14, 35))
        #expect(d.rt.state.changes.last ?? nil == TimeValue.hm(14, 35))

        // Typing single digit >= 3 in hour commits immediately and advances.
        d.send(.arrowLeft)
        #expect(d.focusedKey() == "tf-hour")
        d.type("7")
        #expect(d.rt.state.time.value == TimeValue.hm(7, 35))
        #expect(d.focusedKey() == "tf-minute")

        // Typing 2 then 9 in 24h hour clamps to 23 and advances.
        d.send(.arrowLeft)
        d.type("29")
        #expect(d.rt.state.time.value == TimeValue.hm(23, 35))
        #expect(d.focusedKey() == "tf-minute")
    }

    @Test("twelve_hour_am_pm_editing_and_cycle_switch_preserves_time")
    func twelveHourAmPmEditingAndCycleSwitchPreservesTime() {
        var h = Harness(TimeValue.hm(14, 30))
        h.cycle = .h12
        let d = mount(h)

        // 14:30 displays as 02:30 PM.
        #expect(d.a11yVal("tf-hour") == "02")
        #expect(d.a11yVal("tf-minute") == "30")
        #expect(d.a11yVal("tf-period") == "PM")

        // Toggle period with "a" -> 02:30 AM (02:30).
        d.click("tf-period")
        d.type("a")
        #expect(d.rt.state.time.value == TimeValue.hm(2, 30))
        #expect(d.a11yVal("tf-period") == "AM")

        // Up/Down toggles AM <-> PM.
        d.send(.arrowUp)
        #expect(d.rt.state.time.value == TimeValue.hm(14, 30))
        #expect(d.a11yVal("tf-period") == "PM")

        // Switching 12h -> 24h preserves exact canonical value (14:30).
        d.update { $0.cycle = .h24 }
        #expect(d.rt.state.time.value == TimeValue.hm(14, 30))
        #expect(d.a11yVal("tf-hour") == "14")

        // Switching back to 12h and typing 1 then 2 in AM -> 00:30.
        d.update { $0.cycle = .h12 }
        d.click("tf-period")
        d.type("a")
        d.click("tf-hour")
        d.type("12")
        #expect(d.rt.state.time.value == TimeValue.hm(0, 30))

        // Typing 1 then 5 in 12h hour clamps to 12.
        d.click("tf-hour")
        d.type("15")
        #expect(d.rt.state.time.value == TimeValue.hm(0, 30))
    }

    @Test("up_down_stepping_wraps_unbounded_and_respects_steps_and_seconds")
    func upDownSteppingWrapsUnboundedAndRespectsStepsAndSeconds() {
        var h = Harness(TimeValue(23, 45, 50))
        h.showSeconds = true
        h.minuteStep = 15
        h.secondStep = 10
        let d = mount(h)

        // Hour wraps 23 -> 0 and 0 -> 23.
        d.click("tf-hour")
        d.send(.arrowUp)
        #expect(d.rt.state.time.value == TimeValue(0, 45, 50))
        d.send(.arrowDown)
        #expect(d.rt.state.time.value == TimeValue(23, 45, 50))

        // Right moves to minute; minuteStep=15 wraps 45 -> 0 -> 15.
        d.send(.arrowRight)
        #expect(d.focusedKey() == "tf-minute")
        d.send(.arrowUp)
        #expect(d.rt.state.time.value == TimeValue(23, 0, 50))
        d.send(.arrowUp)
        #expect(d.rt.state.time.value == TimeValue(23, 15, 50))

        // Colon jumps to seconds; secondStep=10 wraps 50 -> 0.
        d.type(":")
        #expect(d.focusedKey() == "tf-second")
        d.send(.arrowUp)
        #expect(d.rt.state.time.value == TimeValue(23, 15, 0))

        // Home/End jump segment to min/max.
        d.send(.end)
        #expect(d.rt.state.time.value == TimeValue(23, 15, 59))
        d.send(.home)
        #expect(d.rt.state.time.value == TimeValue(23, 15, 0))
    }

    @Test("min_max_bounds_clamp_steps_and_validate_typed_draft_until_commit")
    func minMaxBoundsClampStepsAndValidateTypedDraftUntilCommit() {
        var h = Harness(TimeValue.hm(9, 30))
        h.min = TimeValue.hm(9, 0)
        h.max = TimeValue.hm(17, 0)
        let d = mount(h)

        // Stepping below min clamps to 09:00.
        d.click("tf-hour")
        d.send(.arrowDown)
        #expect(d.rt.state.time.value == TimeValue.hm(9, 0))
        #expect(!d.rt.state.time.isInvalid)

        // Typing out-of-range hour (20) marks invalid without replacing accepted value until commit.
        d.type("20")
        #expect(d.rt.state.time.isInvalid)
        #expect(d.rt.state.time.value == TimeValue.hm(9, 0))

        // Pressing Enter clamps to max (17:00) and clears invalid.
        d.send(.enter)
        #expect(!d.rt.state.time.isInvalid)
        #expect(d.rt.state.time.value == TimeValue.hm(17, 0))
        #expect(d.rt.state.commits.last ?? nil == TimeValue.hm(17, 0))

        // Typing out-of-range hour (07) and blurring out clamps to min (09:00).
        d.click("tf-hour")
        d.type("07")
        #expect(d.rt.state.time.isInvalid)
        d.click("after")
        #expect(!d.rt.state.time.isInvalid)
        #expect(d.rt.state.time.value == TimeValue.hm(9, 0))
    }

    @Test("tab_and_rtl_navigation_and_clearing_behave_cleanly")
    func tabAndRtlNavigationAndClearingBehaveCleanly() {
        var h = Harness(TimeValue.hm(8, 15))
        h.cycle = .h12
        let d = mount(h)

        // Tab walks Hour -> Minute -> Period -> after.
        d.click("tf-hour")
        d.send(.tab)
        #expect(d.focusedKey() == "tf-minute")
        d.send(.tab)
        #expect(d.focusedKey() == "tf-period")
        d.send(.tab)
        #expect(d.focusedKey() == "after")
        // TODO(s5-kit api): Swift `Runtime.advanceTabFocus` moves focus without calling
        // `handleKitFocusTransition`, so Tab never fires `onFocusChange` / `onFocusWithinChange`
        // (upstream does). Drop `withKnownIssue` once core Tab traversal dispatches focus changes.
        withKnownIssue("Tab traversal does not dispatch focus-change handlers in the Swift Runtime") {
            #expect(!d.rt.state.time.isFocused)
            #expect(d.rt.state.focusEvents == [true, false])
        }

        // Backspace clears segment when allowEmpty is true.
        d.click("tf-minute")
        d.send(.backspace)
        #expect(d.rt.state.time.value == nil)
        #expect(d.a11yVal("tf-minute") == "empty")

        // RTL reverses Left/Right direction.
        d.update { $0.rtl = true }
        d.click("tf-hour")
        d.send(.arrowLeft)
        #expect(d.focusedKey() == "tf-minute")
    }

    @Test("read_only_and_disabled_refuse_edits")
    func readOnlyAndDisabledRefuseEdits() {
        var h = Harness(TimeValue.hm(10, 20))
        h.readOnly = true
        let d = mount(h)
        d.click("tf-hour")
        d.send(.arrowUp)
        d.type("15")
        d.send(.backspace)
        #expect(d.rt.state.time.value == TimeValue.hm(10, 20))
        // Navigation still works in read-only mode.
        d.send(.arrowRight)
        #expect(d.focusedKey() == "tf-minute")

        var dh = Harness(TimeValue.hm(10, 20))
        dh.disabled = true
        let dd = mount(dh)
        dd.click("tf-hour")
        #expect(!dd.rt.state.time.isFocused)
    }

    @Test("a11y_roles_labels_and_accesskit_actions_work")
    func a11yRolesLabelsAndAccesskitActionsWork() throws {
        var h = Harness(TimeValue(9, 15, 30))
        h.cycle = .h12
        h.showSeconds = true
        let d = mount(h)

        let group = try #require(d.info("tf"))
        #expect(group.role == .group)
        #expect(group.label == "Alarm time")

        for (key, name) in [("tf-hour", "Hour"), ("tf-minute", "Minute"), ("tf-second", "Second"), ("tf-period", "AM/PM")] {
            let info = try #require(d.info(key))
            #expect(info.role == .spinbutton, "\(key)")
            #expect(info.label == name, "\(key)")
        }

        // Accessibility Increment on Hour and SetValue on Minute.
        #expect(d.action("tf-hour", .increment))
        #expect(d.rt.state.time.value == TimeValue(10, 15, 30))

        #expect(d.action("tf-minute", .setValue, .number(45.0)))
        #expect(d.rt.state.time.value == TimeValue(10, 45, 30))

        #expect(d.action("tf-period", .increment))
        #expect(d.rt.state.time.value == TimeValue(22, 45, 30))
    }

    @Test("two_unkeyed_time_fields_keep_navigation_isolated")
    func twoUnkeyedTimeFieldsKeepNavigationIsolated() throws {
        struct Two {
            var start = TimeFieldState(TimeValue.hm(9, 0))
            var end = TimeFieldState(TimeValue.hm(17, 0))
        }
        let rt = Runtime(state: Two(), viewport: Vec2(320, 160), pixelScale: 1.0, systemDark: true) { s, _ -> El<Two> in
            let k = Kit.neutral(dark: true)
            return col()
                .p(12.0)
                .gap(12.0)
                .child(TimeField<Two>(s.start, \.start).build(k))
                .child(TimeField<Two>(s.end, \.end).build(k))
        }
        let d = Driver(rt)

        // Click second field's hour segment and press Right: focus stays in second field.
        let endHourKey = "time-\(rt.state.end.id)-hour"
        let endMinKey = "time-\(rt.state.end.id)-minute"
        d.click(endHourKey)
        #expect(rt.state.end.isFocused)
        #expect(!rt.state.start.isFocused)

        d.send(.arrowRight)
        #expect(d.focusedKey() == endMinKey)
        #expect(rt.state.end.isFocused)
        #expect(!rt.state.start.isFocused)
    }
}

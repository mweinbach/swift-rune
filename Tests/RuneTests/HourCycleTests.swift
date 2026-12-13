import Foundation
import Testing
@testable import Rune

@Suite("Platform clock setting and runtime overrides", .serialized)
struct HourCycleTests {
    private final class Seen: @unchecked Sendable {
        var runs = 0
        var memos = 0
        var observed = HourCycle.h24
        var retyped = HourCycle.h24
        var uses24 = true
    }

    @Test func publicClockCanBeReadFromAnyThread() async {
        let before = systemHourCycle()
        let value = await Task.detached { systemHourCycle() }.value
        #expect(before == value)
        #expect(value.is12Hour != value.is24Hour)
    }

    @Test func settingChangesRetypeAndInvalidateMemosOnlyWhenNeeded() {
        let state = Seen()
        let rt = Runtime(state: state, viewport: .init(200, 80)) { seen, cx in
            seen.runs += 1
            seen.observed = cx.systemHourCycle()
            seen.uses24 = cx.uses24HourTime()
            let retyped: Cx<Void> = cx.retype()
            seen.retyped = retyped.systemHourCycle()
            return memo("clock", deps: 1) {
                seen.memos += 1
                return text(cx.uses24HourTime() ? "24h" : "12h")
            }
        }
        rt.frame(at: 0)
        let initial = state.observed
        #expect(rt.systemHourCycle() == initial)
        #expect(state.retyped == initial)
        #expect(state.uses24 == initial.is24Hour)
        #expect(state.runs == 1 && state.memos == 1)
        #expect(!rt.syncOSHourCycle(initial))
        #expect(!rt.needsCommit)
        let flipped: HourCycle = initial == .h24 ? .h12 : .h24
        #expect(rt.syncOSHourCycle(flipped))
        #expect(rt.needsCommit)
        rt.frame(at: 1.0 / 60.0)
        #expect(state.observed == flipped && state.retyped == flipped)
        #expect(state.uses24 == flipped.is24Hour)
        #expect(state.runs == 2 && state.memos == 2)
        #expect(rt.element(byKey: "clock")?.text == (flipped.is24Hour ? "24h" : "12h"))
        rt.setSystemHourCycle(.h12)
        rt.frame(at: 2.0 / 60.0)
        #expect(!state.uses24 && state.retyped == .h12)
        let runs = state.runs
        rt.setSystemHourCycle(.h12)
        #expect(!rt.needsCommit && !rt.syncOSHourCycle(.h24))
        #expect(state.runs == runs)
    }

    @Test func browserEventsInvalidateUnseededWindowsEvenAfterAnotherPublishes() {
        for code in ["h11", "h12"] { #expect(WebMath.parseHourCycle(code) == .h12) }
        for code in ["h23", "h24"] { #expect(WebMath.parseHourCycle(code) == .h24) }
        #expect(WebMath.parseHourCycle("unknown") == nil)
        let a = Runtime<Int>(state: 0, viewport: .init(80, 40)) { _, _ in el() }
        let b = Runtime<Int>(state: 0, viewport: .init(80, 40)) { _, _ in el() }
        #expect(a.receiveWebHourCycle(.h12))
        #expect(!a.receiveWebHourCycle(.h12))
        #expect(a.receiveWebHourCycle(.h24))
        #expect(!a.receiveWebHourCycle(.h24))
        #expect(b.receiveWebHourCycle(.h24))
        b.setSystemHourCycle(.h12)
        #expect(!b.receiveWebHourCycle(.h24))
        #expect(b.systemHourCycle() == .h12)
    }

    @MainActor
    @Test func androidSettingsPublishAClockSnapshotWhileOverridesSurvive() {
        let prior = HourCycle.androidHourCycle
        defer {
            if let prior { HourCycle.setAndroidHourCycle(prior) } else { HourCycle.clearAndroidHourCycle() }
        }
        let rt = Runtime<Int>(state: 0, viewport: .init(80, 40)) { _, _ in el() }
        let source = AndroidHostSettings()
        let twelve = Data(#"{"touch":true,"fontScale":1,"is24Hour":false}"#.utf8)
        let twentyFour = Data(#"{"touch":true,"fontScale":1,"is24Hour":true}"#.utf8)
        #expect(source.apply("systemSettings", data: twelve, to: rt) == true)
        #expect(rt.systemHourCycle() == .h12 && HourCycle.androidHourCycle == .h12)
        #expect(source.apply("systemSettings", data: twelve, to: rt) == false)
        #expect(source.apply("systemSettings", data: twentyFour, to: rt) == true)
        #expect(rt.systemHourCycle() == .h24 && HourCycle.androidHourCycle == .h24)
        rt.setSystemHourCycle(.h24)
        #expect(source.apply("systemSettings", data: twelve, to: rt) == false)
        #expect(rt.systemHourCycle() == .h24 && HourCycle.androidHourCycle == .h12)
    }

    @Test func repeatedWindowsSettingEventIsDeduplicated() {
        let rt = Runtime<Int>(state: 0, viewport: .init(80, 40)) { _, _ in el() }
        let current = systemHourCycle()
        rt.syncOSHourCycle(current == .h24 ? .h12 : .h24)
        notifyHourCycleSettingChange()
        #expect(rt.syncWindowsHourCycleIfChanged())
        #expect(rt.systemHourCycle() == current)
        #expect(!rt.syncWindowsHourCycleIfChanged())
        rt.setSystemHourCycle(.h12)
        notifyHourCycleSettingChange()
        #expect(!rt.syncWindowsHourCycleIfChanged())
        #expect(rt.systemHourCycle() == .h12)
    }
}

// crates/rune/src/clock/tests.rs and platform/web_math/platform_events_tests.rs
import Foundation
import Testing
@testable import Rune

@Suite("Platform clock notifications")
struct ClockChangeTests {
    @MainActor @Test func browserForwardsOnlyKnownClockChanges() throws {
        let spec = AppSpec(state: [ClockChangeKind](), onClockChange: { state, kind, _ in
            state.append(kind)
        }) { _, _ in el() }
        let host = WebAppHost(spec: spec)
        let session = WebBrowserSession(host)
        _ = try session.frame(at: 0)
        for (name, expected) in [("time_zone", ClockChangeKind.timeZoneChanged),
                                 ("significant_time", .significantTimeChange),
                                 ("system_clock", .systemClockAdjusted)] {
            let data = Data(#"{"kind":"clock_change","change":"\#(name)"}"#.utf8)
            #expect(session.send(data, at: 0.1))
            #expect(host.runtime.state.last == expected)
        }
        for raw in [#"{"kind":"clock_change","change":"time"}"#, #"{"kind":"clock_change"}"#] {
            #expect(!session.send(Data(raw.utf8), at: 0.2))
        }
        #expect(host.runtime.state.count == 3)
        #expect(host.runtime.clockGeneration() == 3)
    }

    @MainActor @Test func appIntoSpecAndWindowPreserveHook() {
        let app = App(state: [ClockChangeKind]()) { _, _ in el() }
            .onClockChange { state, kind, _ in state.append(kind) }
        let spec = app.intoSpec()
        let window = AppWindowSpec(key: "clock", app: spec)
        let rt = window.windowApp().makeRuntime()
        rt.notifyClockChange(.timeZoneChanged)
        #expect(rt.state == [.timeZoneChanged])
        let host = WebAppHost(spec: spec)
        host.runtime.notifyClockChange(.significantTimeChange)
        #expect(host.runtime.state == [.significantTimeChange])
    }

    #if os(Linux)
    @Test func clockStepAndZoneClassifier() {
        #expect(ClockChangeObserver.classify(zoneChanged: false, timerCancelled: false) == nil)
        #expect(ClockChangeObserver.classify(zoneChanged: true, timerCancelled: false) == .timeZoneChanged)
        #expect(ClockChangeObserver.classify(zoneChanged: false, timerCancelled: true) == .systemClockAdjusted)
        #expect(ClockChangeObserver.classify(zoneChanged: true, timerCancelled: true) == .timeZoneChanged)
    }

    @Test func observesLocaltimeReplacementRemovalAndRename() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let etc = root.appendingPathComponent("etc")
        try FileManager.default.createDirectory(at: etc, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = etc.appendingPathComponent("localtime")
        try Data("TZif2-a".utf8).write(to: file)
        let signal = DispatchSemaphore(value: 0)
        let owner = ClockChangeObserver(directory: etc.path, readEnvironment: false) { kind in
            if kind == .timeZoneChanged { signal.signal() }
        }
        defer { owner.invalidate() }
        try FileManager.default.removeItem(at: file)
        try #require(signal.wait(timeout: .now() + 2) == .success)
        try Data("TZif2-b".utf8).write(to: file, options: .atomic)
        try #require(signal.wait(timeout: .now() + 2) == .success)
        try FileManager.default.moveItem(at: file, to: root.appendingPathComponent("old"))
        try #require(signal.wait(timeout: .now() + 2) == .success)
        owner.invalidate()
        try Data("TZif2-c".utf8).write(to: file, options: .atomic)
        #expect(signal.wait(timeout: .now() + 0.05) == .timedOut)
    }
    #endif
}

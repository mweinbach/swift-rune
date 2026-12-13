// crates/rune/src/power/tests.rs and tooling/window_tests.rs
import Foundation
import Testing
@testable import Rune

@Suite("Fast user switching and power events", .serialized)
struct PowerSessionTests {
    @Test func sessionSignalsAreIndependentOfDisplayWakeState() {
        for initial in [MacWakeState.awake, .sleeping, .wakingUser, .darkAwake] {
            var state = initial
            #expect(stepMacPower(state: &state, signal: .sessionInactive) == .sessionInactive)
            #expect(state == initial)
            #expect(stepMacPower(state: &state, signal: .sessionActive) == .sessionActive)
            #expect(state == initial)
        }
    }

    #if os(macOS)
    private final class Sink: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [PowerEvent] = []
        func push(_ event: PowerEvent) { lock.withLock { events.append(event) } }
        func snapshot() -> [PowerEvent] { lock.withLock { events } }
    }

    @MainActor @Test func observesNativeSessionNotificationsUntilRelease() throws {
        let center = NotificationCenter()
        let sink = Sink()
        func post() {
            center.post(name: .init("NSWorkspaceSessionDidResignActiveNotification"), object: nil)
            center.post(name: .init("NSWorkspaceSessionDidBecomeActiveNotification"), object: nil)
        }
        do {
            let watch = try #require(MacPowerWatch(workspaceCenter: center, distributedCenter: nil) { sink.push($0) })
            withExtendedLifetime(watch) { post() }
            #expect(sink.snapshot() == [.sessionInactive, .sessionActive])
        }
        post()
        #expect(sink.snapshot() == [.sessionInactive, .sessionActive])
    }
    #endif

    @MainActor @Test func scriptedPowerSequenceReachesTreeAndReport() throws {
        let script = #"""
        [
          {"t": 0.00, "power": "sleep"},
          {"t": 0.02, "power": "dark-wake"},
          {"t": 0.04, "power": "wake"},
          {"t": 0.06, "power": "lock"},
          {"t": 0.08, "power": "unlock"},
          {"t": 0.10, "power": "session-inactive"},
          {"t": 0.12, "power": "session-active"}
        ]
        """#
        let tree = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: tree) }
        let app = App<[String]>("power", size: Vec2(600, 60), init: { [] }) { labels, _ in
            text("power:" + labels.joined(separator: ",")).key("status")
        }.onPower { labels, event, _ in
            switch event {
            case .willSleep: labels.append("sleep")
            case .didWake(user: false): labels.append("dark")
            case .didWake(user: true): labels.append("wake")
            case .screenLocked: labels.append("lock")
            case .screenUnlocked: labels.append("unlock")
            case .sessionInactive: labels.append("session-inactive")
            case .sessionActive: labels.append("session-active")
            }
        }
        let result = try app.tryRunReport(arguments: [
            "--cpu", "--scale", "1", "--frames", "12", "--fps", "60",
            "--script", script, "--tree", tree.path
        ])
        let report = try #require(result)
        let json = try String(contentsOf: tree, encoding: .utf8)
        #expect(json.contains("power:sleep,dark,wake,lock,unlock,session-inactive,session-active"))
        let power = report.events.compactMap { step -> PowerEvent? in
            if case let .power(event) = step.event { return event }
            return nil
        }
        #expect(power == [.willSleep, .didWake(user: false), .didWake(user: true), .screenLocked,
                          .screenUnlocked, .sessionInactive, .sessionActive])
        let aliases = try HeadlessRunner.parseScript(jsonData: Data(
            #"[{"power":"session_inactive"},{"power":"session_active"}]"#.utf8))
        #expect(aliases.map(\.action) == [.power(.sessionInactive), .power(.sessionActive)])
    }
}

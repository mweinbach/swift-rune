#if os(Linux)
import Foundation
import RuneMotion
import Testing
@testable import Rune

/// Tests/Support/LinuxPower/test.py provides a private logind service.
@Suite("Native sleep and session events", .serialized)
struct NativePowerTests {
    private final class Delivery: @unchecked Sendable {
        let lock = NSLock()
        private var values: [PowerEvent] = []
        func append(_ value: PowerEvent) { lock.withLock { values.append(value) } }
        var events: [PowerEvent] { lock.withLock { values } }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_POWER_BUS"] != nil))
    func logindTransitions() throws {
        let mode = ProcessInfo.processInfo.environment["RUNE_TEST_POWER_BUS"]
        let sink = Delivery()
        let watch = PowerWatch()
        let expected: [PowerEvent] = mode == "headless"
            ? [.willSleep, .didWake(user: true)]
            : [.willSleep, .screenLocked, .screenUnlocked, .didWake(user: true)]
        watch.sync(needed: true, emit: sink.append)
        watch.sync(needed: true) { _ in Issue.record("duplicate registration replaced the original observer") }
        defer { watch.shutdown() }
        let clock = ContinuousClock()
        if mode == "interrupted" {
            Thread.sleep(forTimeInterval: 0.2)
            let before = clock.now
            watch.shutdown()
            #expect(clock.now - before < .milliseconds(500))
            #expect(!watch.isRunning)
            return
        }
        let until = clock.now.advanced(by: .seconds(5))
        while sink.events.count < expected.count && clock.now < until { Thread.sleep(forTimeInterval: 0.01) }
        #expect(sink.events == expected)
        watch.sync(needed: false, emit: sink.append)
        #expect(!watch.isRunning)
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_POWER_HOSTS"] == "1"))
    func logindFansOutInHostOrder() throws {
        var events: [PowerEvent] = []
        var hosts: [String] = []
        func window(_ name: String) -> App<Int> {
            App(title: name, size: Vec2(130, 90), state: 0) { _, _ in el().sizeFull() }
                .windowOptions(WindowOptions(borderless: true, visible: false))
                .cpuFirst(.only)
                .onPower { state, event, tx in
                    state += 1
                    events.append(event)
                    hosts.append(name)
                    if name == "b", state == 4 { tx.quit() }
                }
        }
        let first = window("a")
        let control = first.handle()
        let watchdog = DispatchWorkItem { control.quit() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: watchdog)
        defer { watchdog.cancel() }
        let a = AppWindowSpec.fromApp("a", first)
        let b = AppWindowSpec.fromApp("b", window("b"))
        try RuneMultiWindow.runWindows([a.boxed(), b.boxed()], arguments: [])
        #expect(events == [.willSleep, .willSleep, .screenLocked, .screenLocked,
                           .screenUnlocked, .screenUnlocked, .didWake(user: true), .didWake(user: true)])
        #expect(hosts == ["a", "b", "a", "b", "a", "b", "a", "b"])
    }
}
#endif

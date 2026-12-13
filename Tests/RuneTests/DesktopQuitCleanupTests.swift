#if os(Linux) || os(Windows)
import Foundation
import Rune
import RuneMotion
import Testing

/// Real platform event loops own their window server while these tests run.
@Suite("Desktop cleanup event loop", .serialized)
@MainActor
struct DesktopQuitCleanupTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_NATIVE_WINDOWS"] == "1"))
    func lastWindowCanDrawProgressAfterCloseAndBeforeCleanupCompletes() throws {
        var events: [String] = []
        var held: QuitCleanup?
        let app = App(title: "Finish work", size: Vec2(180, 100), state: false) { progress, cx in
            #expect(cx.windowKey == "work")
            return el().sizeFull().bg(progress ? .white : .black)
        }.onCloseRequest { _, _ in
            Issue.record("A programmatic close must bypass the user close request")
            return .defer
        }.onClose { _, _ in
            events.append("close")
            return true
        }.onQuit { _, tx in
            #expect(tx.windowKey == "work")
            #expect(quitting())
            events.append("quit")
        }.onQuitCleanup(.seconds(5)) { progress, token, tx in
            #expect(tx.windowKey == "work")
            events.append("cleanup")
            progress = true
            held = token
        }.keepVisibleDuringQuitCleanup()
        let control = app.handle()
        let spec = AppWindowSpec.fromApp("work", app).onReady { window in
            events.append("ready")
            window.close()
        }.onFrameDrawn { runtime in
            if runtime.state, let token = held {
                events.append("progress")
                token.finish()
                held = nil
            }
        }
        let watchdog = DispatchWorkItem { control.quit() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: watchdog)
        defer { watchdog.cancel() }
        try RuneMultiWindow.runWindows([spec.boxed()], arguments: [])
        #expect(events == ["ready", "close", "quit", "cleanup", "progress"])
        #expect(held == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_NATIVE_WINDOWS"] == "1"))
    func hiddenHostExitsOnWallDeadlineAndIgnoresLateRelease() throws {
        var held: QuitCleanup?
        var started: Double?
        var calls = 0
        let app = App(title: "Bounded shutdown", size: Vec2(140, 90), state: 0) { _, _ in el().sizeFull() }
        let control = app.handle()
        let spec = AppWindowSpec.fromApp("deadline", app).onReady { _ in
            control.quit()
        }.onQuitCleanup(.milliseconds(80)) { _, token, _ in
            calls += 1
            held = token
            started = ProcessInfo.processInfo.systemUptime
            control.quit()
        }
        let watchdog = DispatchWorkItem { control.quit() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: watchdog)
        defer { watchdog.cancel() }
        try RuneMultiWindow.runWindows([spec.boxed()], arguments: [])
        #expect(calls == 1)
        let start = try #require(started)
        #expect(ProcessInfo.processInfo.systemUptime - start >= 0.05)
        held?.finish()
        held = nil
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_NATIVE_WINDOWS"] == "1"))
    func attentionRequestedJustBeforeCloseReleasesCleanupOnce() throws {
        var events: [String] = []
        let app = App(title: "Attention", size: Vec2(140, 90), state: 0) { _, _ in el().sizeFull() }
            .flashWait(.milliseconds(120))
            .onClose { _, _ in
                events.append("close")
                return true
            }
            .onQuit { _, _ in events.append("quit") }
            .onQuitCleanup(.seconds(2)) { _, token, _ in
                events.append("cleanup")
                token.finish()
            }
        let control = app.handle()
        let spec = AppWindowSpec.fromApp("attention", app).onReady { window in
            events.append("ready")
            window.flash(true)
            window.close()
        }
        let watchdog = DispatchWorkItem { control.quit() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: watchdog)
        defer { watchdog.cancel() }
        try RuneMultiWindow.runWindows([spec.boxed()], arguments: [])
        #expect(events == ["ready", "close", "quit", "cleanup"])
    }

    private final class Worker: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        var completed: Bool { lock.withLock { done } }
        func finish(_ token: QuitCleanup) {
            lock.withLock { done = true }
            token.finish()
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_NATIVE_WINDOWS"] == "1"))
    func hiddenWindowsShareOneBarrierAndWakeOnTheLastWorker() throws {
        let first = App(title: "One", size: Vec2(140, 90), state: 0) { _, _ in el().sizeFull() }
        let second = App(title: "Two", size: Vec2(140, 90), state: 0) { _, _ in el().sizeFull() }
        let control = first.handle()
        let worker = Worker()
        var ready = 0
        var events: [String] = []
        func opened(_ window: WindowHandle) {
            ready += 1
            if ready == 2 { control.quit() }
        }
        let a = AppWindowSpec.fromApp("one", first).onReady(opened)
            .onQuit { _, _ in events.append("quit one") }
            .onQuitCleanup(.zero) { _, _, _ in events.append("cleanup one") }
        let b = AppWindowSpec.fromApp("two", second).onReady(opened)
            .onQuit { _, _ in events.append("quit two") }
            .onQuitCleanup(.seconds(5)) { _, token, _ in
                events.append("cleanup two")
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.08) { worker.finish(token) }
            }
        let watchdog = DispatchWorkItem { control.quit() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: watchdog)
        defer { watchdog.cancel() }
        try RuneMultiWindow.runWindows([a.boxed(), b.boxed()], arguments: [])
        #expect(ready == 2)
        #expect(worker.completed)
        #expect(events == ["quit one", "quit two", "cleanup one", "cleanup two"])
    }
}
#endif

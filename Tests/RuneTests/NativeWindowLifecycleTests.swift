import Foundation
import Testing
@testable import Rune

@Suite("Native window focus, close and mobile cleanup")
@MainActor
struct NativeWindowLifecycleTests {
    private final class Host {
        let key: String
        var finished = false
        var visible = true
        var activations = 0
        let runtime = Runtime(state: 0, viewport: Vec2(120, 50)) { _, _ in el() }
        init(_ key: String) {
            self.key = key
            runtime.setWindowKey(key)
        }
    }

    @Test func latestFocusWinsWithoutOpeningHiddenWindows() {
        let main = Host("main"), panel = Host("panel"), closing = Host("closing")
        let hosts = [panel, main, closing]
        func apply() -> Bool {
            NativeWindowFocus.apply(hosts, take: { $0.runtime.takeFocusWindow() },
                                    matches: { !$0.finished && $0.key == $1 },
                                    activateIfShown: { host in
                                        guard host.visible else { return false }
                                        host.activations += 1
                                        return true
                                    })
        }
        // Call order is independent of registration order.
        main.runtime.update { _, tx in tx.focusWindow("main") }
        panel.runtime.update { _, tx in tx.focusWindow("panel") }
        #expect(apply())
        #expect(panel.activations == 1 && main.activations == 0)
        #expect(!apply())
        main.runtime.update { _, tx in tx.focusWindow("main") }
        panel.runtime.update { _, tx in tx.focusWindow("missing") }
        #expect(!apply())
        #expect(main.activations == 0)
        panel.visible = false
        main.runtime.update { _, tx in tx.focusWindow("panel") }
        #expect(!apply())
        #expect(!panel.visible && panel.activations == 1)

        closing.runtime.update { _, tx in tx.focusWindow("main") }
        closing.finished = true
        #expect(apply())
        #expect(main.activations == 1)
        main.runtime.update { _, tx in tx.focusWindow("closing") }
        #expect(!apply())
    }

    @Test func closeRequestIsOnlyAVetoForUserCloses() {
        let runtime = Runtime(state: [String](), viewport: Vec2(100, 100)) { _, _ in el() }
        runtime.onClose = { state, _ in state.append("closed"); return true }
        let veto: (inout [String], inout Tx) -> CloseResponse = { state, _ in
            state.append("asked")
            return .defer
        }
        #expect(!runtime.requestNativeClose(fromUser: true, hook: veto, at: 1))
        #expect(runtime.state == ["asked"])
        #expect(runtime.requestNativeClose(fromUser: false, hook: veto, at: 2))
        #expect(runtime.state == ["asked", "closed"])
    }

    @Test func activityTerminationAbortsWaitingWithoutRunningQuitTwice() {
        var token: QuitCleanup?
        var hidden = false
        let app = App(title: "Activity", size: Vec2(100, 100), state: [String]()) { _, _ in el() }
            .onQuit { state, _ in state.append("quit") }
            .onQuitCleanup(.seconds(5)) { state, work, _ in
                state.append("cleanup")
                token = work
            }
        let lifecycle = MobileWindowLifecycle<[String]>()
        lifecycle.configure(app)
        let runtime = app.makeRuntime()
        let close = lifecycle.step(runtime, close: false, quit: true, at: 1, wall: 10, hide: { hidden = true })
        #expect(!close && hidden)
        #expect(lifecycle.status == .waiting)
        #expect(lifecycle.delay(until: 0.01, wall: 11) == 4)
        #expect(!lifecycle.step(runtime, close: true, quit: true, at: 2, wall: 12))
        lifecycle.terminate(runtime, at: 2)
        token?.finish()
        #expect(lifecycle.status == .sessionEnd)
        #expect(runtime.state == ["quit", "cleanup"])
    }

    @Test func visibleMobileProgressSharesAWallClockDeadline() {
        var token: QuitCleanup?
        let app = App(title: "Progress", size: Vec2(100, 100), state: 0) { _, _ in el() }
            .onQuitCleanup(.milliseconds(400)) { state, work, _ in state += 1; token = work }
            .keepVisibleDuringQuitCleanup()
        let lifecycle = MobileWindowLifecycle<Int>()
        lifecycle.configure(app)
        let runtime = app.makeRuntime()
        #expect(!lifecycle.step(runtime, close: true, quit: false, at: 0, wall: 1))
        #expect(!lifecycle.hiddenForCleanup)
        #expect(lifecycle.delay(until: 0.01, wall: 1.1) == 0.01)
        #expect(lifecycle.step(runtime, close: false, quit: false, at: 0, wall: 1.5))
        #expect(lifecycle.status == .timedOut)
        token?.finish()
        #expect(runtime.state == 1)
    }

    @Test func embeddedAndroidHostWaitsForWorkerBeforeRequestingClose() throws {
        var token: QuitCleanup?
        let app = App(title: "Embed", size: Vec2(100, 100), state: [String]()) { _, _ in el() }
            .onQuit { state, _ in state.append("quit") }
            .onQuitCleanup(.seconds(6)) { state, work, _ in state.append("cleanup"); token = work }
        let host = AndroidSurfaceHost(app: app)
        var closed = 0
        host.onCloseRequested = { closed += 1 }
        host.attachToWindow()
        host.setVisible(true)
        host.surfaceChanged(width: 100, height: 100, density: 1, isNightMode: false)
        func tick() throws -> AndroidFrameDisposition {
            try host.stepFrame(width: 100, height: 100, density: 1, isDark: false)
        }
        _ = try tick()
        host.update { _, tx in tx.quit() }
        guard case .wakeAfter(let wait) = try tick() else {
            Issue.record("Expected a deadline on the Android choreographer")
            return
        }
        #expect(wait > 0 && wait <= 6)
        #expect(closed == 0)
        token?.finish()
        #expect(try tick() == .closeRequested)
        #expect(closed == 1)
        host.dispose()
        #expect(host.runtime.state == ["quit", "cleanup"])
    }
}

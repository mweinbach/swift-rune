// SPDX-License-Identifier: MIT
import Testing
@testable import Rune

@MainActor
@Suite("Wayland event loop wakes for secondary queues")
struct WaylandDisplayWakeTests {
    @Test func windowlessWatchCoalescesMidTurnEventsAndDoesNotDriveIdleFrames() {
        let queue = DisplayQueueRegistry()
        var displaysRead = 0
        var readiness: [Bool] = []
        var pending = false, wakes = 0, drains = 0
        let run = DesktopDisplayRun(queue: queue) { displaysRead += 1; return [] }
        func idle() {
            let armed = run.aboutToWait(setWakeOnRead: { enabled in
                readiness.append(enabled)
                return true
            }) { wakes += 1 }
            #expect(armed)
        }
        for _ in 0..<32 { run.drain(); idle() }
        #expect(readiness.isEmpty && wakes == 0)
        let watch = queue.register(pending: { pending }) {
            drains += 1
            pending = false
        }
        for _ in 0..<100 { run.drain(); idle() }
        #expect(readiness == [true] && wakes == 0)
        pending = true
        for _ in 0..<16 { idle() }
        #expect(wakes == 1 && drains == 0)
        run.drain()
        #expect(drains == 1)
        pending = true
        idle()
        #expect(wakes == 2)
        run.drain()
        for _ in 0..<100 { idle() }
        #expect(drains == 2 && wakes == 2 && displaysRead == 0)
        watch.cancel()
        idle()
        run.finish()
        #expect(readiness == [true, false])
    }

    @Test func aFailedArmCanRetryAndDisablesBeforeDisplayClose() {
        let queue = DisplayQueueRegistry()
        let run = DesktopDisplayRun(queue: queue) { [] }
        var calls = [String]()
        let first = queue.register(pending: { false }, dispatch: {})
        let second = queue.register(pending: { false }, dispatch: {})
        run.add(nil, onClose: { calls.append("close") })
        let failed = run.aboutToWait(setWakeOnRead: { _ in
            calls.append("refused")
            return false
        }, wake: { Issue.record("unexpected wake") })
        #expect(!failed)
        let armed = run.aboutToWait(setWakeOnRead: {
            calls.append($0 ? "armed" : "disabled")
            return true
        }, wake: { Issue.record("unexpected wake") })
        #expect(armed)
        first.cancel()
        _ = run.aboutToWait(setWakeOnRead: { _ in Issue.record("duplicate arming"); return true },
                            wake: { Issue.record("unexpected wake") })
        run.finish()
        run.finish()
        #expect(calls == ["refused", "armed", "disabled", "close"])
        second.cancel()
    }

    @Test func removingAWatchFromItsPendingProbeCannotResurrectIt() {
        let queue = DisplayQueueRegistry()
        let run = DesktopDisplayRun(queue: queue) { [] }
        var watch: DisplayQueueWatch?
        var armed = false
        watch = queue.register(pending: {
            watch?.cancel()
            return false
        }, dispatch: { Issue.record("cancelled callback") })
        _ = run.aboutToWait(setWakeOnRead: { armed = $0; return true },
                            wake: { Issue.record("cancelled wake") })
        #expect(!armed && !queue.hasWatches())
        run.finish()
    }
}

import Foundation
import RuneMotion
import Testing
@testable import Rune

@MainActor
@Suite("Rest hooks deliver shell work before the host sleeps")
struct WindowRestDeliveryTests {
    private final class WakeCount: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func record() { lock.withLock { count += 1 } }
        var value: Int { lock.withLock { count } }
    }

    @Test func activeAndIdleHooksFlushClipboardAndShellBeforeScheduling() {
        let runtime = Runtime(state: [String](), viewport: Vec2(120, 90)) { _, _ in el() }
        let clipboard = Clipboard.memory()
        runtime.useClipboard(clipboard)
        _ = runtime.frame(at: 0)
        let wakes = WakeCount()
        runtime.waker.setCallback { wakes.record() }
        runtime.onActiveTrim = { state, tx in
            state.append("active")
            tx.copyText("trim")
            tx.setWindowTitle("about to hide")
            tx.closeWindow()
            tx.wakeAfter(4)
            return false
        }
        runtime.onRest = { state, tx in
            state.append("hidden")
            tx.copyText("rest")
            tx.wakeAfter(2)
            return false
        }
        var order: [String] = []
        let active = runtime.trimForWindowRest(.trimUnused, at: 30)
        #expect(runtime.pollWakeDeadline() == nil)
        let ended = active.flush(
            shell: {
                order.append("shell")
                #expect(clipboard.readRich().content.text == "trim")
                #expect(runtime.windowTitle == "about to hide")
                #expect(runtime.takeNativeShellAction() == .programmaticClose)
                let hidden = runtime.trimForWindowRest(.giveBackAll, at: 30)
                hidden.flush(
                    shell: { order.append("hide") },
                    publish: {
                        #expect(clipboard.readRich().content.text == "rest")
                        order.append("hidden")
                    },
                    ended: { false },
                    frameRequested: { Issue.record("hidden redraw must be ignored"); return true },
                    schedule: {
                        order.append("timer")
                        runtime.schedulePendingWakes(from: 30)
                    }
                )
            },
            publish: { order.append("visibility") },
            ended: { false },
            frameRequested: { true },
            schedule: { Issue.record("an active paint can promote the wakes itself") }
        )
        #expect(!ended)
        #expect(order == ["shell", "hide", "hidden", "timer", "visibility"])
        #expect(runtime.state == ["active", "hidden"])
        #expect(runtime.pollWakeDeadline() == 32)
        runtime.drainDueWakeDeadlines(through: 32)
        #expect(runtime.pollWakeDeadline() == 34)
        #expect(wakes.value == 0)
    }

    @Test func endingPublishesBeforeLeavingWithoutWakingOrScheduling() {
        let runtime = Runtime(state: (), viewport: Vec2(120, 90)) { _, _ in el() }
        _ = runtime.frame(at: 0)
        runtime.onRest = { _, tx in
            tx.quit()
            tx.wakeAfter(2)
            return false
        }
        var order: [String] = []
        let ended = runtime.trimForWindowRest(.giveBackUnused, at: 10).flush(
            shell: {
                #expect(runtime.takeNativeShellAction() == .quit(.exit))
                order.append("quit")
            },
            publish: { order.append("visibility") },
            ended: { order.append("ended"); return true },
            frameRequested: { order.append("frame"); return false },
            schedule: { order.append("timer") }
        )
        #expect(ended)
        #expect(order == ["quit", "visibility", "ended"])
        #expect(runtime.pollWakeDeadline() == nil)
    }

    @Test func cancelledAndReplacedTimerOnlyWakesWhenDue() {
        let key = WakeKey(41)
        let runtime = Runtime(state: 0, viewport: Vec2(100, 90)) { _, _ in el() }
        _ = runtime.frame(at: 0)
        let wakes = WakeCount()
        runtime.waker.setCallback { wakes.record() }
        runtime.onActiveTrim = { state, tx in
            state += 1
            if state == 3 { tx.cancelWake(key) }
            else { tx.wakeAfterKey(key, state == 1 ? 100 : 20) }
            return state == 4
        }
        for now in [30.0, 60, 75, 90] {
            let trim = runtime.trimForWindowRest(.trimUnused, at: now)
            trim.flush(shell: {}, publish: {}, ended: { false }, frameRequested: { false },
                       schedule: { runtime.schedulePendingWakes(from: now) })
            switch runtime.state {
            case 1: #expect(runtime.pollWakeDeadline() == 130)
            case 2: #expect(runtime.pollWakeDeadline() == 80)
            case 3: #expect(runtime.pollWakeDeadline() == nil)
            default: #expect(runtime.pollWakeDeadline() == 110)
            }
            #expect(wakes.value == (runtime.state == 4 ? 1 : 0))
        }
    }

    @Test func pendingRedrawOnlyDefersOnADrawableWindowWithARegisteredHook() {
        let states: [WindowRedraw?] = [nil, .idle, .satisfied, .asked(at: 0), .wants, .painting, .paintingAgain]
        for drawable in [true, false] {
            for (index, redraw) in states.enumerated() {
                let requested = WindowRestDelivery.frameRequested(drawable: drawable, redraw: redraw)
                #expect(requested == (drawable && index >= 3))
                for effect in [WindowRestMachine.Effect.giveBackUnused, .giveBackAll, .trimUnused] {
                    for armed in [false, true] {
                        var order: [String] = []
                        let event = WindowRestDelivery(effect: effect, ranHook: armed)
                        event.flush(shell: { order.append("shell") }, publish: { order.append("visible") },
                                    ended: { false }, frameRequested: { requested },
                                    schedule: { order.append("timer") })
                        if !armed { #expect(order.isEmpty) }
                        else if requested && effect != .giveBackAll { #expect(order == ["shell", "visible"]) }
                        else { #expect(order == ["shell", "visible", "timer"]) }
                    }
                }
            }
        }
    }

    @Test func requestPollFromRestIsScheduledOnTheHookClockAfterShellDelivery() {
        let runtime = Runtime(state: (), viewport: Vec2(50, 40)) { _, _ in el() }
        _ = runtime.frame(at: 0)
        let wakes = WakeCount()
        runtime.waker.setCallback { wakes.record() }
        runtime.onRest = { _, tx in tx.requestPoll(); return false }
        let event = runtime.trimForWindowRest(.giveBackUnused, at: 10)
        #expect(runtime.pollWakeDeadline() == nil)
        event.flush(shell: {}, publish: {}, ended: { false }, frameRequested: { false },
                    schedule: { runtime.schedulePendingWakes(from: 10) })
        #expect(runtime.pollWakeDeadline() == 10)
        #expect(wakes.value == 0)
    }

    @Test func embeddedRuntimeKeepsItsTimerNotification() {
        let runtime = Runtime(state: (), viewport: Vec2(100, 90)) { _, _ in el() }
        _ = runtime.frame(at: 0)
        let wakes = WakeCount()
        runtime.waker.setCallback { wakes.record() }
        runtime.onRest = { _, tx in tx.wakeAfter(2); return false }
        runtime.rest(at: 10)
        #expect(wakes.value == 1)
        runtime.schedulePendingWakes(from: 10)
        #expect(runtime.pollWakeDeadline() == 12)
    }
}

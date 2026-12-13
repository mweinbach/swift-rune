import Testing
@testable import Rune

@Suite("Wayland flash confirmation")
struct WaylandFlashTests {
    private let first = AttemptToken(1)
    private let second = AttemptToken(2)

    @Test func windowsHaveIndependentOptionalBudgets() {
        let app = App(title: "Alerts", size: Vec2(280, 120), state: 0) { _, _ in el() }
        #expect(app.flashWaitValue == nil)
        #expect(app.flashWait(.zero).flashWaitValue == nil)
        #expect(app.flashWait(.seconds(-1)).flashWaitValue == nil)
        let enabled = app.flashWait(.milliseconds(200))
        #expect(enabled.flashWaitValue == .milliseconds(200))
        let spec = AppWindowSpec.fromApp("alerts", enabled)
        #expect(spec.flashWaitValue == .milliseconds(200))
        #expect(spec.flashWait(nil).flashWaitValue == nil)
        #expect(spec.flashWait(.zero).flashWaitValue == nil)
        #expect(spec.flashWait(.seconds(2)).flashWaitValue == .seconds(2))
        #expect(enabled.flashWaitValue == .milliseconds(200))
    }

    @Test func discoveryTokenAndSyncHaveASingleDeadline() {
        var f = WaylandFlash()
        #expect(f.step(.startWhileBinding(wait: .seconds(3), now: 7)) == .one(.beginRegistry(first)))
        #expect(f.blocksClose && f.deadline == 10)
        #expect(f.step(.registryDone(supported: true, now: 9)) == .one(.requestToken(first)))
        #expect(f.blocksClose && f.deadline == 10)
        #expect(f.step(.tokenDone(first, token: "ok")) == .two(.destroyToken(first), .activateAndSync(first, token: "ok")))
        #expect(f.blocksClose && f.deadline == 10)
        #expect(f.step(.syncDone(first)) == .one(.clearSync(first)))
        #expect(!f.isPending && !f.blocksClose && !f.isTimedOut)
        _ = f.step(.start(canRequest: true, wait: .seconds(Int64.max), now: 10))
        #expect(f.deadline == 31_536_010.0)
    }

    @Test func anUnsupportedRegistryOrFailedAttemptNeverWaits() {
        var f = WaylandFlash()
        #expect(f.step(.start(canRequest: false, wait: .seconds(2), now: 1)).isEmpty)
        #expect(f.step(.startWhileBinding(wait: .zero, now: 1)).isEmpty)
        _ = f.step(.startWhileBinding(wait: .seconds(2), now: 1))
        #expect(f.step(.registryDone(supported: false, now: 3)) == .one(.destroyRegistry(first)))
        #expect(!f.isPending && !f.isTimedOut)
        _ = f.step(.start(canRequest: true, wait: .seconds(2), now: 4))
        #expect(f.step(.failed(second)) == .one(.destroyToken(second)))
        #expect(!f.isPending && !f.isTimedOut)
    }

    @Test func replacementsReuseDiscoveryAndFenceLateReplies() {
        var f = WaylandFlash()
        _ = f.step(.startWhileBinding(wait: .seconds(2), now: 0))
        #expect(f.step(.startWhileBinding(wait: .seconds(4), now: 1)).isEmpty)
        #expect(f.attempt == second && f.deadline == 5)
        #expect(f.step(.registryDone(supported: true, now: 2)) == .one(.requestToken(second)))
        #expect(f.step(.tokenDone(first, token: "late")).isEmpty)
        #expect(f.step(.failed(first)).isEmpty)
        _ = f.step(.tokenDone(second, token: "ok"))
        let third = AttemptToken(3)
        #expect(f.step(.start(canRequest: true, wait: .seconds(1), now: 3)) ==
            .two(.destroySync(second), .requestToken(third)))
        #expect(f.step(.syncDone(second)).isEmpty)
        #expect(f.step(.tokenDone(second, token: "")).isEmpty)
        #expect(f.blocksClose && f.attempt == third && f.deadline == 4)
        #expect(f.step(.start(canRequest: true, wait: .zero, now: 3)) == .one(.destroyToken(third)))
        #expect(!f.isPending)
    }

    @Test(arguments: [WaylandFlash.Phase.registry, .token, .sync])
    func everyTimeoutLatchesButAReplyOrShowRestoresBlocking(_ phase: WaylandFlash.Phase) {
        var f = WaylandFlash()
        _ = f.step(.startWhileBinding(wait: .seconds(1), now: 2))
        if phase != .registry { _ = f.step(.registryDone(supported: true, now: 2)) }
        if phase == .sync { _ = f.step(.tokenDone(first, token: "one")) }
        #expect(f.step(.tick(now: 2.999)).isEmpty)
        let effect: WaylandFlash.Effect = switch phase {
        case .registry: .destroyRegistry(first)
        case .token: .destroyToken(first)
        case .sync: .destroySync(first)
        }
        #expect(f.step(.tick(now: 3)) == .one(effect))
        #expect(f.isTimedOut && !f.isPending)
        _ = f.step(.start(canRequest: true, wait: .seconds(1), now: 5))
        #expect(f.isPending && !f.blocksClose)
        _ = f.step(.failed(second))
        #expect(f.isTimedOut)
        _ = f.step(.start(canRequest: true, wait: .seconds(1), now: 7))
        switch phase {
        case .registry: _ = f.step(.shown)
        case .token: _ = f.step(.tokenDone(AttemptToken(3), token: ""))
        case .sync:
            _ = f.step(.tokenDone(AttemptToken(3), token: "again"))
            #expect(!f.blocksClose)
            _ = f.step(.syncDone(AttemptToken(3)))
        }
        #expect(!f.isTimedOut)
        #expect(f.blocksClose == (phase == .registry))
    }

    @Test func completingDiscoveryAtTheDeadlineDoesNotStartAToken() {
        var f = WaylandFlash()
        _ = f.step(.startWhileBinding(wait: .milliseconds(250), now: 1))
        #expect(f.step(.registryDone(supported: true, now: 1.25)).isEmpty)
        #expect(!f.blocksClose && !f.isPending && f.isTimedOut)
        _ = f.step(.cancel)
        #expect(f.isTimedOut)
        _ = f.step(.shown)
        #expect(!f.isTimedOut)
    }

    private final class Wire: WaylandFlashWire {
        var log: [String] = []
        var reply = WaylandFlashReply.waiting
        var fail: String?
        func discover(window: UInt32) -> Bool { log.append("discover"); return fail != "discover" }
        func requestToken() -> Bool { log.append("request"); return fail != "request" }
        func activateAndSync(_ token: String) -> Bool { log.append("activate \(token)"); return fail != "activate" }
        func poll() -> WaylandFlashReply {
            defer { reply = .waiting }
            return reply
        }
        func cancel() { log.append("cancel") }
        func destroy() { log.append("destroy") }
    }

    @Test func aCloseRunsOnceAndDoesNotRestartTheBudget() {
        let wire = Wire()
        let slot = WaylandFlashWindow(wire)
        slot.request(window: 1, wait: .seconds(2), now: 0)
        slot.request(window: 1, wait: .seconds(2), now: 0.25)
        #expect(wire.log == ["discover"])
        #expect(slot.deferClose(shown: true, bypass: false))
        #expect(slot.deferClose(shown: true, bypass: false))
        slot.request(window: 1, wait: .seconds(20), now: 0.5)
        #expect(slot.machine.deadline == 2.25)
        #expect(!slot.takeCloseIfReady())
        wire.reply = .bound
        slot.poll(now: 1)
        wire.reply = .token("user")
        slot.poll(now: 2)
        #expect(!slot.takeCloseIfReady())
        #expect(wire.log == ["discover", "request", "cancel", "activate user"])
        wire.reply = .synced
        slot.poll(now: 2.1)
        #expect(slot.takeCloseIfReady())
        #expect(!slot.takeCloseIfReady())
        slot.request(window: 1, wait: .seconds(1), now: 3)
        #expect(wire.log.last == "request")
        #expect(!slot.deferClose(shown: false, bypass: false))
        #expect(!slot.machine.isPending)
    }

    @Test func programmaticQuitWaitsForAllWindowsAndRelaunchWins() {
        let group = WaylandFlashGroup()
        let a = Wire(), b = Wire()
        let one = WaylandFlashWindow(a), two = WaylandFlashWindow(b)
        one.group = group
        two.group = group
        #expect(!group.deferQuit(PendingQuit(), unless: false))
        one.request(window: 1, wait: .seconds(3), now: 0)
        two.request(window: 2, wait: .seconds(1), now: 0)
        #expect(group.deferQuit(PendingQuit(after: .relaunch), unless: false))
        #expect(group.deferQuit(PendingQuit(terminateOpen: true), unless: false))
        one.request(window: 1, wait: .seconds(20), now: 1)
        #expect(one.machine.deadline == 3)
        two.poll(now: 1)
        #expect(group.takeIfReady() == nil)
        #expect(two.machine.isTimedOut)
        one.cancel()
        #expect(group.takeIfReady() == PendingQuit(after: .relaunch, terminateOpen: true))
        #expect(group.takeIfReady() == nil)
        #expect(!group.hasDeferredQuit)
        two.request(window: 2, wait: .seconds(1), now: 2)
        #expect(two.machine.isPending && !two.machine.blocksClose)
        #expect(!group.deferQuit(PendingQuit(), unless: false))
        two.shown()
        #expect(group.deferQuit(PendingQuit(), unless: false))
        #expect(!group.deferQuit(PendingQuit(reason: .sessionEnd), unless: false))
        #expect(!group.hasDeferredQuit)
        #expect(!group.deferQuit(PendingQuit(), unless: true))
        #expect(!two.deferClose(shown: true, bypass: true))
        #expect(!two.machine.isPending)
    }

    @Test func unavailableProtocolsStayUnavailableAndTimeoutAllowsRebinding() {
        let wire = Wire()
        let slot = WaylandFlashWindow(wire)
        slot.request(window: 1, wait: .seconds(1), now: 0)
        slot.poll(now: 1)
        #expect(slot.machine.isTimedOut && !slot.machine.isPending)
        slot.request(window: 1, wait: .seconds(1), now: 2)
        wire.reply = .unsupported
        slot.poll(now: 2.1)
        slot.request(window: 1, wait: .seconds(1), now: 3)
        #expect(wire.log == ["discover", "destroy", "discover", "destroy"])
        #expect(!slot.machine.isPending)
    }

    @Test(arguments: ["discover", "request", "activate", "poll"])
    func failedStartOrPollReleasesTheBlocker(_ stage: String) {
        let wire = Wire()
        wire.fail = stage
        let slot = WaylandFlashWindow(wire)
        slot.request(window: 1, wait: .seconds(5), now: 0)
        wire.reply = .bound
        slot.poll(now: 1)
        wire.reply = stage == "poll" ? .failed : .token("test")
        slot.poll(now: 2)
        #expect(!slot.machine.isPending && !slot.machine.isTimedOut)
        #expect(!slot.deferClose(shown: true, bypass: false))
        #expect(wire.log.last == (stage == "discover" ? "destroy" : "cancel"))
    }
}

import Foundation
import Testing
@testable import Rune

@Suite("Native quit cleanup")
struct NativeQuitCleanupTests {
    private let start = CleanupEvent.start(count: 2, timeout: .seconds(5), request: PendingQuit(), now: 100)

    @Test func noHooksAndSessionEndSkipWaiting() {
        let driver = CleanupDriver()
        let none = driver.send(.start(count: 0, timeout: .seconds(5), request: PendingQuit(), now: 100))
        #expect(Array(none) == [.exitNow(after: .exit, terminateOpen: false)])
        let end = PendingQuit(after: .relaunch, reason: .sessionEnd, terminateOpen: true)
        let interrupted = driver.send(.start(count: 4, timeout: .seconds(5), request: end, now: 101))
        #expect(Array(interrupted) == [.exitNow(after: .relaunch, terminateOpen: true)])
        #expect(driver.state == .idle)
        #expect(!driver.isActive && driver.deadline == nil)
    }

    @Test func synchronousCompletionAndZeroTimeout() {
        let driver = CleanupDriver()
        #expect(Array(driver.send(start)) == [.dispatchHooks(AttemptToken(1))])
        #expect(driver.isActive && driver.deadline == nil)
        #expect(driver.send(.dispatched(AttemptToken(9), remaining: 0, now: 103)).isEmpty)
        #expect(driver.send(.checkTokens(remaining: 0)).isEmpty)
        #expect(driver.send(.tick(now: 106)).isEmpty)
        let complete = driver.send(.dispatched(AttemptToken(1), remaining: 0, now: 106))
        #expect(Array(complete) == [.closeBarrier, .exitNow(after: .exit, terminateOpen: false)])
        #expect(driver.state.status == .completed)
        #expect(!driver.isActive && driver.deadline == nil)

        let immediate = CleanupDriver()
        _ = immediate.send(.start(count: 1, timeout: .zero, request: PendingQuit(), now: 100))
        let expired = immediate.send(.dispatched(AttemptToken(1), remaining: 1, now: 100))
        #expect(Array(expired) == [.closeBarrier, .exitNow(after: .exit, terminateOpen: false)])
        #expect(immediate.state.status == .timedOut)
    }

    @Test func repeatedQuitMergesRelaunchAndDoesNotExtendDeadline() {
        let driver = CleanupDriver()
        _ = driver.send(start)
        let relaunch = PendingQuit(after: .relaunch)
        #expect(driver.send(.start(count: 9, timeout: .seconds(60), request: relaunch, now: 102)).isEmpty)
        let wait = driver.send(.dispatched(AttemptToken(1), remaining: 1, now: 102))
        #expect(Array(wait) == [.armDeadline(105)])
        #expect(driver.deadline == 105)
        let last = PendingQuit(terminateOpen: true)
        #expect(driver.send(.start(count: 2, timeout: .seconds(30), request: last, now: 104)).isEmpty)
        #expect(driver.send(.checkTokens(remaining: 1)).isEmpty)
        #expect(driver.send(.tick(now: 104.99)).isEmpty)
        let expired = driver.send(.tick(now: 105))
        #expect(Array(expired) == [.closeBarrier, .exitNow(after: .relaunch, terminateOpen: true)])
        #expect(driver.state == .done(.timedOut, after: .relaunch))
        #expect(driver.send(.checkTokens(remaining: 0)).isEmpty)
        #expect(driver.send(start).isEmpty)
    }

    @Test func sessionEndPreemptsStartOrWaitAndExitOnlyClosesBarrier() {
        for waiting in [false, true] {
            let driver = CleanupDriver()
            _ = driver.send(start)
            if waiting { _ = driver.send(.dispatched(AttemptToken(1), remaining: 2, now: 100)) }
            #expect(driver.sessionEnd() == CleanupDriver.Exit(after: .exit, terminateOpen: true))
            #expect(driver.state.status == .sessionEnd)
            #expect(driver.sessionEnd() == nil)
            #expect(!driver.isActive)
        }
        let driver = CleanupDriver()
        _ = driver.send(start)
        #expect(Array(driver.send(.exiting)) == [.closeBarrier])
        #expect(driver.state.status == .sessionEnd)
        #expect(driver.send(.exiting).isEmpty)
    }

    @Test func durationRangeAndRegistryMerging() {
        let overflow = CleanupState.computeDeadline(now: 20, timeout: .seconds(Int64.max))
        #expect(overflow == 20 + 365 * 86_400)
        #expect(CleanupState.computeDeadline(now: 20, timeout: .milliseconds(250)) == 20.25)
        let registry = QuitCleanupRegistry()
        registry.setHooks(true, liveMainHosts: 2)
        #expect(!registry.shouldHoldLastWindowVisible)
        registry.mainHostFinished()
        #expect(registry.shouldHoldLastWindowVisible)
        registry.mainHostFinished()
        registry.mainHostFinished()
        #expect(!registry.shouldHoldLastWindowVisible)
        registry.queue(PendingQuit(reason: .unknown, terminateOpen: true))
        registry.queue(PendingQuit(after: .relaunch, reason: .user))
        registry.queue(PendingQuit(reason: .sessionEnd))
        #expect(registry.hasPendingQuit)
        #expect(registry.takePendingQuit() == PendingQuit(after: .relaunch, reason: .sessionEnd, terminateOpen: true))
        #expect(!registry.hasPendingQuit && registry.takePendingQuit() == nil)
    }

    @Test func osDecisionCoalescesAndSessionEndOverridesDeferredReply() {
        var state: QuitRequestState = .idle
        func ask(_ reason: QuitReason, active: Bool) -> [QuitRequestEffect] {
            stepQuitRequestWithCleanup(
                state: &state, event: .osQuitRequested(hasHooks: true, quitting: active),
                reason: reason, hasRequestHooks: false, hasCleanupHooks: true, cleanupActive: active
            )
        }
        #expect(ask(.sessionEnd, active: false) == [.returnNow])
        #expect(ask(.user, active: false) == [.wakeAndReturnLater])
        state = .idle
        #expect(ask(.sessionEnd, active: true) == [.returnNow])
        #expect(ask(.user, active: true) == [.wakeAndReturnLater])
        #expect(state == .asking)
        #expect(ask(.user, active: true) == [.returnLater])
        state = .replyQueued(allow: false)
        #expect(ask(.sessionEnd, active: true) == [.returnLater])
        #expect(state == .replyQueued(allow: true))
        state = .waitingForIdle(allow: false)
        #expect(ask(.sessionEnd, active: true) == [.returnLater])
        #expect(state == .waitingForIdle(allow: true))
    }

    @Test @MainActor func hostHooksAreOrderedAndUseOneDeadline() throws {
        let driver = CleanupDriver(registry: QuitCleanupRegistry())
        var log: [String] = []
        var retained: QuitCleanup?
        let hosts: [NativeCleanupHost] = [
            NativeCleanupHost(timeout: .seconds(1), keepVisible: false,
                              hide: { log.append("hide A") }, quit: { log.append("quit A") },
                              cleanup: { _ in log.append("cleanup A") }),
            NativeCleanupHost(timeout: nil, keepVisible: true,
                              hide: { log.append("hide B") }, quit: { log.append("quit B") },
                              cleanup: { _ in Issue.record("No hook registered") }),
            NativeCleanupHost(timeout: .seconds(4), keepVisible: true,
                              hide: { log.append("hide C") }, quit: { log.append("quit C") },
                              cleanup: { token in
                                  #expect(quitting() && quitReason() == .user)
                                  log.append("cleanup C")
                                  retained = token
                              })
        ]
        #expect(driver.begin(PendingQuit(), hosts: hosts, now: 100) == nil)
        #expect(log == ["hide A", "quit A", "quit B", "quit C", "cleanup A", "cleanup C"])
        #expect(driver.remaining == 1)
        #expect(driver.deadline == 104)
        #expect(driver.begin(PendingQuit(after: .relaunch), hosts: hosts, now: 101) == nil)
        #expect(log.count == 6)
        #expect(driver.advance(now: 103.99) == nil)
        let token = try #require(retained)
        token.finish()
        #expect(driver.advance(now: 104) == CleanupDriver.Exit(after: .relaunch, terminateOpen: false))
        #expect(driver.state.status == .completed)
        #expect(driver.advance(now: 108) == nil)
    }

    @Test func fastExitHandoffOnlyDefersWindowRemovalOnInteractiveFastExits() {
        for fastExit in [false, true] {
            for deferred in [false, true] {
                let normal = !fastExit || !deferred
                #expect(QuitLifecycle.hideBeforeQuitHooks(fastExit: fastExit, hideAfterLast: deferred) == normal)
                for sessionEnd in [false, true] {
                    #expect(QuitLifecycle.hideEarlyForQuitCleanup(
                        sessionEnd: sessionEnd, fastExit: fastExit, hideAfterLast: deferred
                    ) == (sessionEnd || normal))
                }
            }
        }
    }

    @Test func fastExitPreservesTeardownAndFinalizerOrder() {
        for deferred in [false, true] {
            var events: [String] = []
            QuitLifecycle.runFastExitSequence(
                hideAfterLast: deferred, hide: { events.append("hide") },
                teardown: { events.append("teardown") }, last: { events.append("last") }
            )
            let expected = deferred ? ["teardown", "last", "hide"] : ["hide", "teardown", "last"]
            #expect(events == expected)
        }
    }

    @Test func returningDesktopWindowGroupsHideEarlyUnlessTheyHaveAnUpdateFinalizer() {
        for orderly in [false, true] {
            for registered in [false, true] {
                for sessionEnd in [false, true] {
                    let fast = QuitLifecycle.desktopFastExitActive(orderly: orderly,
                        hasFinalizer: registered, sessionEnd: sessionEnd)
                    #expect(fast == (!orderly && (registered || sessionEnd)))
                    #expect(QuitLifecycle.hideEarlyForQuitCleanup(sessionEnd: sessionEnd,
                        fastExit: fast, hideAfterLast: true) == (sessionEnd || orderly || !registered))
                }
            }
        }
    }

    @Test @MainActor func updateHandoffKeepsTheWindowThroughCleanupAndImmediateExit() throws {
        for interactive in [true, false] {
            let driver = CleanupDriver()
            var events: [String] = []
            var retained: QuitCleanup?
            let host = NativeCleanupHost(
                timeout: interactive ? .seconds(2) : nil, keepVisible: false,
                hide: { events.append("hide") }, quit: { events.append("quit") },
                cleanup: { token in events.append("cleanup"); retained = token },
                cancel: { events.append("cancel") }
            )
            let exit = driver.begin(PendingQuit(), hosts: [host], now: 20, hideEarly: false)
            let expected = CleanupDriver.Exit(after: .exit, terminateOpen: false)
            if interactive {
                #expect(exit == nil)
                #expect(driver.remaining == 1)
                try #require(retained).finish()
                #expect(driver.advance(now: 21) == expected)
                #expect(events == ["cancel", "quit", "cleanup"])
            } else {
                #expect(exit == expected)
                #expect(events == ["cancel", "quit"])
            }
        }
    }

    @Test @MainActor func releaseInsideTheHookCompletesWithoutATimer() {
        let driver = CleanupDriver()
        let host = NativeCleanupHost(timeout: .zero, keepVisible: false,
                                     hide: {}, quit: {}, cleanup: { _ in })
        #expect(driver.begin(PendingQuit(), hosts: [host], now: 10) ==
                CleanupDriver.Exit(after: .exit, terminateOpen: false))
        #expect(driver.state.status == .completed)
        #expect(driver.deadline == nil)
    }
}

// crates/rune/src/platform/macos/display_link_recovery_tests.rs
import Foundation
import Testing
@testable import Rune

@Suite("Display-link attachment recovery")
struct DisplayLinkRecoveryTests {
    private func transition(
        _ state: inout DisplayLinkAttachment, _ event: DisplayLinkAttachment.Event,
        _ expected: [DisplayLinkAttachment.Effect], sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let effects = state.step(event)
        #expect(effects == expected, sourceLocation: sourceLocation)
    }

    @Test func sleepAndWakeReplaceTheSourceEvenWithoutAScreenIdentityChange() {
        for active in [true, false] {
            var state = DisplayLinkAttachment.attached
            transition(&state, .rebuild(wasActive: active), [.stopAndDetach, .resetCore, .create(restart: active)])
            #expect(state == .rebuilding)
            transition(&state, .rebuild(wasActive: !active), [])
            transition(&state, .rebuilt(restart: active), active ? [.clearFailure, .restart] : [.clearFailure])
            #expect(state == .attached)
            transition(&state, .rebuilt(restart: true), [])
        }
    }

    @Test func aFailedStartDetachesOnceAndObservesTheRetryCooldown() {
        var state = DisplayLinkAttachment.attached
        let failures = DisplayLinkFailures()
        #expect(failures.retryDue(at: 10))
        transition(&state, .failed(status: -6660), [.stopAndDetach, .resetCore, .recordFailure(status: -6660)])
        #expect(state.failureStatus == -6660)
        failures.record(-6660, now: 10)
        #expect(failures.status == -6660)
        #expect(!failures.retryDue(at: 9))
        #expect(!failures.retryDue(at: 11.nextDown))
        #expect(failures.retryDue(at: 11))
        transition(&state, .failed(status: -1), [.recordFailure(status: -1)])
        transition(&state, .rebuild(wasActive: false), [.resetCore, .create(restart: false)])
        transition(&state, .rebuilt(restart: false), [.clearFailure])
        failures.clear()
        #expect(state == .attached && state.failureStatus == nil)
        #expect(failures.status == nil && failures.retryDue(at: 10))
    }

    @Test func aFailedSleepRebuildCanRecoverWithoutDetachingTwice() {
        var state = DisplayLinkAttachment.attached
        transition(&state, .rebuild(wasActive: true), [.stopAndDetach, .resetCore, .create(restart: true)])
        transition(&state, .failed(status: -77), [.recordFailure(status: -77)])
        #expect(state == .broken(status: -77))
        transition(&state, .rebuild(wasActive: true), [.resetCore, .create(restart: true)])
        transition(&state, .rebuilt(restart: true), [.clearFailure, .restart])
        #expect(state == .attached)
    }

    @Test func droppingACallbackIsTerminalAndIdempotentEvenWhenStopped() {
        for initial: DisplayLinkAttachment in [.attached, .rebuilding, .broken(status: 7), .detached] {
            var state = initial
            transition(&state, .detach, initial == .attached ? [.stopAndDetach] : [])
            transition(&state, .detach, [])
            transition(&state, .rebuild(wasActive: true), [])
            transition(&state, .rebuilt(restart: true), [])
            transition(&state, .failed(status: 9), [])
            #expect(state == .detached)
        }
    }

    @Test func concurrentNotificationsPublishOneWakeAndPreserveIdleStaleness() {
        let signal = DisplayWakeSignal()
        #expect(!signal.record(.wake))
        #expect(!signal.record(.reconfigured))
        #expect(signal.takeStale() && !signal.takeStale())
        signal.setRunning(true)
        #expect(!signal.record(.sleep))
        #expect(signal.takeStale())
        #expect(signal.record(.wake))
        #expect(!signal.record(.reconfigured))
        #expect(signal.takeStale() && signal.record(.reconfigured))
        #expect(signal.takeStale() && !signal.takeStale())
        signal.setRunning(false)
        #expect(!signal.record(.wake) && signal.takeStale())
    }

    #if !os(WASI)
    private final class Wakes: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func wake() { lock.withLock { value += 1 } }
    }

    @Test func theObserverDetachesFromBothCentersOnDrop() {
        let workspace = NotificationCenter(), application = NotificationCenter()
        let signal = DisplayWakeSignal(), wakes = Wakes()
        #expect(DisplayWakeObserver(workspace: nil, application: nil, signal: signal, wake: {}) == nil)
        var observer = DisplayWakeObserver(workspace: workspace, application: application,
                                           signal: signal, wake: { wakes.wake() })
        #expect(observer != nil)
        signal.setRunning(true)
        for name in ["NSWorkspaceScreensDidSleepNotification", "NSWorkspaceWillSleepNotification"] {
            workspace.post(name: Notification.Name(name), object: nil)
            #expect(signal.takeStale() && wakes.count == 0)
        }
        workspace.post(name: Notification.Name("NSWorkspaceScreensDidWakeNotification"), object: nil)
        workspace.post(name: Notification.Name("NSWorkspaceDidWakeNotification"), object: nil)
        let configuration = Notification.Name("NSApplicationDidChangeScreenParametersNotification")
        application.post(name: configuration, object: nil)
        #expect(wakes.count == 1 && signal.takeStale())
        application.post(name: configuration, object: nil)
        #expect(wakes.count == 2 && signal.takeStale())
        observer = nil
        workspace.post(name: Notification.Name("NSWorkspaceDidWakeNotification"), object: nil)
        application.post(name: configuration, object: nil)
        #expect(wakes.count == 2 && !signal.takeStale())
    }

    @Test func burstsFromMultipleDisplayThreadsCoalesceUntilConsumed() {
        let signal = DisplayWakeSignal(), wakes = Wakes()
        signal.setRunning(true)
        for round in 1...5 {
            DispatchQueue.concurrentPerform(iterations: 128) { i in
                if signal.record(i.isMultiple(of: 2) ? .wake : .reconfigured) { wakes.wake() }
            }
            #expect(wakes.count == round)
            #expect(signal.takeStale() && !signal.takeStale())
        }
    }
    #endif
}

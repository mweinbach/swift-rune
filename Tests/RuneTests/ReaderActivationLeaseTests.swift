import Testing
@testable import Rune

@Suite("Idle desktop accessibility adapters")
struct ReaderActivationLeaseTests {
    @Test func desktopAdaptersAreOwedOnlyAfterTheFirstSuccessfulPresentation() {
        var eager = ReaderAdapterStart.made
        #expect(eager.claim(firstFrameReady: true) == false)
        var deferred = ReaderAdapterStart.afterFirstFrame
        #expect(deferred.claim(firstFrameReady: false) == false)
        #expect(deferred.claim(firstFrameReady: true) == true)
        #expect(deferred.claim(firstFrameReady: true) == false)
        #expect(deferred == .made)
    }

    @Test func aLiveWindowsClientDoesNotProduceIdleTicks() {
        var probe = WindowsReaderProbe.inactive
        #expect(probe.deadline == nil)
        probe.requested(at: 1)
        #expect(probe.deadline == 11)
        probe.requested(at: 2)
        #expect(!probe.isDue(at: 11))
        #expect(probe.isDue(at: 12))
        probe.probed(at: 12, remainsActive: true)
        #expect(probe.deadline == nil)
        #expect(!probe.isDue(at: 41))
        #expect(probe.isDue(at: 42))
        probe.probed(at: 42, remainsActive: false)
        #expect(probe == .inactive)
        probe.requested(at: 48)
        #expect(probe.deadline == 58)
    }

    @Test func directQueriesRenewOnlyTheirOwnWindowAndWorkspaceHoldsDoNotPoll() {
        let tracker = AccessibilityQueryClock()
        tracker.note(at: 0)
        var first = DirectViewLease.inactive
        first.activate(at: 0)
        var second = first
        tracker.note(at: 17)
        tracker.note(at: 12)
        #expect(tracker.elapsed(at: 30) == 13)
        #expect(first.expired(at: 30, workspaceActive: false, elapsed: tracker.elapsed(at: 30)) == false)
        #expect(first.deadline == 47)
        #expect(second.expired(at: 30, workspaceActive: false, elapsed: 30) == true)
        #expect(first.expired(at: 47, workspaceActive: true, elapsed: 30) == false)
        #expect(first.deadline == nil)
        #expect(first.expired(at: 50, workspaceActive: false, elapsed: 33) == false)
        first.workspaceChanged(at: 50)
        #expect(first.deadline == 50)
        #expect(first.expired(at: 50, workspaceActive: false, elapsed: 33) == true)
        #expect(first == .inactive)
    }

    @MainActor @Test func aLaterApplicationDemandOwnsTheTreeAfterTheDirectLeaseLapses() {
        let registry = ApplicationAXRegistry()
        var changes = [Bool]()
        let window = ApplicationAXRegistry.Window { changes.append($0) }
        registry.register(window)
        #expect(registry.pinDirectView(window))
        registry.receive(.set(.manual, enabled: true, workspaceActive: false))
        #expect(changes.isEmpty)
        #expect(!registry.expireDirectView(window))
        #expect(!registry.pinDirectView(window))
        registry.receive(.set(.manual, enabled: false, workspaceActive: false))
        #expect(changes == [false])
        #expect(registry.pinDirectView(window))
        #expect(registry.expireDirectView(window))
        #expect(!registry.expireDirectView(window))
    }

    @Test func runtimePicksTheEarlierPhysicalDeadline() {
        let activity = AccessibilityActivity()
        activity.hostTimeScale = 2
        activity.scheduleReaderIdle(18, hostTime: 8, runtimeTime: 12)
        #expect(activity.desktopDeadline == 32)
        activity.scheduleReaderIdle(nil, hostTime: 20, runtimeTime: 32)
        #expect(activity.desktopDeadline == nil)
    }
}

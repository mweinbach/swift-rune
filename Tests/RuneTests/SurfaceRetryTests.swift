import Testing
@testable import Rune

@Suite("Surface loss recovery and overlay retry causes")
struct SurfaceRetryTests {
    @Test func uncoverOnlyClearsOcclusionRetries() {
        let now = 50.0
        for earlier in [nil, 50.01, 55.0] as [Double?] {
            var backoff = WindowBackoff()
            #expect(backoff.step(.missed(.occluded, paced: false, now: now)) == [.stopPacing])
            let deadline = now + WindowPacingConstants.occludedRetry
            #expect(backoff.deadline == deadline)
            #expect(backoff.step(.overlayUncovered(immediateWake: earlier)).isEmpty)
            #expect(backoff.deadline == earlier.map { min($0, deadline) })
            #expect(backoff.occluded == WindowPacingConstants.occludedRetry)
            _ = backoff.step(.overlayUncovered(immediateWake: nil))
            #expect(backoff.deadline == nil)
            let events: [BackoffEvent] = [
                .missed(.unconfigured, paced: false, now: now),
                .missed(.outdated, paced: false, now: now),
                .missed(.timeout, paced: false, now: now),
                .missed(.timeout, paced: true, now: now),
                .hiddenMissed(preparing: false, now: now),
                .hiddenMissed(preparing: true, now: now),
                .at(70), .presented, .lapsed
            ]
            for event in events {
                _ = backoff.step(.missed(.occluded, paced: false, now: now))
                _ = backoff.step(event)
                let previous = backoff.deadline
                _ = backoff.step(.overlayUncovered(immediateWake: earlier))
                #expect(backoff.deadline == previous, "\(event)")
            }
        }
    }

    @Test func replacementNeedsARealPaintAndPreservesLossAccounting() {
        var retries = SurfaceRetries()
        #expect(!retries.recoveryPaintDue(lost: false, waiting: false))
        #expect(retries.recoveryPaintDue(lost: true, waiting: false))
        #expect(!retries.recoveryPaintDue(lost: true, waiting: true))
        for i in 1...2 {
            let step = retries.attempt(now: 0, policy: .automatic, softwareAvailable: true)
            #expect(step == .replace(mode: .hardware, switchedToSoftware: false))
            #expect(retries.failures(at: 0) == UInt8(i))
            #expect(retries.recoveryPaintDue(lost: false, waiting: false))
            #expect(!retries.recoveryPaintDue(lost: false, waiting: true))
            retries.notePresented()
            #expect(!retries.recoveryPaintDue(lost: false, waiting: false))
            #expect(retries.retry(now: 0, policy: .automatic, softwareAvailable: true) == Double(i) * 0.1)
        }
        #expect(retries.lossRetry(now: 0, policy: .pinned, softwareAvailable: true) == nil)
        #expect(retries.lossRetry(now: 0, policy: .automatic, softwareAvailable: false) == nil)
        #expect(retries.failures(at: 300) == 1)
        #expect(retries.failures(at: 600) == 0)
        let replacement = retries.attempt(now: 0, policy: .automatic, softwareAvailable: true)
        #expect(replacement == .replace(mode: .software, switchedToSoftware: true))
        #expect(retries.mode == .software && retries.failures(at: 0) == 0)
        retries.noteReplaceFailed(now: 1)
        #expect(retries.failures(at: 1) == 1)
        retries.noteNoSoftware()
        #expect(retries.mode == nil)
        #expect(retries.attempt(now: 2, policy: .automatic, softwareAvailable: true) == .giveUp)
    }
}

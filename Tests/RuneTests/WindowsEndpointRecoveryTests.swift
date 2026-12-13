#if canImport(CRuneMedia)
import Foundation
import Testing
@testable import Rune

@Suite("WASAPI endpoint recovery")
struct WindowsEndpointRecoveryTests {
    typealias Policy = WindowsEndpointRecovery

    @Test func endpointInvalidationServiceLossAndMissingDeviceHaveDistinctCauses() {
        let codes: [(UInt32, WasapiErrorKind)] = [
            (0x8889_0004, .deviceInvalidated), (0x8889_0026, .deviceInvalidated),
            (0x8889_0010, .serviceNotRunning), (0x8889_000f, .endpointCreateFailed),
            (0x8007_0490, .endpointNotFound), (0x8000_4005, .other), (0, .other)
        ]
        for (code, kind) in codes {
            let result = WasapiErrorKind(hresult: code)
            #expect(result == kind)
            #expect(result.requiresRebind == (kind != .other))
        }
    }

    @Test func repeatedInvalidationsAndOpenedButDeadStreamsBackOffUntilAWrite() {
        var policy = Policy()
        var now: UInt64 = 2_500
        for delay: UInt64 in [100, 200, 400, 800, 1_600, 2_000, 2_000] {
            let action = policy.handle(.endpoint(.deviceInvalidated), at: now)
            #expect(action == .detach)
            #expect(policy.degraded)
            #expect(policy.lastFailure == .deviceInvalidated)
            #expect(policy.deadline == now + delay)
            #expect(policy.waitBeforeOpen(at: now, notified: false) == UInt32(min(200, delay)))
            #expect(policy.waitBeforeOpen(at: now + delay - 1, notified: false) == 1)
            now += delay
            #expect(policy.waitBeforeOpen(at: now, notified: false) == 0)
            policy.opened()
            #expect(policy.degraded)
        }
        policy.committed()
        #expect(!policy.degraded)
        #expect(policy.attempts == 0)
        #expect(policy.deadline == nil)
        #expect(policy.lastFailure == nil)
    }

    @Test func deviceArrivalInterruptsBackoffButRepeatedNotificationsHaveAMinimumDelay() {
        var policy = Policy()
        #expect(policy.waitBeforeOpen(at: 0, notified: false) == 0)
        #expect(policy.failed(.endpointNotFound, at: 10) == 100)
        #expect(policy.waitBeforeOpen(at: 15, notified: true) == 45)
        #expect(policy.waitBeforeOpen(at: 20, notified: true) == 40)
        #expect(policy.waitBeforeOpen(at: 58, notified: false) == 2)
        #expect(policy.waitBeforeOpen(at: 60, notified: true) == 0)
        policy.opened()
        policy.committed()
        policy.deviceSwitched(at: 65)
        #expect(policy.waitBeforeOpen(at: 65, notified: true) == 0)
        policy.opened()
        policy.committed()
        #expect(!policy.degraded)
    }

    @Test func saturatedBuffersAndTransientFaultsEscalateOnlyAfterConsecutiveFailures() {
        let cases: [(Policy.Fault, Int, UInt32, WasapiErrorKind)] = [
            (.noSpace, 4, 10, .deviceInvalidated), (.stalledTimeout, 8, 0, .deviceInvalidated),
            (.endpoint(.other), 3, 20, .other), (.rejectedWrite, 3, 20, .deviceInvalidated),
            (.zeroCapacity, 1, 0, .endpointCreateFailed)
        ]
        for (fault, threshold, wait, cause) in cases {
            var policy = Policy()
            policy.opened()
            for pass in 0..<2 {
                for index in 1..<threshold {
                    #expect(policy.handle(fault, at: UInt64(index)) == .wait(wait))
                    #expect(policy.degraded)
                    #expect(!policy.mayFade(broken: false, changed: false))
                }
                if pass == 0 {
                    policy.committed()
                    #expect(!policy.degraded)
                }
            }
            #expect(policy.handle(fault, at: 9) == .detach)
            #expect(policy.lastFailure == cause)
            #expect(policy.waitBeforeOpen(at: 9, notified: false) == 100)
        }
    }

    @Test func onlyHealthyEndpointsFadeBeforeShutdown() {
        let policy = Policy()
        #expect(policy.mayFade(broken: false, changed: false))
        #expect(!policy.mayFade(broken: true, changed: false))
        #expect(!policy.mayFade(broken: false, changed: true))
    }

    @Test func disconnectedPlaybackAdvancesMonotonicallyWithoutReplayingStalePCM() throws {
        let feed = VideoPlayout.Feed()
        let rate = 1_000.0
        for chunk in 0..<60 {
            let ramp = (0..<50).map { Float(chunk * 50 + $0) / 3_000 }
            feed.pushPCM(pts: Double(chunk) * 0.05, samples: ramp, channels: 1, rate: rate, skipBefore: 0)
        }
        var epoch = WindowsStreamEpoch()
        epoch.setAttached(true, at: 0)
        let initial = epoch.id
        #expect(epoch.allowsNudge(initial))
        #expect(epoch.prune(feed, at: 1.8, channels: 1, rate: rate) == 0)
        let playout = VideoPlayout.Render(channels: 1, rate: rate)
        var samples = [Float](repeating: 0, count: 50)
        _ = samples.withUnsafeMutableBufferPointer { feed.fill($0, render: playout, want: 0, heard: 0) }
        #expect(feed.cursor != nil)
        epoch.setAttached(false, at: 0.2)
        let detached = epoch.id
        #expect(!epoch.allowsNudge(initial) && !epoch.allowsNudge(detached))
        let before = feed.samples
        for value: Double in [.nan, .infinity, -.infinity] {
            #expect(epoch.prune(feed, at: value, channels: 1, rate: rate) == 0)
        }
        #expect(epoch.id == detached && feed.cursor != nil)
        #expect(epoch.prune(feed, at: 1.8, channels: 1, rate: rate) > 0)
        #expect(epoch.watermark == 1.8 && feed.cursor == nil)
        #expect(feed.samples < before && feed.samples <= 1_550)
        #expect(epoch.id != detached)
        #expect(epoch.prune(feed, at: 1.5, channels: 1, rate: rate) == 0)
        #expect(epoch.watermark == 1.8)
        epoch.setAttached(true, at: 1.8)
        #expect(!epoch.allowsNudge(initial) && epoch.allowsNudge(epoch.id))
        playout.resetForStart()
        _ = samples.withUnsafeMutableBufferPointer { feed.fill($0, render: playout, want: 1.8, heard: 1.8) }
        #expect(try #require(samples.last) > 0.6)
        let owner = epoch.id
        epoch.flush()
        #expect(!epoch.allowsNudge(owner))
        #expect(epoch.watermark == nil)
    }

    @Test func workerControlWakesAreStickyAndConsumedOnce() {
        let wake = WindowsEndpointWake()
        wake.signal()
        #expect(wake.wait(100) == .control)
        #expect(wake.wait(1) == .timedOut)
    }
}
#endif

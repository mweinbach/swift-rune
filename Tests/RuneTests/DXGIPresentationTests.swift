import Testing
@testable import Rune

struct DXGIPresentationTests {
    private typealias Stats = DXGIFrameStatistics
    private typealias Tracker = DXGIPresentTracker

    @Test func convertsQPCTicksWithSignedOffsetsAndRejectsGarbage() {
        func stamp(_ ticks: Int64, frequency: Int64 = 10_000_000) -> Double? {
            Stats.qpcToInstant(now: 10, qpc: 1_000_000_000, frequency: frequency, sync: ticks)
        }
        #expect(stamp(999_920_000) == 9.992)
        #expect(stamp(1_000_045_000) == 10.0045)
        #expect(stamp(1_000_000_000, frequency: 0) == nil)
        #expect(stamp(0) == nil && stamp(-1) == nil)
        #expect(stamp(1_610_000_000) == nil)
        #expect(stamp(Int64.max, frequency: 1) == nil)
    }

    @Test func clampsPollInterval() {
        for hz: Double? in [nil, 60, .nan, .infinity, 0] {
            #expect(Tracker.pollInterval(hz) == 0.008)
        }
        #expect(abs(Tracker.pollInterval(120) - 0.004166667) < 1e-12)
        #expect(Tracker.pollInterval(240) == 0.004)
    }

    @Test func correlatesRefreshCountsIncludingTheWrapSeamWithoutInventingTimes() {
        func stamp(_ present: UInt32, _ sync: UInt32, _ hz: Double? = 100,
                   _ clock: Int64 = 99_000_000, _ now: Int64 = 100_000_000) -> Double? {
            let stats = Stats(presentCount: 7, presentRefreshCount: present,
                              syncRefreshCount: sync, syncQPCTime: clock)
            return stats.presentedAt(now: 100, qpc: now, frequency: 1_000_000, refreshHz: hz)
        }
        #expect(stamp(0, 0, nil) == 99)
        #expect(stamp(7, 7, 0) == 99)
        #expect(stamp(101, 100) == 99.01)
        #expect(stamp(99, 100) == 98.99)
        #expect(stamp(0, .max) == 99.01)
        #expect(stamp(.max, 0) == 98.99)
        #expect(stamp(164, 100) == 99.64)
        #expect(stamp(100, 164) == 98.36)
        #expect(stamp(165, 100) == nil)
        #expect(stamp(100, 165) == nil)
        #expect(stamp(0x8000_0064, 100) == nil)
        #expect(stamp(0, 2) == nil && stamp(2, 0) == nil)
        for hz: Double? in [nil, 0, 1, 9, 1001, .infinity, .nan] {
            #expect(stamp(3, 4, hz) == nil)
        }
        #expect(stamp(101, 100, 100, 99_999_999) == nil)
        #expect(stamp(98, 100, 100, 10_000, 50_000) == nil)
        #expect(stamp(98, 100, 100, 40_010_000) == nil)
    }

    private func sample(_ count: UInt32) -> Tracker.Read {
        .sample(Stats(presentCount: count, presentRefreshCount: 0, syncRefreshCount: 0, syncQPCTime: 99_000))
    }

    @Test func skippedAndOverwrittenFramesUnblockOnlyTheirEarlierPeers() throws {
        var tracker = Tracker()
        var out: [Tracker.Completion] = []
        for raw: UInt32 in [7, 8, 9] {
            let seq = tracker.record(raw, at: 1, refreshHz: 60)
            #expect(seq == UInt64(raw))
        }
        #expect(tracker.nextDeadline == 1.008)
        let action = tracker.poll(sample(8), at: 1.010, qpc: 100_000, frequency: 100_000,
                                  refreshHz: 60, pending: [7, 8, 9], into: &out)
        #expect(action == .completed)
        #expect(out == [.init(sequence: 7, presentedAt: nil), .init(sequence: 8, presentedAt: 1)])
        #expect(tracker.nextDeadline == 1.018)
        out.removeAll()
        let stale = tracker.poll(sample(7), at: 1.018, qpc: 100_000, frequency: 100_000,
                                 refreshHz: 60, pending: [9], into: &out)
        #expect(stale == .keepWaiting && out.isEmpty)
        _ = tracker.poll(sample(9), at: 1.020, qpc: 100_000, frequency: 100_000,
                         refreshHz: 60, pending: [9], into: &out)
        #expect(out == [.init(sequence: 9, presentedAt: 1.010)])
        #expect(tracker.nextDeadline == nil)
    }

    @Test func unwrapsPresentCountAndRejectsOutOfWindowResets() {
        var tracker = Tracker()
        let before = tracker.record(.max, at: 1, refreshHz: 60)
        let wrapped = tracker.record(0, at: 1, refreshHz: 60)
        let after = tracker.record(1, at: 1, refreshHz: 60)
        #expect(before == 0xffff_ffff && wrapped == 0x1_0000_0000 && after == 0x1_0000_0001)
        let tooFar = tracker.record(1026, at: 1, refreshHz: 60)
        let duplicate = tracker.record(1, at: 1, refreshHz: 60)
        #expect(tooFar == nil && duplicate == nil)
        var out: [Tracker.Completion] = []
        _ = tracker.poll(sample(0), at: 1.010, qpc: 100_000, frequency: 100_000,
                         refreshHz: 60, pending: [before, wrapped, after].compactMap { $0 }, into: &out)
        #expect(out == [.init(sequence: 0xffff_ffff, presentedAt: nil), .init(sequence: 0x1_0000_0000, presentedAt: 1)])
    }

    @Test func unsupportedUntilNewSwapChainAndSettleTimeoutWithoutFakeCallbacks() {
        var tracker = Tracker()
        var out: [Tracker.Completion] = []
        _ = tracker.record(3, at: 1, refreshHz: nil)
        let failed = tracker.poll(.unsupported, at: 1, qpc: 0, frequency: 0,
                                  refreshHz: nil, pending: [3], into: &out)
        #expect(failed == .stopWaiting && out.isEmpty && tracker.nextDeadline == nil)
        let next = tracker.record(4, at: 2, refreshHz: 60)
        #expect(next == nil && tracker.isUnsupported)
        tracker.reset()
        _ = tracker.record(4, at: 2, refreshHz: 60)
        let waiting = tracker.poll(.pending, at: 2.149, qpc: 0, frequency: 0,
                                   refreshHz: nil, pending: [4], into: &out)
        #expect(waiting == .keepWaiting && tracker.nextDeadline == 2.15)
        let expired = tracker.poll(.pending, at: 2.15, qpc: 0, frequency: 0,
                                   refreshHz: nil, pending: [4], into: &out)
        #expect(expired == .stopWaiting && !tracker.isUnsupported && out.isEmpty && tracker.nextDeadline == nil)
    }
}

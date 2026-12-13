#if !os(WASI)
import Foundation
import Testing
@testable import Rune

@Suite("Metal drawable timing and independent observation channels")
struct DrawablePresentLogTests {
    @Test func zeroNegativeAndNonfiniteIndicateDiscard() {
        for raw in [0.0, -1, .infinity, -.infinity, .nan] {
            let instant = MetalPresentationTime.instant(now: 10, mediaNow: 30, presented: raw)
            #expect(instant == nil)
            #expect(MetalPresentationTime.outcome(instant) == .discarded)
            #expect(MetalPresentationTime.outcome(instant) != .presented(nil))
        }
        #expect(MetalPresentationTime.instant(now: 10, mediaNow: 30, presented: 28) == 8)
        #expect(MetalPresentationTime.instant(now: 10, mediaNow: 30, presented: 34) == 14)
        #expect(MetalPresentationTime.instant(now: 5, mediaNow: 30, presented: 1) == 5)
    }

    @Test func untracedFirstSuccessfulCompletionRecordsOnDisplayExactlyOnce() throws {
        try LaunchMarks.withTestScope {
            let log = DrawablePresentLog(traced: false)
            var calls = 0
            func record(_ id: UInt64, _ at: Double) -> Bool {
                log.presented(id, hostTime: at) {
                    calls += 1
                    return (12, 100)
                }
            }
            #expect(!record(1, 0))
            #expect(log.landed == 1 && log.skipped == 1 && log.onScreen == 0)
            #expect(calls == 0)
            #expect(!record(2, 99.996))
            let mark = try #require(LaunchMarks.marks().first { $0.name == "frame.first.on_display" })
            #expect(calls == 1 && log.onScreen == 2)
            #expect(!record(3, 100.012))
            #expect(calls == 1 && log.onScreen == 3)
            #expect(LaunchMarks.marks().filter { $0.name == "frame.first.on_display" }.map(\.date) == [mark.date])
            #expect(log.take().isEmpty)
        }
    }

    @Test func callbackLeaseCanBeArmedAndReleasedWithoutATrace() {
        LaunchMarks.withTestScope {
            let log = DrawablePresentLog(traced: false)
            #expect(!log.presented(1, hostTime: 100))
            #expect(log.pollAndWatch(false).isEmpty)
            log.setAfterPresentedActive(true)
            #expect(log.callbackWatching)
            #expect(log.presented(2, hostTime: 0))
            #expect(log.presented(3, hostTime: 102))
            let entries = log.pollAndWatch(false) { (10, 100) }
            #expect(entries.map(\.seq) == [2, 3])
            #expect(entries.map(\.at) == [nil, 12])
            #expect(!log.presented(4, hostTime: 103))
            log.setAfterPresentedActive(false)
            #expect(log.pollAndWatch(false).isEmpty)
            #expect(!log.presented(5, hostTime: 0))
            #expect(log.landed == 5 && log.skipped == 5 && log.onScreen == 4)
        }
    }

    @Test func callbackFIFOIsBoundedWhileTraceAndPacingRemainIndependent() {
        LaunchMarks.withTestScope {
            let log = DrawablePresentLog(callbacks: true)
            log.setCallbackWatch(true)
            log.setAfterPresentedActive(false)
            for seq: UInt64 in 1...70 {
                #expect(log.claimDrawable() == seq)
                #expect(log.presented(seq, hostTime: Double(seq)))
            }
            #expect(log.lastAcquired == 70)
            #expect(log.acquired() == 70)
            #expect(log.acquired() == nil)
            #expect(log.take().map(\.seq) == Array(1...70))
            #expect(log.pollAndWatch(true).map(\.seq) == Array(7...70))
            #expect(log.pollPacing().map(\.seq) == Array(63...70))
        }
    }

    @Test func skippedWatchAndShadowWatchAreSeparateAndCompletionOrderNeverRegresses() {
        LaunchMarks.withTestScope {
            let log = DrawablePresentLog()
            log.watchSkip(true)
            #expect(!log.presented(8, hostTime: 1))
            #expect(log.presented(7, hostTime: 0))
            log.watchSkip(false)
            #expect(!log.presented(5, hostTime: 0))
            log.watch(true)
            #expect(log.presented(4, hostTime: 0))
            #expect(log.presented(6, hostTime: 2))
            #expect(log.skipped == 7 && log.onScreen == 8 && log.landed == 8)
            #expect(log.take().map(\.atNs) == [1_000_000_000, nil, nil, nil, 2_000_000_000])
        }
    }

    @Test func pacingPollUsesOneClockSampleAndDropsOldestEntriesWithoutWaking() {
        LaunchMarks.withTestScope {
            let log = DrawablePresentLog(traced: false)
            var calls = 0
            func clock() -> (Double, Double) { calls += 1; return (50, 100) }
            #expect(log.pollPacing(clock: clock).isEmpty)
            #expect(calls == 0)
            for seq: UInt64 in 1...10 { #expect(!log.presented(seq, hostTime: seq == 5 ? 0 : 100 + Double(seq))) }
            let entries = log.pollPacing(clock: clock)
            #expect(calls == 1)
            #expect(entries.map(\.seq) == Array(3...10))
            #expect(entries.map(\.at) == [53, 54, nil, 56, 57, 58, 59, 60])
            log.presented(11, hostTime: 101)
            log.clearPacing()
            #expect(log.pollPacing(clock: clock).isEmpty)
            #expect(calls == 1)
        }
    }
}
#endif

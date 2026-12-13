import Testing
@testable import Rune

@Suite("Android performance hint session policy")
struct AndroidPerfHintTests {
    private typealias Tracker = AndroidPerfHintTracker

    @Test func displayDeadlineClampsAtTheSupportedBudget() {
        #expect(Tracker.targetDuration(hz: 120) == 8_333_333)
        #expect(Tracker.targetDuration(hz: 60) == 16_666_667)
        #expect(Tracker.targetDuration(hz: 90) == 11_111_111)
        #expect(Tracker.targetDuration(hz: 240) == 4_166_667)
        #expect(Tracker.targetDuration(hz: 360) == 4_166_667)
        #expect(Tracker.targetDuration(hz: 24) == 33_333_333)
        for bad: Float in [23.999, 361, -1, 0, .infinity, .nan] {
            #expect(Tracker.targetDuration(hz: bad) == nil)
        }
    }

    @Test func presenterWorkExcludesTimeAlreadySpentWaiting() {
        #expect(Tracker.frameWorkDuration(drawWall: 3_000_000, waitPresent: 0, submit: 2_000_000) == 5_000_000)
        #expect(Tracker.frameWorkDuration(drawWall: 4_000_000, waitPresent: 2_000_000, submit: 2_000_000) == 4_000_000)
        #expect(Tracker.frameWorkDuration(drawWall: 14_000_000, waitPresent: 10_000_000, submit: 1_000_000) == 14_000_000)
        #expect(Tracker.frameWorkDuration(drawWall: 0, waitPresent: 0, submit: 0) == 1)
        #expect(Tracker.frameWorkDuration(drawWall: 10, waitPresent: 100, submit: 17) == 17)
        #expect(Tracker.frameWorkDuration(drawWall: .max, waitPresent: 0, submit: 1) == 100_000_000)
    }

    @Test func wakeDeduplicatesTheFirstFrameAndReopensAfterSuspend() {
        var tracker = Tracker()
        #expect(tracker.targetNanos == 8_333_333)
        #expect(tracker.setTarget(hz: 120).isEmpty)
        #expect(tracker.setTarget(hz: 90).isEmpty)
        #expect(tracker.targetNanos == 11_111_111)
        #expect(tracker.setTarget(hz: 120).isEmpty)
        #expect(tracker.start(now: 0, ui: 101) == [
            .openSession(threads: [101], target: 8_333_333), .increaseWorkload(cpu: true, gpu: true)
        ])
        #expect(tracker.start(now: 0.003, ui: 101).isEmpty)
        #expect(tracker.complete(now: 0.007, drew: true, ui: 101, present: 202, drawWall: 3_000_000,
                                 submit: 1_500_000) == [.setThreads([101, 202]), .reportWorkDuration(.init(workPeriodStart: 1, total: 4_500_000, cpu: 4_500_000, gpu: 0))])
        #expect(tracker.start(now: 0.016, ui: 101, present: 202).isEmpty)
        #expect(tracker.complete(now: 0.019, drew: true, ui: 101, present: 202, drawWall: 2_500_000,
                                 submit: 1_000_000) == [.reportWorkDuration(.init(workPeriodStart: 1, total: 3_500_000, cpu: 3_500_000, gpu: 0))])
        #expect(tracker.start(now: 3, ui: 101, present: 202) == [.increaseWorkload(cpu: true, gpu: true)])
        #expect(tracker.start(now: 3.125, ui: 101, present: 202).isEmpty)
        #expect(tracker.setTarget(hz: 60) == [.updateTarget(16_666_667)])
        #expect(tracker.complete(now: 3.13, drew: false, ui: 101, present: 202, drawWall: 1_000).isEmpty)
        #expect(tracker.suspend() == [.closeSession])
        #expect(!tracker.isActive)
        #expect(tracker.suspend().isEmpty)
        #expect(tracker.start(now: 4, ui: 101, present: 101) == [
            .openSession(threads: [101], target: 16_666_667), .increaseWorkload(cpu: true, gpu: true)
        ])
    }

    @Test func invalidThreadsAndMissingFrameworkNeverProduceReports() {
        var tracker = Tracker()
        #expect(tracker.start(now: 0, ui: -1).isEmpty)
        #expect(tracker.start(now: 0, ui: 0, present: 41) == [
            .openSession(threads: [41], target: 8_333_333), .increaseWorkload(cpu: true, gpu: true)
        ])
        tracker.markUnavailable()
        #expect(!tracker.isActive)
        #expect(tracker.start(now: 0.01, ui: 101, present: 202).isEmpty)
        #expect(tracker.complete(now: 0.02, drew: true, ui: 101, present: 202, drawWall: 900_000).isEmpty)
        #expect(tracker.start(now: 2, ui: 101).isEmpty)
        #expect(tracker.suspend().isEmpty)
        #expect(tracker.start(now: 3, ui: 101).isEmpty)
    }
    @Test func workDurationKeepsMeasuredGpuAndExcludesBackpressure() {
        let fold = Tracker.frameWorkDurationSample
        #expect(fold(100, 3_000_000, 0, 1_500_000, nil) ==
                .init(workPeriodStart: 100, total: 4_500_000, cpu: 4_500_000, gpu: 0))
        #expect(fold(0, 3_000_000, 0, 1_500_000, 0) ==
                .init(workPeriodStart: 1, total: 4_500_000, cpu: 4_500_000, gpu: 0))
        #expect(fold(500, 3_000_000, 0, 1_000_000, 4_000_000) ==
                .init(workPeriodStart: 500, total: 8_000_000, cpu: 4_000_000, gpu: 4_000_000))
        #expect(fold(900, 14_000_000, 10_000_000, 1_000_000, 2_000_000) ==
                .init(workPeriodStart: 900, total: 14_000_000, cpu: 5_000_000, gpu: 2_000_000))
        #expect(fold(1200, 2_000_000, 0, 1_000_000, 5_000_000_000) ==
                .init(workPeriodStart: 1200, total: 100_000_000, cpu: 3_000_000, gpu: 100_000_000))
        #expect(fold(-1, .max, 0, .max, .max) ==
                .init(workPeriodStart: 1, total: 100_000_000, cpu: 100_000_000, gpu: 100_000_000))
    }

    @Test func asynchronousGpuSamplesBelongToTheirOwnFrames() {
        var tracker = Tracker()
        _ = tracker.start(now: 0, ui: 101, present: 202)
        #expect(tracker.complete(now: 0.003, drew: true, ui: 101, present: 202, workPeriodStart: 1_000_000_000,
                                 drawWall: 2_000_000, submit: 1_000_000, armedSequence: 0).isEmpty)
        #expect(tracker.complete(now: 0.013, drew: true, ui: 101, present: 202, workPeriodStart: 1_008_000_000,
                                 drawWall: 4_000_000, submit: 1_000_000, armedSequence: 1).isEmpty)
        #expect(tracker.complete(now: 0.014, drew: false, ui: 101, present: 202,
                                 drawWall: 1, completed: [(1, 7_000_000)]).isEmpty)
        let second = tracker.complete(now: 0.018, drew: true, ui: 101, present: 202, workPeriodStart: 1_016_000_000,
                                      drawWall: 1_500_000, submit: 500_000, armedSequence: 2,
                                      completed: [(0, 0), (1, 6_000_000)])
        #expect(second == [.reportWorkDuration(
            .init(workPeriodStart: 1_008_000_000, total: 11_000_000, cpu: 5_000_000, gpu: 6_000_000))])
        let first = tracker.complete(now: 0.025, drew: true, ui: 101, present: 202, workPeriodStart: 1_024_000_000,
                                     drawWall: 1_000_000, armedSequence: 3,
                                     completed: [(0, 4_000_000), (1, 6_000_000), (99, 3_000_000)])
        #expect(first == [.reportWorkDuration(
            .init(workPeriodStart: 1_000_000_000, total: 7_000_000, cpu: 3_000_000, gpu: 4_000_000))])
        _ = tracker.suspend()
        _ = tracker.start(now: 2, ui: 101, present: 202)
        let resumed = tracker.complete(now: 2.004, drew: true, ui: 101, present: 202,
                                       workPeriodStart: 3_000_000_000, drawWall: 2_000_000, submit: 500_000,
                                       completed: [(2, 4_000_000), (3, 4_000_000)])
        #expect(resumed == [.reportWorkDuration(
            .init(workPeriodStart: 3_000_000_000, total: 2_500_000, cpu: 2_500_000, gpu: 0))])
    }

    @Test func pendingQueryEvictionReportsCpuOnlyOnce() {
        var ring = Tracker.GpuTimings()
        for i: UInt64 in 0..<8 {
            #expect(ring.record(sequence: i, start: Int64(i + 1) * 1000, drawWall: 2_000_000,
                                waitPresent: 0, submit: 500_000) == nil)
        }
        #expect(ring.record(sequence: 8, start: 99_000, drawWall: 3_000_000, waitPresent: 0, submit: 0)
                == .init(workPeriodStart: 1000, total: 2_500_000, cpu: 2_500_000, gpu: 0))
        #expect(ring.takeMatched(sequence: 0, gpu: 2_000_000) == nil)
        #expect(ring.takeMatched(sequence: 8, gpu: 2_000_000)?.workPeriodStart == 99_000)
        #expect(ring.takeMatched(sequence: 8, gpu: 2_000_000) == nil)
    }

    @Test func downSlopCrossingAndResizeHaveIndependentRateLimits() {
        var tracker = Tracker()
        let boost = Tracker.Action.increaseWorkload(cpu: true, gpu: true)
        let spike = Tracker.Action.spikeWorkload(cpu: true, gpu: true)
        #expect(tracker.start(now: 0, ui: 10).last == boost)
        #expect(tracker.gestureStart(now: 0.04, ui: 10) == [boost])
        #expect(tracker.workloadSpike(now: 0.05, ui: 10) == [spike])
        #expect(tracker.gestureStart(now: 0.20, ui: 10).isEmpty)
        #expect(tracker.workloadSpike(now: 0.21, ui: 10).isEmpty)
        #expect(tracker.gestureStart(now: 0.30, ui: 10) == [boost])
        #expect(tracker.workloadSpike(now: 0.32, ui: 10) == [spike])
        _ = tracker.suspend()
        #expect(tracker.gestureStart(now: 0.33, ui: 10).last == boost)
        #expect(tracker.workloadSpike(now: 0.34, ui: 10) == [spike])
        tracker.markUnavailable()
        #expect(tracker.gestureStart(now: 4, ui: 10).isEmpty)
        #expect(tracker.workloadSpike(now: 4, ui: 10).isEmpty)
    }
}

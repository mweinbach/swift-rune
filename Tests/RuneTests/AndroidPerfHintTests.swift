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
            .openSession(threads: [101], target: 8_333_333), .resetWorkload(cpu: true, gpu: true)
        ])
        #expect(tracker.start(now: 0.003, ui: 101).isEmpty)
        #expect(tracker.complete(now: 0.007, drew: true, ui: 101, present: 202, drawWall: 3_000_000,
                                 submit: 1_500_000) == [.setThreads([101, 202]), .reportDuration(4_500_000)])
        #expect(tracker.start(now: 0.016, ui: 101, present: 202).isEmpty)
        #expect(tracker.complete(now: 0.019, drew: true, ui: 101, present: 202, drawWall: 2_500_000,
                                 submit: 1_000_000) == [.reportDuration(3_500_000)])
        #expect(tracker.start(now: 3, ui: 101, present: 202) == [.resetWorkload(cpu: true, gpu: true)])
        #expect(tracker.start(now: 3.125, ui: 101, present: 202).isEmpty)
        #expect(tracker.setTarget(hz: 60) == [.updateTarget(16_666_667)])
        #expect(tracker.complete(now: 3.13, drew: false, ui: 101, present: 202, drawWall: 1_000).isEmpty)
        #expect(tracker.suspend() == [.closeSession])
        #expect(!tracker.isActive)
        #expect(tracker.suspend().isEmpty)
        #expect(tracker.start(now: 4, ui: 101, present: 101) == [
            .openSession(threads: [101], target: 16_666_667), .resetWorkload(cpu: true, gpu: true)
        ])
    }

    @Test func invalidThreadsAndMissingFrameworkNeverProduceReports() {
        var tracker = Tracker()
        #expect(tracker.start(now: 0, ui: -1).isEmpty)
        #expect(tracker.start(now: 0, ui: 0, present: 41) == [
            .openSession(threads: [41], target: 8_333_333), .resetWorkload(cpu: true, gpu: true)
        ])
        tracker.markUnavailable()
        #expect(!tracker.isActive)
        #expect(tracker.start(now: 0.01, ui: 101, present: 202).isEmpty)
        #expect(tracker.complete(now: 0.02, drew: true, ui: 101, present: 202, drawWall: 900_000).isEmpty)
        #expect(tracker.start(now: 2, ui: 101).isEmpty)
        #expect(tracker.suspend().isEmpty)
        #expect(tracker.start(now: 3, ui: 101).isEmpty)
    }
}

import Testing
@testable import Rune

@Suite("Windows CPU refresh grid and redraw admission")
struct WindowsCpuPacingTests {
    @Test func idleSleepsUntilAnInputBurstAndOnlyOneTimerCanDraw() {
        let now = 4.0, until = now + 1 / 165.0
        var pacing = WindowsCpuPacing.idle
        #expect(pacing.step(.settled(until: until, idle: true)) == false)
        #expect(pacing.deadline == nil)
        #expect(pacing.step(.redraw(now)) == false)
        #expect(pacing.deadline == until)
        #expect(pacing.step(.redraw(now)) == false)
        #expect(pacing.step(.due(now)) == false)
        #expect(pacing.step(.due(until)) == true)
        #expect(pacing.step(.due(until)) == false)
        pacing.step(.settled(until: until, idle: false))
        #expect(pacing.deadline == until)
        #expect(pacing.step(.redraw(now)) == false)
        pacing.step(.stop)
        #expect(pacing.deadline == nil)
        #expect(pacing.step(.redraw(now)) == true)
    }

    @Test func repeatedUnchangedBurstsKeepOneDeadlinePerRefresh() {
        var at = 1.0
        var pacing = WindowsCpuPacing.idle
        for _ in 0..<5 {
            let until = at + 1.0 / 165
            pacing.step(.settled(until: until, idle: true))
            #expect(pacing.deadline == nil)
            for ms in 1...5 {
                #expect(pacing.step(.redraw(at + Double(ms) * 0.001)) == false)
                #expect(pacing.deadline == until)
            }
            #expect(pacing.step(.due(until)) == true)
            at = until
        }
    }

    @Test func mixedRefreshUsesMonitorPeriodAndDefersDwmUntilChangeOrExpiry() {
        var cache = WindowsCpuRefreshGrid()
        var calls = [Double]()
        let period = 0.006060606
        let grid = VSyncGrid(timebase: 1, interval: period)
        func sample(_ at: Double) -> VSyncGrid? {
            calls.append(at)
            return VSyncGrid(timebase: 1, interval: 1.0 / 240)
        }
        let first = cache.next(at: 1, monitorMillisHz: 165_000, query: sample)
        #expect(first == 1 + period)
        let second = cache.next(at: first, monitorMillisHz: 165_000, query: sample)
        #expect(abs(second - first - period) < 1e-10)
        #expect(calls.isEmpty)
        let at = first + PollPaceConstants.refreshTTL
        let next = cache.next(at: at, monitorMillisHz: 165_000, query: sample)
        #expect(next == PollPaceConstants.nextTick(after: at, grid: grid))
        let slow = cache.next(at: at, monitorMillisHz: 60_000, query: sample)
        #expect(slow == at + 0.016666666)
        _ = cache.next(at: at + PollPaceConstants.refreshTTL, monitorMillisHz: 60_000, query: sample)
        #expect(calls == [at, at, at + PollPaceConstants.refreshTTL])
    }

    @Test func invalidOrMissingTimingUsesTheTimerGridAndSubsequentDwmPhase() {
        for rate: UInt32? in [nil, 0, 1_000, 5_000, 2_000_000] {
            var cache = WindowsCpuRefreshGrid()
            let first = cache.next(at: 1, monitorMillisHz: rate) { _ in
                Issue.record("Cold DWM query")
                return nil
            }
            #expect(first == 1 + WindowPacingConstants.timerFrame)
            let grid = VSyncGrid(timebase: 1, interval: 1.0 / 120)
            let second = cache.next(at: 2.02, monitorMillisHz: rate) { _ in grid }
            #expect(abs(second - 2.025) < 1e-9)
            let fallback = cache.next(at: 4, monitorMillisHz: rate) { _ in nil }
            #expect(fallback == 4 + WindowPacingConstants.timerFrame)
        }
    }

    @Test func perWindowDisplayChangeRequeuesOnlyPendingFrames() {
        var a = WindowsCpuClock()
        var b = WindowsCpuClock()
        a.settle(at: 6, active: true, refreshHz: 120)
        b.settle(at: 6, active: false, refreshHz: 60)
        #expect(b.displayChanged() == false)
        #expect(a.displayChanged() == true)
        #expect(a.displayChanged() == false)
        #expect(a.delay(at: 6.002, timer: false) == nil)
        b.settle(at: 6.01, active: false, refreshHz: 120)
        #expect(b.delay(at: 6.011, timer: false) == 6.01 + 0.008333333)
        #expect(b.delay(at: 6.012, timer: true) == 6.01 + 0.008333333)
        #expect(b.delay(at: 6.019, timer: true) == nil)
        #expect(b.displayChanged() == false)
        b.settle(at: 6.02, active: false, refreshHz: 165)
        #expect(b.delay(at: 6.021, timer: false) != nil)
        #expect(b.displayChanged() == true)
    }
}

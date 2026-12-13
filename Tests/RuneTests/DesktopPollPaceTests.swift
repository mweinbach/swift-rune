import Testing
@testable import Rune

@Suite("Native poll deadlines on monitor and compositor grids")
struct DesktopPollPaceTests {
    @Test func steppedClockTracksEachDisplayWithoutAccumulatingBuildTime() throws {
        for rate in [60, 120, 144, 165, 240] {
            var pace = PollPace.idle
            let interval = Double(1_000_000_000 / rate) / 1_000_000_000
            let grid = VSyncGrid(timebase: 10, interval: interval)
            var polled = 10.0
            var count = 0
            var samples = 0
            while polled < 11 && count <= rate + 1 {
                pace.sync(now: polled + 0.0015, active: true, polled: polled, due: polled) { _, _ in
                    samples += 1
                    return grid
                }
                let at = try #require(pace.pollOnlyDeadline(polled: polled, due: polled))
                #expect(abs(at - polled - interval) < 1e-9)
                polled = at
                count += 1
            }
            #expect(abs(rate - count) <= 1)
            #expect(samples <= 2)
        }
    }

    @Test func monitorChangesRetainPhaseOnlyForMatchingRates() throws {
        let dwm = VSyncGrid(timebase: 10, interval: 1 / 165)
        #expect(VSyncGrid.resolve(dwm: dwm, monitorMillisHz: 165_000,
                                  previous: nil, anchor: 10.002) == dwm)
        let slow = try #require(VSyncGrid.resolve(dwm: dwm, monitorMillisHz: 60_000,
                                                  previous: nil, anchor: 10.002))
        #expect(slow.timebase == 10.002 && slow.interval == 0.016666666)
        #expect(VSyncGrid.resolve(dwm: nil, monitorMillisHz: 60_000,
                                  previous: slow, anchor: 11.1) == slow)
        #expect(VSyncGrid.resolve(dwm: nil, monitorMillisHz: 0, previous: slow, anchor: 11.1) == nil)
        #expect(VSyncGrid.resolve(dwm: dwm, monitorMillisHz: nil, previous: slow, anchor: 11.1) == dwm)
        #expect(VSyncGrid.chooseRefresh(current: nil, available: [165_000]) == 165_000)
        #expect(VSyncGrid.chooseRefresh(current: nil, available: [60_000, 165_000]) == nil)
        #expect(VSyncGrid.chooseRefresh(current: .some(nil), available: [165_000]) == nil)
        #expect(VSyncGrid.chooseRefresh(current: .some(120_000), available: []) == 120_000)
    }

    @Test func dwmRefusesInvalidCountersAndRecognizesPulseWidth() {
        func grid(frequency: Int64 = 10_000_000, vblank: UInt64 = 950_000,
                  period: UInt64 = 83_333, numerator: UInt32 = 120) -> VSyncGrid? {
            VSyncGrid.dwm(now: 2, qpcNow: 1_000_000, frequency: frequency,
                          vblank: vblank, period: period, numerator: numerator, denominator: 1)
        }
        #expect(grid() == VSyncGrid(timebase: 1.995, interval: 0.0083333))
        #expect(grid(vblank: 1_050_000)?.timebase == 2.005)
        #expect(grid(period: 290, numerator: 165)?.interval == 0.006060606)
        #expect(grid(period: 20_000, numerator: 60)?.interval == 0.016666666)
        #expect(grid(frequency: 0) == nil)
        #expect(grid(frequency: 999) == nil)
        #expect(grid(frequency: 100_000_000_001) == nil)
        #expect(grid(vblank: 0) == nil)
        #expect(grid(vblank: 1_083_334) == nil)
        #expect(VSyncGrid.dwm(now: 2, qpcNow: 0, frequency: 10_000_000, vblank: 1,
                              period: 83_333, numerator: 120, denominator: 1) == nil)
        #expect(VSyncGrid.dwm(now: 2, qpcNow: 11_000_000, frequency: 10_000_000, vblank: 999_999,
                              period: 83_333, numerator: 120, denominator: 1) == nil)
        #expect(grid(vblank: .max) == nil)
        #expect(grid(period: .max) == nil)
        #expect(grid(period: 0, numerator: 0) == nil)
    }

    @Test func fallbackIsCachedAndActiveMotionRetainsItsEarlierDeadline() throws {
        var state = PollPace.idle
        var samples = 0
        state.sync(now: 3, active: true, polled: 3, due: 3) { _, _ in samples += 1; return nil }
        state.sync(now: 3.8, active: true, polled: 3.8, due: 3.8) { _, _ in samples += 1; return nil }
        #expect(state.pollOnlyDeadline(polled: 3, due: 3) == 3 + WindowPacingConstants.timerFrame)
        #expect(samples == 1)
        state.step(.displayChanged)
        state.sync(now: 3.81, active: true, polled: 3.81, due: 3.81) { _, anchor in
            samples += 1
            return VSyncGrid(timebase: anchor, interval: 0.008)
        }
        #expect(samples == 2)
        #expect(state.pollOnlyDeadline(polled: 3.81, due: 3.81) == 3.81 + 0.008)
        #expect(state.deadline(polled: 3.81, due: 3.81, motion: 3.812, active: true) == 3.812)
        #expect(state.deadline(polled: 3.81, due: 3.81, motion: nil, active: false) ==
                3.81 + WindowPacingConstants.timerFrame)
        #expect(state.deadline(polled: nil, due: 3, motion: 9, active: true) == 3)
        #expect(state.deadline(polled: 3, due: 9, motion: nil, active: true) == 9)
        state.sync(now: 4, active: false, polled: 4, due: 4) { _, _ in
            Issue.record("No grid sampling while covered"); return nil
        }
        #expect(state == .idle)
        #expect(state.deadline(polled: nil, due: nil, motion: nil, active: false) == nil)
    }

    @Test func parkedWindowRequestsNoWakeAndSubframePollLeavesInputAlone() throws {
        let runtime = Runtime(state: (), viewport: Vec2(100, 80), pixelScale: 1) { _, _ in el() }
        _ = runtime.frame(at: 0)
        var state = PollPace.idle
        func wake() -> Double? {
            state.wake(runtime, after: 0, active: true, wall: 10, started: 10, scale: 1) { 120 }
        }
        #expect(wake() == nil)
        runtime.update(at: 0) { _, tx in tx.wakeAfter(0.001) }
        _ = runtime.frame(at: 0)
        let deadline = try #require(wake())
        #expect(abs(deadline - 0.008333333) < 1e-9)
        runtime.pendingFrameLandings.append(FrameLanded(frame: [0, 0, 100, 80], superseded: false))
        #expect(wake() == 0)
    }

    @Test func judderGuardShortensForDisplaysAboveFiveHundredHz() {
        let grid = VSyncGrid(timebase: 0, interval: 0.001)
        #expect(PollPaceConstants.nextTick(after: 0.0006, grid: grid) == 0.001)
        #expect(PollPaceConstants.nextTick(after: 0.0008, grid: grid) == 0.002)
        #expect(PollPaceConstants.nextTick(after: 0.001, grid: grid) == 0.002)
    }
}

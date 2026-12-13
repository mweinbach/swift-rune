#if canImport(CRuneMedia)
import CRuneMedia
import Testing
@testable import Rune

@Suite("Windows DWM refresh sampling")
struct WindowsVideoClockTests {
    private let now: UInt64 = 10_000_000_000

    private func sample(_ clock: Int64 = 1_000_000, frequency: Int64 = 10_000_000,
                        blank: UInt64 = 1_000_000, refresh: UInt64 = 83_333,
                        numerator: UInt32 = 120, denominator: UInt32 = 1) -> RuneMediaGrid {
        rune_media_grid_from_raw(now, clock, frequency, blank, refresh, numerator, denominator)
    }

    @Test func acceptsRecentAndUpcomingVblankAndFallsBackToTheReportedRefreshRate() {
        let past = sample(blank: 960_000)
        #expect(past.vblank_ns == now - 4_000_000)
        #expect(past.period_ns == 8_333_300)
        let next = sample(blank: 1_030_000)
        #expect(next.vblank_ns == now + 3_000_000)
        #expect(rune_media_grid_snap(next, now) == next.vblank_ns)
        #expect(sample(refresh: 290, numerator: 165).period_ns == 1_000_000_000 / 165)
        #expect(sample(refresh: 10_000, numerator: 60).period_ns == 1_000_000_000 / 60)
        #expect(sample(refresh: 10_000, numerator: 1_000).period_ns == 1_000_000)
        #expect(sample(refresh: 1_000_000, numerator: 10).period_ns == 100_000_000)
    }

    @Test func wrappedCountersAndBlankSamplesOutsideTheFreshWindowAreRejected() {
        let invalid = [
            sample(blank: 0), sample(0), sample(-5), sample(blank: .max), sample(refresh: .max),
            sample(blank: 1_500_000), sample(50_000_000, blank: 30_000_000),
            sample(refresh: 10_000_000, numerator: 1), sample(refresh: 0, numerator: 0, denominator: 0),
            sample(refresh: UInt64(Int64.max), numerator: 0), sample(frequency: 0), sample(frequency: -1),
            sample(frequency: 1), sample(frequency: .max)
        ]
        for grid in invalid {
            #expect(grid.period_ns == 0)
            #expect(rune_media_grid_period(grid) == 16_666_667)
            #expect(rune_media_grid_snap(grid, now) == now)
        }
    }

    @Test func cacheRetriesBothSuccessAndFailureExactlyOncePerSecond() {
        var saved = sample()
        var attempts = 1
        func resolve(at time: UInt64, valid: Bool) -> UInt64 {
            if rune_media_grid_due(saved, time) != 0 {
                attempts += 1
                saved = valid ? sample() : sample(blank: 0)
                saved.read_ns = time
            }
            return rune_media_grid_period(saved)
        }
        #expect(resolve(at: now + 500_000_000, valid: false) == 8_333_300)
        #expect(attempts == 1)
        #expect(resolve(at: now + 1_000_000_000, valid: false) == 16_666_667)
        #expect(resolve(at: now + 1_400_000_000, valid: true) == 16_666_667)
        #expect(attempts == 2)
        #expect(resolve(at: now + 2_000_000_000, valid: true) == 8_333_300)
        #expect(attempts == 3)
    }

    @Test func snappingRoundsUpAfterTheBuildBudgetWithCheckedArithmetic() {
        var grid = RuneMediaGrid(read_ns: now, vblank_ns: now, period_ns: 16_000_000)
        #expect(rune_media_grid_snap(grid, now) == now + 16_000_000)
        #expect(rune_media_grid_snap(grid, now + 14_000_000) == now + 16_000_000)
        #expect(rune_media_grid_snap(grid, now + 14_000_001) == now + 32_000_000)
        grid.vblank_ns += 5_000_000
        #expect(rune_media_grid_snap(grid, now) == now + 5_000_000)
        #expect(rune_media_grid_snap(grid, .max) == .max)
        #expect(rune_media_ticks_ns(100_000_000_001, 100_000_000_000) == 1_000_000_000)
        #expect(rune_media_ticks_ns(.max, 1_000) == .max)
    }
}
#endif

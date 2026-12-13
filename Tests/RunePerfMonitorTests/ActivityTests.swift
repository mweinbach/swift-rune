import Testing
import Rune
@testable import RunePerfMonitor

@Suite("Monitor activity and configuration")
struct ActivityTests {
    @Test func invalidValuesAreRejected() throws {
        try MonitorConfig().validate()
        #expect(maxMinimumSamples == 1_000)
        try MonitorConfig(minimumSamples: maxMinimumSamples).validate()
        #expect(throws: ConfigError.zeroWorkBudget) { try MonitorConfig(workBudget: .zero).validate() }
        for count: UInt16 in [0, 1_001] {
            #expect(throws: ConfigError.invalidMinimumSamples) {
                try MonitorConfig(minimumSamples: count).validate()
            }
        }
        for invalid: Double in [-0.1, .nan, .infinity] {
            #expect(throws: ConfigError.invalidRateThreshold) {
                try MonitorConfig(unchangedHzThreshold: invalid).validate()
            }
            #expect(throws: ConfigError.invalidRateThreshold) {
                try MonitorConfig(quietDrawnHz: invalid).validate()
            }
        }
    }

    @Test func activityTracksHighRatesIdleRestAndUnchangedAttempts() {
        var tracker = ActivityTracker()
        let config = MonitorConfig()
        #expect(tracker.classify(now: 0, config: config) == .unknown)
        for i in 0..<500 { tracker.onOutcome(at: Double(i) * 0.002, outcome: .drawn) }
        #expect(tracker.classify(now: 1, config: config) == .active(drawnHz: 500))
        #expect(tracker.classify(now: 4, config: config) == .idle)
        tracker.onRest(at: 4)
        #expect(tracker.classify(now: 4, config: config) == .rest)
        for i in 0..<40 { tracker.onOutcome(at: 5 + Double(i) * 0.025, outcome: .unchanged) }
        #expect(tracker.classify(now: 6, config: config) == .phantomWake(unchangedHz: 40 / 1.75))
        #expect(tracker.classify(now: 6, config: .init(unchangedHzThreshold: 0)) == .idle)
    }

    @Test func surfaceFallbackExpiresAndResetsOnCounterRollback() {
        var tracker = ActivityTracker()
        let config = MonitorConfig()
        tracker.onSurface(at: 20, totals: SurfaceCounts(presents: 10))
        tracker.onSurface(at: 21, totals: SurfaceCounts(presents: 70))
        #expect(tracker.classify(now: 21, config: config) == .active(drawnHz: 60))
        #expect(tracker.classify(now: 23, config: config) == .idle)
        tracker.onSurface(at: 22, totals: SurfaceCounts(presents: 1))
        #expect(tracker.classify(now: 22, config: config) == .idle)
    }
}

import Testing
@testable import RuneOverlayHudCost

@Suite("HUD compositor cost probe")
struct HudCostTests {
    typealias Probe = RuneOverlayHudCostApp

    @Test func showRateIsIndependentOfTheFrameCounter() {
        let config = Probe.EnvConfig.fromEnv([
            "OVERLAY_SECONDS": "0.5", "OVERLAY_SHOW_HZ": "17.25",
            "OVERLAY_WRITES": "4", "OVERLAY_STAGED": "1", "OVERLAY_COUNT_METAL": "labels",
        ])
        #expect(config.showHz == 17.25)
        #expect(config.countMetal && config.labels)
        #expect(config.writes == 4 && config.staged)
        #expect(!config.immediates && !config.presumeVisible)
        var sample = Probe.Window(start: 100, seconds: config.seconds)
        let warmup = sample.record(frame: 3, at: 2_000_000_099)
        #expect(warmup == nil)
        #expect(sample.first == nil)
        let baseline = sample.record(frame: 4, at: 2_000_000_100)
        #expect(baseline == nil)
        #expect(sample.first?.frame == 4)
        let idle = sample.record(frame: 4, at: 3_000_000_100)
        #expect(idle == nil)
        let result = sample.record(frame: 7, at: 3_250_000_100)
        #expect(result?.frames == 3)
        #expect(result?.elapsed == 1.25)
        let repeated = sample.record(frame: 8, at: 4_000_000_100)
        #expect(repeated == nil)
    }

    @Test func invalidNumbersCannotStartATightTimer() {
        for value in ["", "-1", "inf", "nan"] {
            let config = Probe.EnvConfig.fromEnv(["OVERLAY_SHOW_HZ": value, "OVERLAY_WRITES": value, "OVERLAY_SECONDS": value])
            #expect(config.showHz == 0)
            #expect(config.writes == 0)
            #expect(config.seconds == 12)
        }
    }

    @Test func headlessCompositorStillDrawsItsUiOncePerFrame() {
        for writes in [0, 2] {
            let report = Probe.runHeadlessVerify(frames: 4, writes: writes)
            #expect(report.frames == 4 && report.uiDraws == 4)
            #expect(report.overlayVisibleAfterShow && report.overlayName == "HUD")
        }
    }
}

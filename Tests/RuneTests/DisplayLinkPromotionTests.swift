// crates/rune/src/platform/promotion_tests.rs and display_link/tests.rs
import Foundation
import Testing
@testable import Rune
#if os(macOS) && canImport(AppKit)
import AppKit
#endif

@Suite("Display refresh votes")
struct DisplayLinkPromotionTests {
    private let high = DisplayRefreshRange(minimum: 80, maximum: 120, preferred: 120)
    private let faster = DisplayRefreshRange(minimum: 80, maximum: 144, preferred: 144)

    #if os(macOS) && canImport(AppKit)
    @MainActor @Test func nativeSourceFollowsItsOriginalViewAndDoesNotRetainItsHost() throws {
        _ = NSApplication.shared
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 80, height: 60))
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = view
        weak var retained: MacOSDisplaySource?
        try autoreleasepool {
            let source = try MacOSDisplaySource(view: view, window: window) { _, _, _, _ in }
            retained = source
            #expect(source.matches(view))
            #expect(!source.matches(NSView(frame: view.frame)))
            #expect(source.setScreen(window.screen, nominal: 60) > 0)
            source.setDesiredRange(high)
            try source.start()
            source.setDesiredRange(nil)
            window.contentView = NSView(frame: view.frame)
            #expect(!source.matches(view))
            source.invalidate()
            source.invalidate()
        }
        #expect(retained == nil)
    }
    #endif

    @Test func layoutAndInvalidRates() {
        #expect(MemoryLayout<DisplayRefreshRange>.size == 12)
        #expect(MemoryLayout<DisplayRefreshRange>.alignment == 4)
        let roundedSixty = 1e9 / Double(1_000_000_000 / 60 as Int)
        #expect(roundedSixty > 60)
        for hz: Double in [24, 30, 48, 50, 59.94, 60, roundedSixty, 60.1, 60.25, 60.5, 0, -1, -120,
                            .leastNormalMagnitude, .nan, .infinity, -.infinity] {
            #expect(DisplayRefreshRange.promotion(hz, active: true) == nil)
            #expect(DisplayRefreshRange.promotion(hz, active: false) == nil)
        }
        for hz: Double in [1200, 1e9, .greatestFiniteMagnitude] {
            let range = DisplayRefreshRange.promotion(hz, active: true)
            #expect(range == DisplayRefreshRange(minimum: 80, maximum: 1000, preferred: 1000))
        }
    }

    @Test func caPulseCoalescesWakesAndRefreshesItsTargetSilentlyDuringCoast() throws {
        let pulses = DisplayLinkMediaPulses()
        func fire(_ n: Int) -> Bool {
            let time = Double(n) / 60
            return pulses.receive(timestamp: time, target: time + 1 / 60,
                                  duration: 1 / 60, firedAt: time)
        }
        #expect(fire(1))
        #expect(!fire(2))
        let updated = try #require(pulses.take())
        #expect(updated.firedAt == 2.0 / 60)
        #expect(updated.target == 2.0 / 60 + 1.0 / 60)
        #expect(pulses.periodNS == 16_666_667)
        #expect(pulses.take() == nil)
        pulses.armCoast(3)
        #expect(!fire(3) && !fire(4))
        #expect(!pulses.expired)
        let fresh = try #require(pulses.take())
        #expect(fresh.firedAt == 4.0 / 60)
        #expect(fire(5))
        #expect(pulses.expired)
        #expect(!fire(6))
        pulses.armActive()
        let latest = try #require(pulses.take())
        #expect(latest.firedAt == 6.0 / 60)
        #expect(fire(7))
        pulses.reset()
        #expect(!pulses.expired && pulses.take() == nil)
    }

    @Test func activeDisplaysVoteForTheirMaximumWhileAnIdleSourceReleasesItsVote() throws {
        for hz: Double in [60.6, 72, 75, 80, 90, 100, 119.88, 120, 144, 240, 360] {
            let vote = try #require(DisplayRefreshRange.promotion(hz, active: true))
            #expect(vote.minimum > 60 && vote.minimum <= vote.preferred)
            let upper = Float(min(hz.rounded(), hz))
            #expect(vote.minimum == min(80, upper))
            #expect(vote.maximum == upper && vote.preferred == vote.maximum)
            #expect(vote.legacyHint == vote)
            #expect(DisplayRefreshRange.promotion(hz, active: false) == nil)
        }
        #expect(DisplayRefreshRange.promotion(1e9 / 8_333_333, active: true) == high)
    }

    @Test func panelMaximumSurvivesTemporaryDipsButNeverBeatsASystemOrAppCap() {
        typealias Rate = DisplayRefreshRange
        let p120 = 1.0 / 120, p60 = 1.0 / 60
        func hz(_ period: Double, _ cap: Double?, _ screen: Double?) -> Double {
            Rate.effectiveHz(hardwarePeriod: period, capPeriod: cap, screenMaximum: screen)
        }
        #expect(hz(p60, nil, 120) == 120)
        #expect(hz(p60, p60, 120) == 60)
        #expect(hz(p120, p60, 120) == 60)
        #expect(hz(p120, nil, 60) == 60)
        #expect(hz(p120, 1.0 / 90, 120) == 90)
        #expect(hz(p120, p120, 60) == 60)
        #expect(hz(0, p60, nil) == 0)
        #expect(hz(0, 0, 120) == 120)
        for rate: Double? in [nil, 0, -120, .nan, .infinity] {
            #expect(hz(p120, nil, rate) == 120)
        }
    }

    @Test func coreSteeringAndThermalStateChangeTheNativeVote() {
        var core = DisplayLinkCore(period: 1.0 / 120)
        #expect(core.promotionRange(at: 0, screenMaximum: 120) == nil)
        core.start()
        #expect(core.promotionRange(at: 0, screenMaximum: 120) == high)
        core.noteInput(at: 1)
        core.setCapped(true)
        #expect(core.promotionRange(at: 1, screenMaximum: 120) == nil)
        core.setCapped(false)
        core.setThermal(.fair)
        #expect(core.promotionRange(at: 1, screenMaximum: 120) == high)
        let rest = 1 + DisplayLinkConstants.steeredIdle + 0.001
        #expect(core.promotionRange(at: rest, screenMaximum: 120) == nil)
        core.noteInput(at: rest)
        let cap30 = DisplayRefreshRange(minimum: 15, maximum: 30, preferred: 30)
        let cap20 = DisplayRefreshRange(minimum: 10, maximum: 20, preferred: 20)
        core.setThermal(.serious)
        #expect(core.promotionRange(at: rest, screenMaximum: 120) == nil)
        #expect(core.promotionRange(at: rest + 10, screenMaximum: 120) == cap30)
        core.setThermal(.critical)
        #expect(core.promotionRange(at: rest, screenMaximum: 120) == cap30)
        #expect(core.promotionRange(at: rest + 10, screenMaximum: 120) == cap20)
        core.setThermal(.nominal)
        core.setAmbientFPS(60)
        #expect(core.promotionRange(at: rest, screenMaximum: 120) == high)
        #expect(core.promotionRange(at: rest + 10, screenMaximum: 120) == nil)
        core.setAmbientFPS(nil)
        core.setUnfocusedFPS(30)
        core.setFocused(false)
        #expect(core.promotionRange(at: rest + 10, screenMaximum: 120) == cap30)
        core.setFocused(true)
        #expect(core.promotionRange(at: rest + 10, screenMaximum: 120) == high)
    }

    @Test func lowCadencesRequireAnExplicitActiveCapAndNeverReachTheLegacyHintLink() throws {
        typealias Range = DisplayRefreshRange
        for hz: Double in [1, 10, 15, 20, 24, 29.97, 30, 48, 59.4] {
            let cap = try #require(Range.promotion(hz, active: true, sub60Cap: true))
            #expect(cap.minimum == max(1, (cap.maximum / 2).rounded(.down)))
            #expect(cap.maximum == cap.preferred && cap.maximum <= Float(hz))
            #expect(cap.legacyHint == nil)
            #expect(Range.promotion(hz, active: false, sub60Cap: true) == nil)
            #expect(Range.promotion(hz, active: true) == nil)
        }
        for invalid: Double in [0.5, 59.5, 59.94, 60, 60.5, .nan, .infinity] {
            #expect(Range.promotion(invalid, active: true, sub60Cap: true) == nil)
        }
        for panel: Double in [60, 120] {
            var core = DisplayLinkCore(period: 1 / panel)
            core.setAmbientFPS(30)
            #expect(core.promotionRange(at: 0, screenMaximum: panel) == nil)
            core.start()
            #expect(core.promotionRange(at: 0, screenMaximum: panel) == Range(minimum: 15, maximum: 30, preferred: 30))
            core.setAmbientFPS(nil)
            core.setThermal(.critical)
            #expect(core.promotionRange(at: 0, screenMaximum: panel) == Range(minimum: 10, maximum: 20, preferred: 20))
            _ = core.coast()
            #expect(core.promotionRange(at: 0, screenMaximum: panel) == nil)
        }
        var slowed = DisplayLinkCore(period: 1.0 / 30)
        slowed.start()
        slowed.setThermal(.serious)
        #expect(slowed.promotionRange(at: 0, screenMaximum: nil)?.preferred == 30)
        slowed.noteInput(at: 0)
        #expect(slowed.promotionRange(at: 0, screenMaximum: nil) == nil)
    }

    @Test func nativeStateDeduplicatesRangeAndPauseWritesAndBlocksLateCallbacks() {
        var ca = DisplayLinkCAState(supportsRange: true)
        func apply(_ next: DisplayRefreshRange?) -> DisplayRefreshRange? { ca.setDesiredRange(next) }
        func pause(_ value: Bool) -> Bool { ca.setPaused(value) }
        func invalidate() -> Bool { ca.invalidate() }
        #expect(ca.isPaused && !ca.isInvalidated && ca.appliedRange == .automatic)
        #expect(apply(nil) == nil)
        #expect(apply(high) == high && apply(high) == nil)
        #expect(!pause(true) && pause(false) && !pause(false))
        #expect(apply(faster) == faster && apply(nil) == .automatic && apply(nil) == nil)
        #expect(invalidate() && !invalidate())
        #expect(ca.isPaused && ca.isInvalidated && !pause(false) && apply(high) == nil)
        var unsupported = DisplayLinkCAState(supportsRange: false)
        let result = unsupported.setDesiredRange(high)
        #expect(result == nil && unsupported.appliedRange == .automatic)
        let runs = unsupported.setPaused(false)
        #expect(runs && !unsupported.isPaused)
    }

    @Test func pausedHintsKeepTheirVoteUntilAChangeOrDisplayWake() {
        var state = DisplayPromotion.uninitialized
        func step(_ event: DisplayPromotion.Event) -> [DisplayPromotion.Effect] { state.step(event) }
        #expect(step(.sync(nil)).isEmpty)
        #expect(step(.sync(high)) == [.create(high)])
        #expect(step(.attached(high)).isEmpty && state == .active(high))
        #expect(step(.sync(high)).isEmpty)
        #expect(step(.sync(faster)) == [.setRange(faster)])
        #expect(step(.sync(nil)) == [.setPaused(true)] && step(.sync(nil)).isEmpty)
        #expect(step(.sync(faster)) == [.setPaused(false)])
        #expect(step(.sync(nil)) == [.setPaused(true)])
        #expect(step(.sync(high)) == [.setRange(high), .setPaused(false)])
        #expect(step(.sync(nil)) == [.setPaused(true)])
        #expect(step(.invalidate) == [.invalidate] && step(.invalidate).isEmpty)
        #expect(step(.sync(high)) == [.create(high)])
        #expect(step(.markUnsupported).isEmpty && step(.sync(high)).isEmpty)
        #expect(step(.invalidate).isEmpty && state == .unsupported)
    }

    @Test func validPeriodsSeedRefreshExactToOneNanosecond() {
        typealias Clock = DisplayLinkClock
        #expect(Clock.hzPeriodNS(120) == 8_333_333)
        #expect(Clock.millihertzPeriodNS(120_000) == 8_333_333)
        #expect(Clock.cvPeriodNS(value: 1, scale: 120) == 8_333_333)
        #expect(Clock.cvPeriodNS(value: 1001, scale: 60_000) == 16_683_333)
        #expect(Clock.cvPeriodNS(value: 1, scale: 120, indefinite: true) == nil)
        #expect(Clock.cvPeriodNS(value: 1, scale: 0) == nil && Clock.cvPeriodNS(value: 0, scale: 120) == nil)
        #expect(Clock.millihertzPeriodNS(0) == nil)
        for invalid: Double in [0, -60, .nan, .infinity, -.infinity, .leastNormalMagnitude, .greatestFiniteMagnitude] {
            #expect(Clock.hzPeriodNS(invalid) == nil)
        }
        let period = 1.0 / 120
        #expect(Clock.caPeriodNS(timestamp: 10, target: 10 + 4 * period, duration: period) == 8_333_333)
        #expect(Clock.caPeriodNS(timestamp: 10, target: 10 + 1.0 / 60, duration: 0) == 16_666_667)
        for (ts, target, duration): (Double, Double, Double) in [
            (10, 10, 0), (10, 9, 0), (10, 12.5, 0), (.nan, 10.016, .nan), (0, 0.016, -0.016)
        ] {
            #expect(Clock.caPeriodNS(timestamp: ts, target: target, duration: duration) == nil)
        }
    }

    @Test func targetsUseNativeTimestampsThenDurationsThenTheFallback() {
        typealias Clock = DisplayLinkClock
        func resolve(_ t: Double, _ ts: Double, _ d: Double, _ now: Double) -> Double {
            Clock.resolveCATarget(target: t, timestamp: ts, duration: d, mediaNow: now, fallbackNS: 16_000_000)
        }
        #expect(resolve(100.008, 100, 1.0 / 120, 100.001) == 100.008)
        #expect(resolve(0, 100, 1.0 / 120, 100.001) == 100 + 1.0 / 120)
        #expect(resolve(.nan, 0, 0, 100) == 100.016)
        #expect(resolve(0, 0, 0, 0) == 0)
        #expect(Clock.mediaTargetTime(now: 0, mediaNow: 50, mediaTarget: 50.016) == 0.016)
        #expect(Clock.mediaTargetTime(now: 0.032, mediaNow: 50.032, mediaTarget: 50.016) == 0.016)
        #expect(Clock.mediaTargetTime(now: 7, mediaNow: .nan, mediaTarget: 50) == 7)
        #expect(Clock.mediaTargetTime(now: 7, mediaNow: 50, mediaTarget: .infinity) == 7)
        #expect(Clock.mediaTickAge(mediaNow: 50.004, mediaFired: 50.001) == 0.003)
        #expect(Clock.mediaTickAge(mediaNow: 50.001, mediaFired: 50.004) == 0)
        #expect(Clock.mediaTickAge(mediaNow: 50, mediaFired: 0) == 0)
        #expect(Clock.mediaTickAge(mediaNow: .nan, mediaFired: 50) == 0)
        #expect(Clock.targetTime(now: 0, hostNow: 100, hostTarget: 116, frequency: 1000) == 0.016)
        #expect(Clock.targetTime(now: 0.032, hostNow: 132, hostTarget: 116, frequency: 1000) == 0.016)
    }
}

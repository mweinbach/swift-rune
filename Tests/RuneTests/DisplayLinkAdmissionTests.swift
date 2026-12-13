import Testing
@testable import Rune

@Suite("Display link tick admission")
struct DisplayLinkAdmissionTests {
    @Test func coalescesUrgentRequestsAndResumesNormalSpacing() {
        var core = DisplayLinkCore(period: 0.016)
        core.start()
        #expect(core.claim(tick: 0.016, now: 0) == .tick(0.016))
        core.presented(at: 0.001)
        #expect(core.claim(tick: nil, now: 0.003) == .wait)
        for _ in 0..<3 { core.admitOnce() }
        #expect(core.isUrgent)
        let opportunity = core.claim(tick: nil, now: 0.004)
        #expect(opportunity == .urgentNow)
        #expect(opportunity.urgentAdmitted)
        #expect(opportunity.target == .some(.none))
        #expect(!core.isUrgent)
        core.presented(at: 0.005)
        #expect(core.claim(tick: nil, now: 0.006) == .wait)
        #expect(core.claimWithSkip(tick: 0.024, staleTick: false, now: 0.007).skip == .submitGap)
        #expect(core.claim(tick: 0.032, now: 0.016) == .tick(0.032))
    }

    @Test func coastingUrgentDoesNotRearmAfterFailureAndStopClearsAdmission() {
        var core = DisplayLinkCore(period: 1 / 120)
        core.start()
        #expect(core.claim(tick: nil, now: 0) == .now)
        core.presented(at: 0.001)
        core.coast()
        core.admitOnce()
        #expect(!core.defersStart(at: 0.003))
        core.start()
        #expect(core.claim(tick: nil, now: 0.003) == .urgentNow)
        #expect(core.claim(tick: nil, now: 0.004) == .wait)
        core.admitOnce()
        core.stop()
        #expect(!core.isUrgent)
    }

    @Test func tickAndRestedOpportunitiesConsumeUrgentWithoutLeaking() {
        for target: Double? in [nil, 0.016] {
            var core = DisplayLinkCore(period: 0.016)
            core.start()
            core.admitOnce()
            let first = core.claim(tick: target, now: 0)
            #expect(first == (target == nil ? .now : .tick(0.016)))
            #expect(!first.urgentAdmitted && !core.isUrgent)
            core.presented(at: 0.001)
            #expect(core.claim(tick: nil, now: 0.003) == .wait)
        }
    }

    @Test func ambientAndPowerCapsAllowOnlyOneUrgentBypass() {
        var core = DisplayLinkCore(period: 1 / 120)
        core.setCapped(true)
        core.setAmbientPeriod(1 / 30)
        core.start()
        #expect(core.capPeriod(at: 0) == 1.0 / 30.0)
        #expect(core.claim(tick: nil, now: 0) == .now)
        core.presented(at: 0.001)
        #expect(core.claim(tick: 0.016, now: 0.008) == .wait)
        core.admitOnce()
        #expect(core.claim(tick: 0.016, now: 0.008) == .urgentNow)
        core.presented(at: 0.009)
        #expect(core.claim(tick: 0.024, now: 0.016) == .wait)
        core.noteInput(at: 0.017)
        #expect(core.capPeriod(at: 0.018) == DisplayLinkConstants.lowPowerFrame)
        #expect(core.claim(tick: 0.032, now: 0.024) == .tick(0.032))
    }

    @Test func fallbackRetryRestoresFutureSlotWithoutStealingANewerTick() {
        var core = DisplayLinkCore(period: 0.016)
        core.start()
        #expect(core.claim(tick: 0.016, now: 0) == .tick(0.016))
        let retry = core.claimSlotRetry(tick: nil, staleTick: true, now: 0.001,
                                        retryTarget: 0.016, retryUrgent: false)
        #expect(retry.opportunity == .tick(0.016) && retry.skip == nil)
        core.presented(at: 0.002)
        let fresh = core.claimSlotRetry(tick: 0.032, staleTick: false, now: 0.016,
                                        retryTarget: 0.016, retryUrgent: false)
        #expect(fresh.opportunity == .tick(0.032))
        let stale = core.claimSlotRetry(tick: nil, staleTick: true, now: 0.017,
                                        retryTarget: 0.016, retryUrgent: false)
        #expect(stale.opportunity == .wait && stale.skip == .stale)
        let admitted = core.claimSlotRetry(tick: nil, staleTick: false, now: 0.018,
                                           retryTarget: nil, retryUrgent: true)
        #expect(admitted.opportunity == .urgentNow && admitted.skip == nil)
    }

    @Test func preservesFullRefreshWhenAdvancingTicksHaveLittleSubmissionGap() {
        var core = DisplayLinkCore(period: 0.016)
        core.start()
        #expect(core.claim(tick: 0.016, now: 0) == .tick(0.016))
        core.presented(at: 0.01599)
        #expect(core.claimWithSkip(tick: 0.032, staleTick: false, now: 0.01599).skip == .submitGap)
        #expect(core.claimWithSkip(tick: 0.017, staleTick: false, now: 0.016).skip == .targetGap)
        #expect(core.claimWithSkip(tick: 0.016, staleTick: false, now: 0.016).skip == .stale)
        #expect(core.claim(tick: 0.032, now: 0.016) == .tick(0.032))
        #expect(DisplayLinkPacer.permits(lastPresent: 0, lastTarget: nil, target: 0.03,
                                        now: 0.0021, period: 0.02))
    }

    @Test func preciseScrollTemporarilyWidensTheCoastingFreshnessWindow() {
        var core = DisplayLinkCore(period: 0.016)
        core.notePreciseScroll(at: 1, active: true)
        #expect(core.isPreciseScrolling(at: 1.100))
        #expect(!core.isPreciseScrolling(at: 1.101))
        #expect(DisplayLinkConstants.tickIsFreshForScroll(tickAge: 0.007, hwPeriod: 0.016,
                                                           wasCoasting: true, preciseScroll: true))
        #expect(!DisplayLinkConstants.tickIsFreshForScroll(tickAge: 0.007, hwPeriod: 0.016,
                                                            wasCoasting: true, preciseScroll: false))
        core.notePreciseScroll(at: 2, active: true)
        core.notePreciseScroll(at: 2.001, active: false)
        #expect(!core.isPreciseScrolling(at: 2.002))
        core.notePreciseScroll(at: 3, active: true)
        core.stop()
        #expect(!core.isPreciseScrolling(at: 3))
    }
}

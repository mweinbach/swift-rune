import Testing
@testable import Rune

@Suite("Display-link claims, scanout lead and idle pause")
struct DisplayLinkClaimTests {
    @Test func noSubmitRestoresTickAndUrgency() {
        var core = DisplayLinkCore(period: 1 / 120)
        core.start()
        core.admitOnce()
        core.notePreciseScroll(at: 0, active: true)
        let unclaimed = core
        let reservation = core.claimWithRollback(tick: 0.016, now: 0.003)
        #expect(reservation.opportunity == .tick(0.016))
        #expect(!core.isUrgent)
        core.unclaim(reservation.rollback)
        #expect(core == unclaimed)
        #expect(core.coastImmediate() == [.stopLink])
        #expect(core.state == .stopped)
        #expect(core.coastImmediate() == [])
        #expect(core.isUrgent)
        #expect(core.isPreciseScrolling(at: 0.004))
        #expect(core.start() == [.startLink])
        #expect(core.claim(tick: 0.016, now: 0.004) == .tick(0.016))
    }

    @Test func caPausePreservesTheUnconsumedTargetButHardStopDropsIt() throws {
        let callback = DisplayLinkCallbackSeqlock()
        #expect(callback.onTick(target: 2100, firedAt: 100))
        let claim = callback.takeTargetSeq()
        #expect(claim.target == 2100)
        callback.unconsume(try #require(claim.consumed))
        callback.pauseStopped()
        #expect(!callback.onTick(target: 2400, firedAt: 400))
        callback.armActive()
        let restored = callback.takeTargetSeq()
        #expect(restored.target == 2100 && restored.firedAt == 100)
        callback.unconsume(try #require(restored.consumed))
        callback.reset()
        #expect(!callback.onTick(target: 3300, firedAt: 1300))
        callback.armActive()
        #expect(callback.takeTarget().target == 0)
        #expect(callback.onTick(target: 4100, firedAt: 2100))
    }

    @Test func pausedMediaCallbacksDoNotMutateRefreshRateOrRearmWakes() throws {
        let ca = DisplayLinkMediaPulses()
        ca.periodNS = 16_666_667
        #expect(ca.receive(timestamp: 0, target: 1 / 60, duration: 1 / 60, firedAt: 0))
        let snapshot = try #require(ca.takeWithReceipt())
        ca.unconsume(snapshot.consumed)
        ca.pauseStopped()
        #expect(!ca.receive(timestamp: 0, target: 1 / 120, duration: 1 / 120, firedAt: 0))
        #expect(ca.periodNS == 16_666_667)
        ca.armActive()
        #expect(ca.take()?.target == snapshot.target)
        ca.reset()
        #expect(!ca.receive(timestamp: 0, target: 1 / 120, duration: 1 / 120, firedAt: 0))
        #expect(ca.take() == nil)
    }

    @Test func callbackCannotRestoreAnOlderTargetOverANewerRefresh() throws {
        let callback = DisplayLinkCallbackSeqlock()
        callback.onTick(target: 100, firedAt: 1)
        let first = try #require(callback.takeTargetSeq().consumed)
        callback.onTick(target: 200, firedAt: 101)
        callback.unconsume(first)
        #expect(callback.takeTarget().target == 200)
        callback.unconsume(first)
        #expect(callback.takeTarget().target == 0)
    }

    @Test func coreVideoKeepsCoastingButDropsThePromotionVote() {
        var core = DisplayLinkCore(period: 1 / 120)
        core.start()
        #expect(core.promotionRange(at: 0, screenMaximum: 120) != nil)
        #expect(core.coast() == [.armCoast(ticksLeft: DisplayLinkConstants.keepAliveTicks(period: 1 / 120))])
        #expect(core.hardwareRunning)
        #expect(core.promotionRange(at: 0, screenMaximum: 120) == nil)
        #expect(core.start() == [.resumeActive])
        #expect(core.promotionRange(at: 0, screenMaximum: 120) != nil)
    }

    @Test(arguments: [120, 60])
    func trackpadScrollUsesActiveAgeWindowWhileTheLinkIsCoasting(hz: Int) {
        let period = 1 / Double(hz)
        let phase = hz == 120 ? 0.003 : 0.006
        let age = hz == 120 ? 0.007 : 0.014
        let lead = 2 * period - age
        let short = DisplayLinkConstants.minTickLead(hwPeriod: period)
        #expect(!DisplayLinkConstants.tickIsFresh(tickAge: age, targetLead: lead, hwPeriod: period, wasCoasting: true))
        #expect(DisplayLinkConstants.tickIsFreshForScroll(tickAge: age, targetLead: lead, hwPeriod: period,
                                                           wasCoasting: true, preciseScroll: true))
        #expect(!DisplayLinkConstants.tickIsFresh(tickAge: period, targetLead: lead, hwPeriod: period, wasCoasting: false))
        #expect(!DisplayLinkConstants.tickIsFresh(tickAge: 0, targetLead: short, hwPeriod: period, wasCoasting: false))
        #expect(!DisplayLinkConstants.tickIsFresh(tickAge: 0, targetLead: 1, hwPeriod: 0, wasCoasting: true))

        var core = DisplayLinkCore(period: period)
        #expect(core.start() == [.startLink])
        for i in 0..<hz {
            let at = Double(i) * period
            let now = at + phase
            let target = at + period * 2
            let idle = !core.isPaced
            #expect(core.start() == (i == 0 ? [] : [.resumeActive]))
            core.notePreciseScroll(at: now, active: true)
            #expect(DisplayLinkConstants.tickIsFreshForScroll(
                tickAge: now - at, targetLead: target - now, hwPeriod: period,
                wasCoasting: idle, preciseScroll: core.isPreciseScrolling(at: now)))
            #expect(core.claim(tick: target, now: now) == .tick(target))
            core.presented(at: now)
            core.coast()
        }
        core.notePreciseScroll(at: 1, active: false)
        #expect(!core.isPreciseScrolling(at: 2))
        #expect(core.stopIfExpired(callbackExpired: true) == [.stopLink])
    }
}

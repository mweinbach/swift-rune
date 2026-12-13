import Testing
@testable import Rune

@Suite("Display-link queue recovery")
struct PresentDrainTests {
    static let period = 0.016666666

    /// A drawable takes one ordered vsync slot. When a stall moves one slot
    /// ahead of its target, following frames stay behind until a gap appears.
    struct FIFO {
        var period: Double
        var latency: Int
        var core: DisplayLinkCore
        var lastSlot = 0
        var seq: UInt64 = 0
        var pending: [(id: UInt64, target: Double, slot: Int)] = []
        var lags: [Double] = []
        var skips: [Int] = []
        var offset: Double = 0
        static let jitter = 0.0001

        init(_ period: Double, latency: Int) {
            self.period = period
            self.latency = latency
            core = DisplayLinkCore(period: period)
            core.start()
        }

        mutating func retire(_ tick: Int) {
            while let item = pending.first, item.slot <= tick {
                pending.removeFirst()
                let time = Double(item.slot) * period + offset + Self.jitter
                lags.append(max(0, time - item.target))
                core.notePresented(item.id, presentedAt: time)
            }
        }

        @discardableResult
        mutating func step(_ tick: Int, acquire: Double = 0, cpu: Double = 0.001, extra: Int = 0) -> Bool {
            retire(tick)
            let now = Double(tick) * period
            let target = Double(tick + 2) * period
            switch core.claim(tick: target, now: now) {
            case .tick(let claimed):
                if claimed != target { Issue.record("changed display target") }
                seq += 1
                lastSlot = min(max(tick + 2 + extra, lastSlot + 1), tick + 2 + latency + extra)
                pending.append((seq, target, lastSlot))
                core.presented(at: now + acquire + cpu)
                core.noteSubmitted(seq, target: target, cpuWork: cpu)
                return true
            case .wait:
                skips.append(tick)
                return false
            case .now, .urgentNow:
                return true
            }
        }

        func lagSettled(last count: Int) -> Bool {
            lags.count >= count && lags.suffix(count).allSatisfy { abs($0 - Self.jitter) < 1e-10 }
        }
    }

    @Test func steady60And120HzAndNearBudgetFramesKeepFullRefresh() {
        for (period, work) in [(Self.period, 0.001), (0.008333333, 0.001), (Self.period, 0.014)] {
            for latency in 1...2 {
                var queue = FIFO(period, latency: latency)
                for tick in 0..<600 { queue.step(tick, cpu: work) }
                queue.retire(616)
                #expect(queue.skips.isEmpty)
                #expect(queue.lagSettled(last: 600))
            }
        }
    }

    @Test func cpuOrGPUStallDrainsWithoutConsecutiveSkipsOrChargingAcquireAsCPU() {
        for latency in 1...2 {
            for (cpuStall, blocking, stall, ticks) in [(true, false, 120, 720), (true, true, 40, 200),
                                                       (false, false, 30, 200), (true, false, 60, 360)] {
                var queue = FIFO(Self.period, latency: latency)
                var blocked = 0
                for tick in 0..<ticks {
                    if tick == stall {
                        let admitted = queue.step(tick, cpu: cpuStall ? 0.04 : 0.001, extra: latency)
                        #expect(admitted)
                        #expect(queue.lastSlot == tick + 2 + latency)
                    } else if cpuStall && (tick == stall + 1 || tick == stall + 2) {
                        queue.retire(tick)
                        if tick == stall + 2 { queue.lastSlot = stall + 4 + latency }
                    } else {
                        let wait = blocking && queue.lastSlot >= tick + 2
                        if queue.step(tick, acquire: wait ? 0.012 : 0), wait { blocked += 1 }
                    }
                }
                queue.retire(ticks + 16)
                #expect(!blocking || blocked >= 2)
                #expect(queue.skips.count == latency)
                #expect(queue.skips.allSatisfy { $0 > stall + 2 })
                #expect(zip(queue.skips, queue.skips.dropFirst()).allSatisfy { $1 - $0 > 1 })
                #expect(queue.lastSlot == ticks + 1)
                #expect(queue.lagSettled(last: ticks == 720 ? 500 : ticks == 360 ? 250 : 100))
            }
        }
    }

    @Test func sparse50FPSVideoOn60HzNeverLosesAPush() {
        var queue = FIFO(Self.period, latency: 2)
        var next = 1
        var delivered: [Int] = []
        var pending: Int?
        for tick in 0..<300 {
            while Double(next - 1) * 0.020 <= Double(tick) * Self.period, next <= 250 {
                #expect(pending == nil)
                pending = next
                next += 1
            }
            if let current = pending {
                if queue.step(tick) {
                    delivered.append(current)
                    pending = nil
                }
            } else {
                queue.retire(tick)
                queue.core.coast()
                queue.core.start()
            }
        }
        queue.retire(316)
        #expect(queue.skips.isEmpty)
        #expect(delivered == Array(1...250))
        #expect(queue.lagSettled(last: 250))
    }

    @Test func probeLearnsAStaticDisplayOffsetAndStillDrainsExtraLag() {
        var queue = FIFO(Self.period, latency: 2)
        queue.offset = Self.period
        for tick in 0..<200 { queue.step(tick, extra: tick == 80 ? 1 : 0) }
        #expect(queue.skips.count == 2)
        #expect(abs(queue.core.drain.floor - Self.period - FIFO.jitter) < 1e-10)
        #expect(queue.lastSlot == 201)
        queue.offset = 0
        for tick in 200..<220 { queue.step(tick) }
        #expect(abs(queue.core.drain.floor - FIFO.jitter) < 1e-10)
        #expect(queue.skips.count == 2)
    }

    @Test func healthyBaselinePreventsFalseFloorAndBackoffSaturates() throws {
        var drain = PresentDrain()
        var id: UInt64 = 0
        let period = Self.period
        func present(_ lag: Double) {
            id += 1
            let target = Double(id) * period
            drain.recordSubmitted(id, target: target, cpuWork: 0.001, hwPeriod: period)
            drain.recordPresented(id, presentedAt: target + lag, hwPeriod: period)
        }
        present(FIFO.jitter)
        for expected: UInt8 in [4, 8, 16, 32, 60] {
            for _ in 0..<64 {
                if case .pendingSkip = drain.phase { break }
                present(period)
            }
            let last = Double(id) * period
            #expect(drain.onTickOpportunity(lastTarget: last, target: last + period,
                                            hwPeriod: period, wasRested: false, urgent: false) == .skip)
            present(period)
            #expect(drain.floor == 0)
            guard case .monitoring(_, let cooldown, _) = drain.phase else {
                Issue.record("expected monitoring after probe")
                return
            }
            #expect(cooldown == expected)
        }
        present(FIFO.jitter)
        #expect(drain.phase == .initial)
    }

    private func backedUp() -> DisplayLinkCore {
        let period = Self.period
        var core = DisplayLinkCore(period: period)
        core.start()
        for i in 1...2 {
            let now = Double(i - 1) * period
            let target = now + period
            #expect(core.claim(tick: target, now: now) == .tick(target))
            core.presented(at: now + 0.001)
            core.noteSubmitted(UInt64(i), target: target, cpuWork: 0.001)
            core.notePresented(UInt64(i), presentedAt: target + period)
        }
        return core
    }

    @Test func skipReservesTheTargetAndUrgentBypassKeepsSkipArmed() {
        var core = backedUp()
        let p = Self.period
        core.admitOnce()
        #expect(core.claim(tick: 3 * p, now: 2 * p) == .tick(3 * p))
        core.presented(at: 2 * p + 0.001)
        let skip = core.claimWithSkip(tick: 4 * p, staleTick: false, now: 3 * p)
        #expect(skip.opportunity == .wait && skip.skip == .drain)
        #expect(core.claim(tick: nil, now: 3 * p + 0.010) == .wait)
        #expect(core.claim(tick: 5 * p, now: 4 * p) == .tick(5 * p))
    }

    @Test func naturalGapCreditsPendingSkipAndAllowsTheFirstProbe() {
        var core = backedUp()
        let p = Self.period
        #expect(core.claim(tick: 4 * p, now: 3 * p) == .tick(4 * p))
        guard case .awaitingProbe(afterSeq: 2, lagBefore: _, nextCooldown: _) = core.drain.phase else {
            Issue.record("expected gap credit")
            return
        }
        core.noteSubmitted(3, target: 4 * p, cpuWork: 0.001)
        core.notePresented(3, presentedAt: 4 * p + FIFO.jitter)
        #expect(core.drain.phase == .initial)
    }

    @Test func transactionMissedDrawableStopAndDisplayChangeResetOnlyRelevantState() {
        var core = backedUp()
        core.noteTransactionalFrame()
        #expect(core.drain.phase == .initial)
        let p = Self.period
        core.noteSubmitted(4, target: 4 * p, cpuWork: 0.001)
        core.notePresented(99, presentedAt: nil)
        core.notePresented(4, presentedAt: 5 * p)
        #expect(core.drain.phase == .initial)
        core.noteSubmitted(100, target: 6 * p, cpuWork: 0.001)
        core.noteSubmitted(102, target: 7 * p, cpuWork: 0.001)
        core.notePresented(100, presentedAt: 7 * p)
        core.notePresented(101, presentedAt: nil)
        core.notePresented(102, presentedAt: 8 * p)
        if case .pendingSkip = core.drain.phase {} else { Issue.record("expected pending skip") }
        core.noteSubmitted(103, target: 8 * p, cpuWork: 0.001)
        core.notePresented(103, presentedAt: nil)
        #expect(core.drain.phase == .initial)
        core.stop()
        #expect(core.drain.phase == .initial)
        #expect(core.drain.minSeenLag != nil)
        core.setPeriod(p + 0.0005)
        #expect(core.drain.minSeenLag != nil)
        core.setPeriod(p * 0.5)
        #expect(core.drain.minSeenLag == nil)
    }

    @Test func overrunMovesLastTargetToActualSubmissionToPreventBursts() {
        let p = Self.period
        var core = DisplayLinkCore(period: p)
        core.start()
        #expect(core.claim(tick: p, now: 0) == .tick(p))
        core.presented(at: 0.0405)
        #expect(core.claim(tick: 3 * p, now: 0.043) == .wait)
        #expect(core.claim(tick: 4 * p, now: 3 * p) == .tick(4 * p))
    }
}

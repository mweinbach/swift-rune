// crates/rune/src/runtime/frame/wall_wakes_tests.rs
import Foundation
import Testing
@testable import Rune

@Suite("Wall-clock wake deadlines")
@MainActor
struct WallWakeTests {
    private let base = Date(timeIntervalSince1970: 1_768_435_200)
    private let baseMS: Int64 = 1_768_435_200_000

    private struct TimerState {
        var armed = false
        var fires: [Date] = []
        var events: [ClockChangeKind] = []
    }

    private func timer() -> Runtime<TimerState> {
        let due = base.addingTimeInterval(60)
        let rt = Runtime(state: TimerState(), viewport: Vec2(100, 40)) { _, _ in el() }
        rt.setWallTime(base)
        rt.onClockChange { state, kind, _ in state.events.append(kind) }
        rt.poll = { state, _, tx in
            if !state.armed {
                tx.wakeAtWallTime(due)
                state.armed = true
            }
            if tx.wallTime() >= due { state.fires.append(tx.wallTime()) }
            return false
        }
        _ = rt.frameStep(dt: 0)
        return rt
    }

    @Test func reachesCalendarBoundaryExactlyOnce() {
        let rt = timer()
        #expect(rt.wallTime() == base)
        #expect(rt.wakeDeadline() == 60 && rt.nextWake() == 60)
        _ = rt.frameStep(dt: 59)
        #expect(rt.state.fires.isEmpty)
        #expect(rt.wakeDeadline() == 60)
        _ = rt.frameStep(dt: 1)
        #expect(rt.state.fires == [base.addingTimeInterval(60)])
        #expect(rt.wakeDeadline() == nil && rt.wallWakes.isEmpty && rt.wakeDeadlines.isEmpty)
    }

    @Test func forwardJumpWakesImmediatelyWithoutAdvancingAnimationTime() {
        let rt = timer()
        rt.advanceWallTime(.seconds(120))
        rt.notifyClockChange(.systemClockAdjusted)
        #expect(rt.clockGeneration() == 1)
        #expect(rt.state.events == [.systemClockAdjusted])
        #expect(rt.clock() == 0 && rt.wakeDeadline() == 0 && rt.nextWake() == 0)
        _ = rt.frameStep(dt: 0)
        #expect(rt.state.fires == [base.addingTimeInterval(120)])
        #expect(rt.wallWakes.isEmpty && rt.wakeDeadline() == nil)
    }

    @Test func backwardStepPostponesWake() {
        let rt = timer()
        rt.setWallTime(base.addingTimeInterval(-300))
        rt.notifyClockChange(.systemClockAdjusted)
        #expect(rt.wakeDeadline() == 360)
        _ = rt.frameStep(dt: 60)
        #expect(rt.state.fires.isEmpty && rt.wakeDeadline() == 360)
        _ = rt.frameStep(dt: 300)
        #expect(rt.state.fires == [base.addingTimeInterval(60)])
        #expect(rt.wallWakes.isEmpty && rt.wakeDeadline() == nil)
    }

    @Test func replacementCrossesTimeDomainsAndCancellationShadowsBoth() {
        let key = WakeKey(7)
        let rt = Runtime(state: [Double](), viewport: Vec2(100, 40)) { _, _ in el() }
        rt.setWallTime(base)
        rt.poll = { state, at, _ in state.append(at); return false }
        rt.update { _, tx in tx.wakeAtKey(key, 10) }
        rt.schedulePendingWakes()
        #expect(rt.wakeDeadline() == 10)
        rt.update { _, tx in tx.wakeAtWallTimeKey(key, base.addingTimeInterval(40)) }
        #expect(rt.wakeDeadline() == 40 && rt.pollWakeDeadline() == nil)
        rt.schedulePendingWakes()
        #expect(rt.wakeDeadline() == 40 && rt.keyedWakeSchedule.armed.isEmpty)
        rt.update { _, tx in tx.wakeAtUnixKey(key, baseMS + 25_000) }
        rt.schedulePendingWakes()
        #expect(rt.wakeDeadline() == 25 && rt.wallWakes.keyed.count == 1)
        rt.update { _, tx in tx.wakeAfterKey(key, 30) }
        #expect(rt.wakeDeadline() == 30 && rt.pollWakeDeadline() == nil)
        rt.schedulePendingWakes()
        #expect(rt.wallWakes.isEmpty && rt.wakeDeadline() == 30)
        rt.update { _, tx in tx.wakeAtUnixKey(key, baseMS + 15_000) }
        rt.schedulePendingWakes()
        rt.update { _, tx in tx.cancelWake(key) }
        #expect(rt.wakeDeadline() == nil)
        _ = rt.frameStep(dt: 45)
        #expect(rt.state == [45])
        #expect(rt.wallWakes.isEmpty && rt.wakeDeadline() == nil)
    }

    @Test func memoReplaysUntilBoundaryAndClearsAfterUnmount() {
        struct Page { var shown = true; var count = 0 }
        var samples: [Int64] = []
        let minute1 = base.addingTimeInterval(60)
        let minute2 = baseMS + 120_000
        let rt = Runtime(state: Page(), viewport: Vec2(200, 60)) { state, cx in
            guard state.shown else { return text("off \(state.count)") }
            return memo("wall-clock", 0) {
                samples.append(cx.unixMS())
                if cx.wallTime() < minute1 { cx.wakeAtWallTime(minute1) }
                else { cx.wakeAtUnix(minute2) }
                return text("now \(cx.unixMS())")
            }
        }
        rt.setWallTime(base)
        _ = rt.frameStep(dt: 0)
        #expect(samples == [baseMS])
        #expect(rt.wakeDeadline() == 60)
        rt.update { state, _ in state.count += 1 }
        _ = rt.frameStep(dt: 20)
        #expect(samples == [baseMS] && rt.wakeDeadline() == 60)
        _ = rt.frameStep(dt: 40)
        #expect(samples == [baseMS, baseMS + 60_000])
        #expect(rt.wakeDeadline() == 120)
        rt.update { state, _ in state.shown = false }
        _ = rt.frameStep(dt: 0)
        #expect(rt.wakeDeadline() == nil && rt.wallWakes.isEmpty)
    }

    @Test func lazyMemoReplaysOnlyMountedRowsWithoutFlatteningDependencies() {
        let clock = ViewWallClock()
        clock.request(.seconds(10))
        let outer = DeferredMemoReads(), inner = DeferredMemoReads()
        outer.insert(.init(immediate: [.wallWake(.seconds(30))], deferred: [inner]), at: 1)
        inner.insert(.init(immediate: [.wallWake(.seconds(10))]), at: 2)
        let cache = MemoCache()
        func replay(verification: Bool = false) {
            clock.deadline = nil
            let scope = MemoBuildScope(cache: cache, envHash: 0,
                geometry: MemoGeometry().withWallClock(clock), pass: cache.currentPass)
            scope.isVerificationDryRun = verification
            scope.record(deferred: outer)
            #expect(scope.topLevelReads.immediate.isEmpty)
        }
        replay()
        #expect(clock.deadline == .seconds(10))
        replay(verification: true)
        #expect(clock.deadline == nil)
        inner.retain { _ in false }
        replay()
        #expect(clock.deadline == .seconds(30))
        outer.retain { _ in false }
        replay()
        #expect(clock.deadline == nil)
    }

    @Test func builderInvalidatesClockMemosAndCanRearm() {
        var generations: [UInt64] = []
        let app = App(title: "Clock", size: Vec2(200, 60), state: [ClockChangeKind]()) { _, cx in
            memo("clock-generation", 0) {
                generations.append(cx.clockGeneration())
                return text("Generation \(cx.clockGeneration())")
            }
        }.onClockChange { state, kind, tx in
            state.append(kind)
            tx.wakeAtUnixKey(WakeKey(0), tx.unixMS() + 750)
        }
        let rt = app.makeRuntime()
        rt.setWallTime(base)
        _ = rt.frameStep(dt: 0)
        let events: [ClockChangeKind] = [.timeZoneChanged, .significantTimeChange, .systemClockAdjusted]
        for kind in events {
            rt.notifyClockChange(kind)
            #expect(rt.wakeDeadline() == 0.75)
            _ = rt.frameStep(dt: 0)
        }
        #expect(rt.state == events)
        #expect(generations == [0, 1, 2, 3])
        rt.setOnClockChange(nil)
        rt.notifyClockChange(.timeZoneChanged)
        #expect(rt.state == events && rt.clockGeneration() == 4)
    }

    @Test func requestSnapshotsPreserveBothClockDomains() {
        let key = WakeKey(19)
        let rt = Runtime(state: (), viewport: Vec2(100, 40)) { _, _ in el() }
        rt.setWallTime(base)
        rt.update { _, tx in
            #expect(tx.unixMS() == baseMS)
            tx.wakeAfter(4)
            tx.wakeAtUnix(baseMS + 2_500)
            tx.wakeAtUnixKey(key, baseMS + 125)
            let before = tx.requested()
            #expect(before.wakes() == [4])
            #expect(before.nextWake() == 0.125)
            #expect(before.keyedWakes().first?.kind == .atWall(base.addingTimeInterval(0.125)))
            var more = Tx.at(0)
            more.wakeAtWallTime(base.addingTimeInterval(2))
            more.cancelWake(key)
            tx.merge(more)
            #expect(tx.requested().nextWake() == 2 && before.nextWake() == 0.125)
        }
        rt.schedulePendingWakes()
        #expect(rt.wakeDeadline() == 2)
        rt.advanceWallTime(.seconds(3))
        _ = rt.pollHidden(at: 0)
        #expect(rt.wallWakes.isEmpty && rt.wakeDeadline() == 4)
    }

    @Test func precisionNegativeAndDistantInstants() {
        #expect(WallTime.unixMS(.nanoseconds(-1)) == -1)
        #expect(WallTime.unixMS(.nanoseconds(-1_000_001)) == -2)
        #expect(WallTime.unixMS(.milliseconds(Int64.min)) == Int64.min)
        #expect(WallTime.unixMS(.milliseconds(Int64.max)) == Int64.max)
        #expect(WallTime.unixMS(.seconds(Int64.max)) == Int64.max)
        var scheduled = WallWakeSchedule()
        scheduled.set(.zero, at: 0)
        scheduled.insert(.milliseconds(Int64.max))
        #expect(scheduled.next(at: 0, pending: [], includingPending: false) == 31_536_000)
        scheduled.insert(.nanoseconds(1))
        scheduled.insert(.nanoseconds(1))
        #expect(scheduled.unkeyed.count == 2)
        #expect(scheduled.next(at: 0, pending: [], includingPending: true) == 1e-9)
        _ = scheduled.drain(through: 1e-9)
        #expect(scheduled.unkeyed.count == 1)
    }
}

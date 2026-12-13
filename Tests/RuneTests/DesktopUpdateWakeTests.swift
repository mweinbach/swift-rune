import Testing
import RuneMotion
@testable import Rune

@Suite("Window update batches and producer wakes")
struct DesktopUpdateWakeTests {
    private func rested() -> (AppHandle<Int>, Runtime<Int>) {
        let rt = Runtime(state: 0, viewport: Vec2(10, 10)) { _, _ in
            el().sizeFull().bg(.black).instantChanges()
        }
        rt.setLiveVisible(true)
        _ = rt.renderFrame(at: 0)
        rt.poll = { polls, _, _ in polls += 1; return false }
        return (AppHandle<Int>(), rt)
    }

    @Test func configuredRuntimeLandsProducerChangesUnlessTheTransactionAsksForMotion() throws {
        let app = App(title: "Motion cause", size: Vec2(300, 220), state: false) { grown, _ in
            col().sizeFull().child(el().key("box").size(50, grown ? 160 : 40)
                .animateLayout(Spring.smooth(duration: 5)))
        }
        let runtime = app.makeRuntime(pixelScale: 1)
        let handle = app.handle()
        runtime.setLiveVisible(true)
        _ = runtime.renderFrame(at: 0)
        #expect(runtime.element(byKey: "box")?.rect[3] == 40)

        handle.update { grown, _ in grown = true }
        _ = handle.shared.applyStateUpdates(to: runtime, at: 0.01)
        _ = runtime.renderFrame(at: 0.01)
        #expect(runtime.element(byKey: "box")?.rect[3] == 160)
        #expect(!runtime.isAnimating)

        handle.update { grown, tx in
            tx.animated()
            grown = false
        }
        _ = handle.shared.applyStateUpdates(to: runtime, at: 0.02)
        _ = runtime.renderFrame(at: 0.02)
        _ = runtime.renderFrame(at: 0.12)
        let height = try #require(runtime.element(byKey: "box")?.rect[3])
        #expect(height > 40 && height < 160)
        #expect(runtime.isAnimating)
    }

    @Test func unchangedUpdatesAskNeitherWindowsNorLaunchersForAFrame() {
        let (handle, rt) = rested()
        let commits = rt.commitCount
        for tick in 1...100 {
            let time = Double(tick) / 100
            handle.updateIf { _, _ in false }
            let requests = handle.shared.applyStateUpdates(to: rt, at: time)
            let quiet = rt.keepResting(after: requests, at: time)
            #expect(quiet)
            for launcher in [false, true] {
                for visible in [true, false] {
                    let facts = WakeFacts(window: true, launcher: launcher, visible: visible, wasShown: visible,
                                          changed: requests.changedByUpdates, quiet: quiet)
                    #expect(WakeWork.of(facts, minimized: { false }) == .nothing)
                }
            }
        }
        #expect(rt.commitCount == commits)
        #expect(rt.currentTime == 0 && rt.state == 0)
    }

    @Test func aDueWakeSurvivesRepeatedEmptyUpdatesWithoutPolling() throws {
        let (handle, rt) = rested()
        let polled = rt.polledAt()
        handle.updateIf { _, tx in tx.wakeAfter(0); return false }
        let initial = handle.shared.applyStateUpdates(to: rt, at: 1)
        #expect(rt.keepResting(after: initial, at: 1))
        let due = try #require(rt.pollWakeDeadline())
        #expect(due == 1)
        for i in 1...20 {
            let now = 1 + Double(i) * 0.002
            handle.updateIf { _, _ in false }
            let requests = handle.shared.applyStateUpdates(to: rt, at: now)
            #expect(rt.keepResting(after: requests, at: now))
            #expect(rt.pollWakeDeadline() == due)
        }
        #expect(rt.polledAt() == polled)
        #expect(!rt.pollWindowWake(at: 1.05, wake: .timer, blocked: false, resting: true,
                                   compositorAnimating: { false }, flushShell: { true }))
        #expect(rt.state == 1)
    }

    @Test func explicitAndSetupWakesOverrideAnUnchangedBatchExactlyOnce() throws {
        var setupWake: Waker?
        let app = App(title: "Updates", state: 0) { _, _ in El() }.setup { setupWake = $0 }
        app.nativeSetup?(Waker())
        let handle = app.handle()
        let waker = try #require(setupWake)
        let (_, rt) = rested()
        for source in [handle.wake, waker.wake, handle.wakeUrgent] {
            handle.updateIf { _, _ in false }
            source()
            let requests = handle.shared.applyStateUpdates(to: rt, at: 1)
            #expect(!requests.onlyUpdates)
            #expect(!rt.keepResting(after: requests, at: 1))
            #expect(handle.shared.take().isEmpty)
            handle.updateIf { _, _ in false }
            #expect(handle.shared.take().onlyUpdates)
        }
        handle.updateIf { _, _ in false }
        handle.wake()
        let poll = handle.shared.applyStateUpdates(to: rt, at: 2)
        #expect(poll.pollOnly && !poll.onlyUpdates)
        #expect(!rt.pollProducer(at: 2, wake: .app, blocked: false))
        #expect(rt.state == 1)
    }

    @Test func noOpAdmissionPreservesChangesAndShellWork() {
        let (handle, rt) = rested()
        #expect(!rt.keepResting(after: handle.shared.take(), at: 0))
        handle.updateIf { _, _ in false }
        let batch = handle.shared.applyStateUpdates(to: rt, at: 1)
        #expect(!rt.keepResting(after: batch, at: 1, compositorAnimating: true))
        handle.updateIf { _, _ in false }
        handle.focus()
        let focus = handle.shared.applyStateUpdates(to: rt, at: 2)
        #expect(!focus.onlyUpdates)
        #expect(!rt.keepResting(after: focus, at: 2))
        handle.updateIf { _, _ in false }
        handle.update { n, _ in n += 1 }
        handle.updateIf { _, _ in false }
        let changed = handle.shared.applyStateUpdates(to: rt, at: 3)
        #expect(changed.onlyUpdates && changed.changedByUpdates)
        #expect(!rt.keepResting(after: changed, at: 3))
        #expect(rt.state == 1 && rt.isStale)
    }

    @Test func aFalseClosureWithAWindowEffectStillNeedsProcessing() {
        let (handle, rt) = rested()
        handle.updateIf { _, tx in tx.minimize(); return false }
        let requests = handle.shared.applyStateUpdates(to: rt, at: 1)
        #expect(requests.changedByUpdates)
        #expect(!rt.keepResting(after: requests, at: 1))
    }
}

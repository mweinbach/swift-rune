import Testing
import Rune
@testable import RunePerfMonitor

func panelMemory(_ at: Double, _ resident: UInt64, _ heap: Int64) -> MemorySample {
    let mb: UInt64 = 1_048_576
    var usage = Usage()
    usage.resident = resident * mb
    usage.residentPeak = (resident + 12) * mb
    usage.anonymousResident = (max(16, resident) - 16) * mb
    usage.privateCommit = (resident + 20) * mb
    return MemorySample(at: at, usage: usage, heapLiveBytes: heap * Int64(mb))
}

extension PerfPanelState {
    func draw(at: Double, _ seq: UInt64, _ work: Double) {
        observer.observeEncoded(at: at, seq: seq, outcome: .drawn,
                                updateMs: work * 0.6, encodeMs: work * 0.4)
    }

    @discardableResult
    func tick(_ feed: PerfProcessFeed, _ clock: Double, appChanged: Bool = true) -> PanelPollOutcome {
        pollWithClock(feed, now: clock, clock: clock, appChanged: appChanged)
    }
}

@Suite("Performance panel publication")
struct PanelLifecycleTests {
    @Test func hiddenPanelHoldsNoLeasesGateOrWakes() {
        let feed = PerfProcessFeed.manual()
        let panel = PerfPanelState()
        #expect(!panel.isVisible && !panel.hasActiveLease)
        for step in 0..<5 {
            let out = panel.tick(feed, Double(step) * 0.5, appChanged: false)
            #expect(out == PanelPollOutcome())
            #expect(feed.activeLeases == 0)
            #expect(!panel.gate.enabled)
        }
    }

    @Test func droppingPanelReleasesLeaseWhileObserverSurvives() {
        let feed = PerfProcessFeed.manual()
        let observer: PerfObserverHandle
        do {
            let panel = PerfPanelState()
            observer = panel.observer
            _ = panel.show(feed, now: 0, clock: 0)
            #expect(feed.activeLeases == 1)
            #expect(observer.gate.enabled)
            withExtendedLifetime(panel) {}
        }
        #expect(feed.activeLeases == 0)
        #expect(!observer.gate.enabled)
    }

    @Test func windowLeasesTrackIndependentFreezeAndResume() {
        let feed = PerfProcessFeed.manual()
        let one = PerfPanelState(), two = PerfPanelState()
        _ = one.show(feed, now: 0, clock: 0)
        #expect(feed.activeLeases == 1)
        #expect(one.hasActiveLease && !two.hasActiveLease)
        _ = two.show(feed, now: 0.05, clock: 0.05)
        #expect(feed.activeLeases == 2)
        #expect(one.hasActiveLease && two.hasActiveLease)
        one.close()
        #expect(feed.activeLeases == 1)
        #expect(!one.hasActiveLease && two.hasActiveLease)
        two.control(.freeze, at: 0.1, feed: feed)
        #expect(feed.activeLeases == 0)
        #expect(!two.hasActiveLease && !two.gate.enabled)
        two.control(.resume, at: 0.15, feed: feed)
        #expect(two.hasActiveLease && two.gate.enabled)
        #expect(feed.activeLeases == 1)
        two.hide(feed.history)
        #expect(feed.activeLeases == 0)
        #expect(feed.sampler.latest == nil)
    }

    @Test func warmupSteadyPublicationAndTrailingFlush() {
        let feed = PerfProcessFeed.manual(), panel = PerfPanelState()
        #expect(panel.show(feed, now: 0, clock: 0).changed)
        #expect(panel.isWarming && !panel.isSteady)
        let initial = panel.pubRev
        panel.draw(at: 0.05, 1, 2)
        let mid = panel.tick(feed, 0.05)
        #expect(!mid.changed)
        #expect(mid.wakeAt == 0.25)
        #expect(panel.pubRev == initial)
        #expect(panel.tick(feed, 0.25).changed)
        #expect(panel.pubRev == initial + 1)
        #if !os(WASI)
        #expect(panel.isWarming)
        #endif
        #expect(feed.pushSample(panelMemory(0.4, 128, 64)))
        #expect(panel.tick(feed, 0.5).changed)
        #expect(panel.isSteady && !panel.isWarming)
        let steady = panel.pubRev
        panel.draw(at: 0.9, 2, 2.2)
        let later = panel.tick(feed, 0.9)
        #expect(!later.changed)
        #expect(later.wakeAt == 1.5)
        #expect(panel.pubRev == steady)
        #expect(panel.tick(feed, 1.5, appChanged: false).changed)
        #expect(panel.pubRev == steady + 1)
        panel.control(.clear, at: 1.6, feed: feed)
        #expect(panel.tick(feed, 1.6).changed)
        #expect(panel.isWarming)
    }

    @Test func restCancelsWakeAndDirtiesOnlyActivity() {
        let feed = PerfProcessFeed.manual(), panel = PerfPanelState()
        feed.pushSample(panelMemory(0, 120, 60))
        #expect(panel.show(feed, now: 0, clock: 0).wakeAt != nil)
        panel.draw(at: 0.3, 1, 1.5)
        panel.tick(feed, 0.3)
        guard case .visible(_, .idleSettle, _, _, _) = panel.lifecycle else {
            Issue.record("Missing settle timer")
            return
        }
        panel.onRest(at: 10.3)
        guard case .visible(_, .quiet, _, .activityOnly, _) = panel.lifecycle else {
            Issue.record("Missing activity-only publication after rest")
            return
        }
    }

    @Test func idleSettlesOnceAndSuppressesOnlyUnpromptedDrawing() {
        for spike in [false, true] {
            let feed = PerfProcessFeed.manual(), panel = PerfPanelState()
            feed.pushSample(panelMemory(0, 128, 64))
            _ = panel.show(feed, now: 0, clock: 0)
            panel.draw(at: 0.3, 1, 2)
            #expect(panel.tick(feed, 0.3).changed)
            #expect(panel.isSteady)
            let idle = panel.tick(feed, 2.5, appChanged: false)
            #expect(idle.changed && idle.wakeAt == nil)
            guard case .visible(_, .quiet, _, _, _) = panel.lifecycle else {
                Issue.record("Unexpected timer after idle")
                return
            }
            let rev = panel.pubRev
            panel.draw(at: 2.505, 2, spike ? 20 : 1.1)
            if spike {
                #expect(panel.tick(feed, 2.51, appChanged: false).changed)
                #expect(panel.ceilMs > 8)
            } else {
                let out = panel.tick(feed, 3.6, appChanged: false)
                #expect(!out.changed && out.wakeAt == nil)
                #expect(panel.pubRev == rev)
                panel.draw(at: 3.61, 3, 2.4)
                #expect(panel.tick(feed, 3.61).changed)
            }
            #expect(panel.pubRev == rev + 1)
        }
    }

    @Test func sharedSamplesWaitForThisWindowToDoWorkAtRest() throws {
        #if !os(WASI)
        for resume in ["app", "window", "rest"] {
            let feed = PerfProcessFeed.manual(), panel = PerfPanelState()
            #expect(feed.pushSample(panelMemory(0, 100, 30)))
            #expect(panel.show(feed, now: 0, clock: 0).changed)
            panel.draw(at: 0.3, 1, 2)
            #expect(panel.tick(feed, 0.3).changed)
            #expect(panel.tick(feed, 2.5, appChanged: false).changed)
            guard case .visible(_, .quiet, _, _, _) = panel.lifecycle else {
                Issue.record("A settled panel must not keep waking its window")
                return
            }
            panel.draw(at: 2.505, 2, 2)
            let revision = panel.pubRev
            for t in 3...5 {
                #expect(feed.pushSample(panelMemory(Double(t), UInt64(100 + t), 30)))
                let out = panel.tick(feed, Double(t), appChanged: false)
                #expect(!out.changed && out.wakeAt == nil)
            }
            #expect(feed.history.samples.count == 4)
            #expect(panel.pubRev == revision && panel.snapshot?.process.samples.count == 1)
            if resume == "window" { panel.draw(at: 14.001, 3, 2) }
            if resume == "rest" { panel.onRest(at: 14.001) }
            #expect(panel.tick(feed, 14.002, appChanged: resume == "app").changed)
            let next = try #require(panel.snapshot)
            #expect(next.process.revision == feed.revision && next.process.samples.count == 4)
        }
        #endif
    }

    @Test func liveProjectionRetainsSequenceCountAndLatestInputButNoFrameArray() throws {
        let monitor = try WindowMonitor()
        monitor.setVisible(true)
        for i in 0..<3 {
            monitor.observeEncoded(at: Double(i) / 60, seq: UInt64(i), outcome: .drawn,
                                   updateMs: nil, encodeMs: nil,
                                   inputToFrame: i == 1 ? .microseconds(875) : nil)
        }
        let live = projectLiveSnapshot(monitor, at: 0.1, origin: 0, winRevision: 42, ceilMs: 16, process: .init())
        #expect(live.window.hasFrames && live.window.frames.isEmpty)
        #expect(live.window.frameCount == 3 && live.window.drawnFrameCount == 3)
        #expect(live.window.latestInputMs == 0.875)
        #expect(formatSummaryJSON(live).contains(#""frameCount":3"#))
        let full = projectSnapshot(monitor, at: 0.1, origin: 0, winRevision: 42, ceilMs: 16, process: .init())
        #expect(full.window.frames.map(\.seq) == [0, 1, 2])
        #expect(full.window.frameCount == 3 && full.window.latestInputMs == live.window.latestInputMs)
        monitor.control(.arm, at: 0.2)
        let armed = projectLiveSnapshot(monitor, at: 0.2, winRevision: 43, ceilMs: 16, process: .init())
        #expect(armed.window.frames.count == 3)
    }

    @Test func freezePreservesRingAndProcessSnapshotThroughHideAndExport() throws {
        let feed = PerfProcessFeed.manual().withOrigin(0), panel = PerfPanelState().withOrigin(0)
        feed.history.setExportRecording(true)
        feed.pushSample(panelMemory(0, 100, 50))
        _ = panel.show(feed, now: 0, clock: 0)
        panel.draw(at: 0.01, 1, 1.8)
        panel.draw(at: 0.02, 2, 3.1)
        panel.tick(feed, 0.3)
        let before = panel.pubRev
        #expect(panel.snapshot?.window.frames.isEmpty == true && panel.snapshot?.window.frameCount == 2)
        panel.control(.freeze, at: 0.35, feed: feed)
        #expect(panel.pubRev == before + 1)
        #expect(panel.snapshot?.window.capture == .frozen)
        #expect(panel.snapshot?.window.frames.map(\.seq) == [1, 2])
        #expect(!panel.tick(feed, 0.35).changed)
        #expect(panel.pubRev == before + 1)
        #expect(panel.isFrozen)
        #expect(feed.activeLeases == 0)
        let frozen = panel.liveRingBars
        var scratch = LiveRing()
        panel.copyLiveRingInto(&scratch)
        #expect(scratch.toArray() == frozen)
        let snapshot = try #require(panel.snapshot)
        #expect(frozen.count == 2)
        #expect(snapshot.process.latest?.residentBytes == 104_857_600)
        panel.draw(at: 0.4, 3, 25)
        panel.draw(at: 0.42, 4, 30)
        feed.pushSample(panelMemory(1.5, 260, 140))
        #expect(!panel.tick(feed, 2).changed)
        #expect(panel.liveRingBars == frozen)
        #expect(panel.snapshot == snapshot)
        panel.hide(feed.history)
        #expect(panel.captureExport(at: 2, feed: feed).memorySampleCount == 1)
        _ = panel.show(feed, now: 2, clock: 2)
        #expect(panel.snapshot?.process == snapshot.process)
        panel.control(.resume, at: 2.1, feed: feed)
        #expect(!panel.isFrozen && feed.activeLeases == 1)
        panel.draw(at: 2.12, 5, 2.5)
        #expect(panel.tick(feed, 2.15).changed)
        #expect(panel.liveRingBars.count == 3)
        #expect(panel.snapshot?.process.latest?.residentBytes == 272_629_760)
    }

    @Test func armedTriggerFreezesOnBreachWithLatestFeed() throws {
        let feed = PerfProcessFeed.manual()
        let panel = try PerfPanelState(.init(workBudget: .milliseconds(5), minimumSamples: 5))
        _ = panel.show(feed, now: 0, clock: 0)
        panel.control(.arm, at: 0.01, feed: feed)
        #expect(feed.activeLeases == 1)
        panel.draw(at: 0.02, 1, 3)
        #expect(!panel.isFrozen)
        feed.pushSample(panelMemory(0.025, 144, 50))
        panel.draw(at: 0.03, 2, 6.5)
        #expect(panel.isFrozen)
        #expect(panel.tick(feed, 0.035).changed)
        #expect(feed.activeLeases == 0)
        #expect(panel.snapshot?.window.capture == .frozen)
        #expect(panel.snapshot?.process == feed.metrics)
    }

    @Test func freezeCancelsTimerAndCloseDropsHistory() {
        let feed = PerfProcessFeed.manual(), panel = PerfPanelState()
        feed.pushSample(panelMemory(0, 110, 55))
        #expect(!panel.setVisible(false, feed: feed, now: 0, clock: 0).changed)
        let open = panel.show(feed, now: 0, clock: 0)
        #expect(open.changed && open.wakeAt != nil)
        panel.control(.freeze, at: 0.05, feed: feed)
        guard case .visible(.frozen(_, .some), .quiet, _, _, _) = panel.lifecycle else {
            Issue.record("Missing frozen history or pending timer")
            return
        }
        #expect(panel.applyAction(.close, at: 0.06, feed: feed) == nil)
        guard case .hidden(_, nil, _) = panel.lifecycle else {
            Issue.record("Unexpected retained history")
            return
        }
        #expect(feed.activeLeases == 0)
        #expect(Set<PerfAction>([.control(.freeze), .close]).count == 2)
    }

    @Test func observationUsesExclusiveStageDurationsAndOneLaunchOrigin() throws {
        let origin = launchOrigin()
        let feed = PerfProcessFeed.manual().withOrigin(origin)
        let panel = try PerfPanelState(.init(minimumSamples: 2))
            .withOrigin(origin).withHostSpanTable(HostSpanTable(["host.sync"]))
        #expect(panel.launchOrigin == origin && feed.origin == origin)
        #expect(!panel.isSeeded)
        _ = panel.show(feed, now: origin, clock: 0)
        let observer = panel.observer
        func stage(_ offset: Int, _ event: FrameStage, _ edge: StageBoundary, _ seq: UInt64) {
            let at = origin + (seq == 1 ? 0.5 : 1.2) + Double(offset) * 1e-6
            observer.observe(.stage(.init(at: at, stage: event, boundary: edge, seq: seq)))
        }
        stage(0, .layout, .begin, 1)
        stage(1_500, .layout, .end, 1)
        stage(1_500, .paint, .begin, 1)
        stage(2_000, .paint, .end, 1)
        observer.observeEncoded(at: origin + 0.502, seq: 1, outcome: .drawn, updateMs: 1.4, encodeMs: 0.6)
        stage(0, .redraw, .begin, 2)
        stage(0, .runtime, .begin, 2)
        let token = try #require(panel.hostSpans.enterSpan(HostSpanId(0)!, at: origin + 1.2001))
        panel.hostSpans.exitSpan(token, at: origin + 1.2007)
        stage(1_000, .runtime, .end, 2)
        stage(1_000, .text, .begin, 2)
        stage(5_200, .text, .end, 2)
        stage(5_200, .paint, .begin, 2)
        stage(7_000, .paint, .end, 2)
        stage(7_000, .redraw, .end, 2)
        observer.observeEncoded(at: origin + 1.207, seq: 2, outcome: .drawn, updateMs: 5.2, encodeMs: 1.8)
        feed.pushSample(panelMemory(origin + 1.5, 128, 64))
        feed.recordRestReclaim(at: origin + 2, beforeRss: 134_217_728, afterRss: 125_829_120)
        let now = origin + 2.05
        _ = panel.pollWithClock(feed, now: now, clock: 2.05, appChanged: true)
        let view = try #require(panel.windowSnapshot(at: now))
        #expect(view.origin == origin && view.config.minimumSamples == 2)
        #expect(view.snapshot.recentBreaches.count == 1)
        let breach = try #require(view.snapshot.recentBreaches.first)
        #expect(breach.seq == 2)
        #expect(abs(view.atMs(breach.at) - 1_207) < 1e-3)
        let stages = try #require(breach.stages)
        #expect(stages.get(.runtime) == .microseconds(1_000))
        #expect(stages.get(.text) == .microseconds(4_200))
        #expect(stages.get(.paint) == .microseconds(1_800))
        #expect(stages.largestNonPacingStage == .text)
        #expect(view.recentHostSpans.count == 1)
        #expect(view.recentHostSpans.first?.name == "host.sync")
        #expect(view.recentHostSpans.first?.durationUs == 600)
        let count = panel.withWindowSnapshot(at: now) { snapshot, at in
            #expect(at == origin)
            panel.draw(at: now, 3, 15)
            return snapshot.frames.count
        }
        #expect(count == 2)
        #expect(panel.liveRingBars.count == 2)
        let projected = try #require(panel.snapshot)
        #expect(projected.window.frames.isEmpty && projected.window.frameCount == 2)
        let worst = try #require(projected.window.worst)
        #expect(abs(worst.point.atMs - 1_207) < 1e-3)
        #expect(abs(projected.process.samples[0].atMs - 1_500) < 1e-3)
        #expect(abs((projected.process.lastRestReclaimAtMs ?? -1) - 2_000) < 1e-3)
        panel.control(.freeze, at: now, feed: feed)
        let frozen = try #require(panel.snapshot)
        try #require(frozen.window.frames.count == 2)
        #expect(frozen.window.capture == .frozen && frozen.window.frameCount == 2)
        #expect(abs(frozen.window.frames[0].atMs - 502) < 1e-3)
        #expect(abs(frozen.window.frames[1].atMs - 1_207) < 1e-3)
        _ = panel.pollWithClock(feed, now: now, clock: 2.05, appChanged: true)
        #expect(panel.snapshot?.window.frames.count == 2)
        panel.installSeeded(.init())
        #expect(panel.isSeeded && !panel.gate.enabled && feed.activeLeases == 0)
        #expect(panel.windowSnapshot(at: now) == nil)
        #expect(panel.withWindowSnapshot(at: now) { _, _ in true } == nil)
        #expect(panel.lastHostAttribution == nil && panel.recentHostSpans.isEmpty)
    }
}

import Testing
import Rune
import class RunePerf.ProcessCountingAllocator
@testable import RunePerfMonitor

extension WindowMonitor {
    func stage(_ us: Double, _ stage: FrameStage, _ boundary: StageBoundary, _ seq: UInt64?) {
        observe(.stage(.init(at: us / 1_000_000, stage: stage, boundary: boundary, seq: seq)))
    }

    func draw(_ us: Double, _ seq: UInt64, _ update: Double?, _ encode: Double?) {
        observeEncoded(at: us / 1_000_000, seq: seq, outcome: .drawn, updateMs: update, encodeMs: encode)
    }
}

@Suite("Window monitor")
struct WindowMonitorTests {
    @Test func exclusiveStagesUnwindNestedChildrenAndSeparatePacing() throws {
        let counter = ProcessCountingAllocator()
        counter.recordAlloc(size: 0)
        let monitor = try WindowMonitor(.init(), counter: counter)
        monitor.setVisible(true)
        monitor.stage(0, .textWarm, .begin, nil)
        monitor.stage(500, .textWarm, .end, nil)
        let events: [(Double, FrameStage, StageBoundary)] = [
            (0, .redraw, .begin), (200, .runtime, .begin), (300, .commit, .begin),
            (400, .view, .begin), (800, .view, .end), (900, .layout, .begin),
            (1000, .text, .begin), (1100, .systemFontFallback, .begin),
            (1400, .systemFontFallback, .end), (1500, .text, .begin), (1700, .text, .end),
            (1800, .text, .end), (2300, .layout, .end), (2500, .commit, .end),
            (2600, .paint, .begin), (3100, .paint, .end), (3200, .runtime, .end),
            (3300, .encode, .begin), (4300, .encode, .end), (4500, .present, .begin),
            (5500, .present, .end), (6000, .redraw, .end),
        ]
        for (us, stage, boundary) in events {
            monitor.stage(us, stage, boundary, 0)
            if us == 300 { counter.recordAlloc(size: 80) }
        }
        monitor.observe(.encoded(FrameEncoded(
            outcome: .drawn, updateMs: 3, encodeMs: 2, at: 0.006, seq: 0, inputToFrame: .milliseconds(8),
            cacheCounts: .init(memoHits: 99, memoMisses: 1, paintHits: 95, paintMisses: 5)
        )))
        monitor.recordCache(0, counts: .init(hits: 990, misses: 10))
        let snapshot = monitor.snapshot(at: 0.006)
        #expect(snapshot.eligibleStageFrames == 1)
        let sample = try #require(snapshot.frames.first)
        #expect(sample.work == .milliseconds(5))
        #expect(sample.inputToFrame == .milliseconds(8))
        #expect(sample.uiAlloc == ThreadTraffic(requests: 1, bytes: 80))
        let times = try #require(sample.stages)
        for (stage, us) in [(FrameStage.redraw, 1_000), (.runtime, 300), (.commit, 400), (.view, 400),
                            (.layout, 600), (.text, 500), (.systemFontFallback, 300), (.paint, 500),
                            (.encode, 1_000), (.present, 1_000)] {
            #expect(times.get(stage) == .microseconds(us))
        }
        #expect(times.pacingCalls == .milliseconds(1))
        #expect(times.largestNonPacingStage == .encode)
        #expect(times.largest(in: .text) == .text && times.group(.text) == .microseconds(800))
        #expect(times.group(.pacing) == .milliseconds(1))
        #expect(times.totalExclusiveNanos == 6_000_000 && times.workExclusiveNanos == 5_000_000)
        #expect(snapshot.dominantBreachStage == .encode && snapshot.meanStages == times)
        #expect(snapshot.cacheSummary.memo.hitRate == 0.99 && snapshot.cacheSummary.paint.hitRate == 0.95)
        #expect(snapshot.appCache(0).hitRate == 0.99 && snapshot.appCache(1).hitRate == nil)
    }

    @Test func invalidSequencesDropOnlyStagesAndRecoverOnNextRedraw() throws {
        let monitor = try WindowMonitor()
        monitor.setVisible(true)
        monitor.stage(0, .redraw, .begin, 0)
        monitor.stage(100, .runtime, .begin, 0)
        monitor.stage(200, .paint, .end, 0)
        monitor.stage(300, .redraw, .end, 0)
        monitor.draw(300, 0, 1, 1)
        monitor.stage(1_000, .redraw, .begin, 1)
        monitor.observe(.interrupted)
        monitor.stage(1_500, .redraw, .end, 1)
        monitor.draw(1_500, 1, 1.5, 0.5)
        monitor.stage(2_000, .redraw, .begin, 2)
        monitor.stage(1_900, .runtime, .begin, 2)
        monitor.draw(2_500, 2, 1, 0.5)
        monitor.stage(3_000, .redraw, .begin, 3)
        for i in 1...65 { monitor.stage(3_000 + Double(i), .text, .begin, 3) }
        monitor.draw(3_500, 3, 1, 0.5)
        monitor.stage(4_000, .redraw, .begin, 4)
        monitor.stage(4_100, .runtime, .begin, 4)
        monitor.stage(5_000, .redraw, .begin, 4)
        monitor.stage(5_100, .paint, .begin, 4)
        monitor.stage(5_600, .paint, .end, 4)
        monitor.stage(5_800, .redraw, .end, 4)
        monitor.draw(5_800, 4, 2, 1)
        let snapshot = monitor.snapshot(at: 0.006)
        #expect(snapshot.frames.count == 5 && snapshot.latency.count == 5)
        #expect(snapshot.eligibleStageFrames == 1)
        #expect(snapshot.frames.prefix(4).allSatisfy { $0.stages == nil })
        #expect(snapshot.frames.last?.stages?.get(.paint) == .microseconds(500))
    }

    @Test func armedGateFreezesBreachAndPeakSurvivesPlotEviction() throws {
        let monitor = try WindowMonitor(.init(minimumSamples: 5, peakHold: .seconds(1)))
        #expect(!monitor.gate.enabled)
        monitor.setVisible(true)
        #expect(monitor.gate.enabled)
        monitor.control(.arm, at: 0)
        #expect(monitor.snapshot(at: 0).capture == .armedTrigger)
        monitor.draw(0, 0, 1, 1)
        monitor.draw(200_000, 1, 1.5, 1)
        monitor.draw(600_000, 2, 4, 2.5)
        #expect(!monitor.gate.enabled)
        monitor.draw(700_000, 3, 20, 10)
        let pinned = monitor.snapshot(at: 10)
        #expect(pinned.capture == .frozen && pinned.frames.count == 3)
        #expect(pinned.heldPeak?.seq == 2 && pinned.recentBreaches.count == 1)
        #expect(pinned.activity == .active(drawnHz: 5))
        monitor.control(.resume, at: 10)
        monitor.draw(11_000_000, 4, 1, 0.5)
        monitor.control(.freeze, at: 16)
        #expect(monitor.snapshot(at: 26).activity == .idle)
        #expect(monitor.snapshot(at: 26).heldPeak == nil)
        monitor.control(.resume, at: 17)
        monitor.draw(18_000_000, 10, 8, 2)
        for i in 1...200 { monitor.draw(18_000_000 + 2_000 * Double(i), 10 + UInt64(i), 0.5, 0.5) }
        let latest = monitor.snapshot(at: 18.5)
        #expect(latest.frames.count == 180)
        #expect(latest.heldPeak?.seq == 10)
        #expect(latest.worst?.work == .milliseconds(1))
        #expect(latest.verdict == .breach)
        for i in 201...400 { monitor.draw(18_000_000 + 2_000 * Double(i), 10 + UInt64(i), 0.5, 0.5) }
        #expect(monitor.snapshot(at: 18.9).verdict == .calm)
        #expect(monitor.latestFrame?.seq == 410)
        monitor.control(.clear, at: 19)
        let cleared = monitor.snapshot(at: 19)
        #expect(monitor.latestFrame == nil && cleared.frames.isEmpty && cleared.recentBreaches.isEmpty)
        #expect(cleared.heldPeak == nil && cleared.verdict == .warming(count: 0, target: 5))
        #expect(pinned.frames.last?.seq == 2)
    }

    @Test func invalidTimingsStayMissingAndCacheWritesHonorVisibility() throws {
        let monitor = try WindowMonitor()
        #expect(monitor.retainedBytes == MemoryLayout<LatencyHistogram>.size)
        monitor.recordCache(1, counts: .init(hits: 3))
        monitor.setVisible(true)
        let timings: [(Double?, Double?)] = [
            (.nan, 1), (1, .infinity), (-0.5, 1), (1, -0.1), (nil, 1), (1, nil),
            (.greatestFiniteMagnitude, .greatestFiniteMagnitude),
        ]
        for (i, timing) in timings.enumerated() {
            monitor.draw(Double(i) * 1_000, UInt64(i), timing.0, timing.1)
        }
        monitor.recordCache(1, counts: .init(hits: 1, misses: 1))
        monitor.recordCache(-1, counts: .init(hits: 1))
        monitor.recordCache(appCacheSlots, counts: .init(hits: 7))
        monitor.control(.freeze, at: 0.1)
        monitor.recordCache(1, counts: .init(hits: 42))
        let snap = monitor.snapshot(at: 0.2)
        #expect(snap.frames.count == timings.count && snap.latency.isEmpty)
        #expect(snap.frames.allSatisfy { $0.work == nil })
        #expect(snap.appCache(1).hitRate == 0.5)
        #expect(snap.appCache(-1).total == 0 && snap.appCache(appCacheSlots).total == 0)
    }

    @Test func rollingStatisticsSubtractExpiredSamplesWithoutOverflowOrWatermarkChanges() throws {
        let counter = ProcessCountingAllocator()
        counter.recordAlloc(size: 1)
        #expect(counter.takeAllocatedBytes() == nil)
        counter.recordAlloc(size: 512)
        let before = counter.threadAllocations()
        let monitor = try WindowMonitor(.init(), counter: counter)
        monitor.setVisible(true)
        let size = monitor.retainedBytes
        for i in 0..<1_250 {
            let start = Double(i * 4_000)
            let seq = UInt64(i)
            monitor.stage(start, .redraw, .begin, seq)
            monitor.stage(start + 100, .layout, .begin, seq)
            monitor.stage(start + 600, .layout, .end, seq)
            monitor.stage(start + 1_200, .redraw, .end, seq)
            monitor.observeEncoded(at: (start + 1_200) * 1e-6, seq: seq, outcome: .drawn, updateMs: 0.8,
                                   encodeMs: 0.4, inputToFrame: .microseconds(i),
                                   cache: .init(memoHits: 99, memoMisses: 1, paintHits: 90, paintMisses: 10))
            monitor.recordCache(0, counts: .init(hits: 10))
        }
        #expect(counter.threadAllocations() == before)
        #expect(counter.takeAllocatedBytes() == 512)
        #expect(monitor.retainedBytes == size)
        let snap = monitor.snapshot(at: 5)
        #expect(snap.cacheSummary.memo == CacheCounts(hits: 99_000, misses: 1_000))
        #expect(snap.cacheSummary.paint == CacheCounts(hits: 90_000, misses: 10_000))
        #expect(snap.appCache(0).hits == 12_500)
        #expect(snap.eligibleStageFrames == 1_000)
        #expect(snap.meanStages?.get(.layout) == .microseconds(500))
        #expect(monitor.exportSource(at: 5).inputToFrameP95 == .microseconds(1_199))
        var stats = StatsWindow()
        var stage = StageTimes()
        stage.addStage(.view, nanos: .max)
        for _ in 0...1_000 {
            stats.push(stages: stage, cache: nil, inputToFrame: nil, uiAllocBytes: .max, breached: true)
        }
        #expect(stats.meanAllocBytes == Double(UInt64.max))
        #expect(stats.meanStages?.get(.view) == .nanoseconds(UInt32.max))
        #expect(MemoryLayout<StageTimes>.size == 80)
        #expect(MemoryLayout<StatsWindow.Slot>.stride <= 112)
        stats.push(stages: stage, cache: nil, inputToFrame: .seconds(5), uiAllocBytes: .max, breached: false)
        #expect(stats.inputToFrameP95 == .nanoseconds(UInt32.max - 1))
    }
}

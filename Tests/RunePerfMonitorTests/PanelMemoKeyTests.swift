import Rune
import Testing
@testable import RunePerfMonitor

@Suite("Performance panel displayed values and passive shapes")
struct PanelMemoKeyTests {
    @Test func roundedVersionsPreserveAllDisplayedDistinctions() {
        func counts(_ hits: UInt64, _ misses: UInt64) -> PanelCacheKey {
            PanelCacheKey(.init(hits: hits, misses: misses))
        }
        #expect(counts(74, 26) == counts(740, 260))
        #expect(counts(94, 6) == counts(9400, 600))
        #expect(counts(0, 0) != counts(74, 26))
        #expect(counts(74, 26) != counts(75, 25))
        #expect(counts(7449, 2551) != counts(7451, 2549))
        #expect(counts(37, 13) != counts(0, 1))
        #expect(counts(1, 1) != counts(25, 25))
        func paint(_ ms: Double) -> QuantizedWaterfall {
            let payload = StageBreakdown(groupMs: [("paint", ms)])
            return QuantizedWaterfall(WaterfallData(payload, workMs: ms, budgetMs: 16.67))
        }
        #expect(paint(1.211) == paint(1.214))
        #expect(paint(1.214) != paint(1.216))
        #expect(paint(0.04) != paint(0.05))
        #expect(paint(0.001) != paint(0))
        #expect(stageNameToWaterfallIdx("input") == 0 && stageNameToWaterfallIdx("motion") == 0)

        func spans(_ us: UInt64, _ share: Float) -> [PerfSpanEntry] {
            quantizeTopSpans([.init("view.diff", durationUs: us, stage: "view", sharePct: share)])
        }
        #expect(spans(1211, 42.1) == spans(1214, 42.4))
        #expect(spans(1214, 42.4) != spans(1216, 42.4))
        #expect(spans(40, 0).first?.durationUs == 40)
        #expect(quantizeHundredthMs(0.04) == 4)
        #expect(quantizeHundredthMs(1.214) == 121 && quantizeHundredthMs(1.216) == 122)
        #expect(quantizeHalfPx(180.12) == quantizeHalfPx(180.24))
        #expect(quantizeHalfPx(180.24) != quantizeHalfPx(180.76))
        let gib: UInt64 = 1 << 30
        let samples: [UInt64] = [0, 1, 1023, 1024, 1535, 1536, 1_048_575, 1_048_576, 18_600_000,
                                 18_608_000, 18_800_000, gib - 1, gib, gib + 5_000_000, gib + 25_000_000, .max]
        for a in samples {
            for b in samples {
                let visible = formatBytesGauge(a) == formatBytesGauge(b)
                #expect((formatBytesGaugeKey(a) == formatBytesGaugeKey(b)) == visible)
            }
        }
        func gauges(_ bytes: UInt64) -> UInt64 { hashDisplayedGauges([.init("gpu.logical", bytes: bytes)]) }
        #expect(gauges(18_600_000) == gauges(18_608_000))
        #expect(gauges(18_600_000) != gauges(18_800_000))
        func reported(_ kib: UInt64) -> QuantizedPrimaryMemory {
            let shift = kib * 1024
            let point = MemoryPoint(atMs: Double(kib), residentBytes: (140 << 20) + shift,
                                    residentPeakBytes: (152 << 20) + shift,
                                    privateCommitBytes: (160 << 20) + shift,
                                    anonymousResidentBytes: (124 << 20) + shift,
                                    heapLiveBytes: (64 << 20) + Int64(shift / 2))
            return QuantizedPrimaryMemory(primaryMemory(point, isWindows: true))
        }
        #expect(reported(0) == reported(64) && reported(0) != reported(2048))
    }

    @Test func equalAbsoluteWidthsAfterResizeRequireFreshFractions() throws {
        let observer = PerfPanelState().observer
        let memory = observer.memoryShapes(.bottomFull), stages = observer.stageShapes(.bottomFull)
        memory.syncComposition(heap: 0.5, trimmed: false, width: 199.5, theme: .dark)
        let before = memory.revisions.1
        #expect(memory.heapFraction == 0.5)
        memory.syncComposition(heap: 0.4, trimmed: false, width: 249.5, theme: .dark)
        #expect(memory.heapFraction == 0.4 && memory.revisions.1 == before + 1)
        func sync(_ value: Double, width: Float) {
            let raw = WaterfallData(.init(groupMs: [("host", value)]), workMs: value, budgetMs: 10)
            let q = QuantizedWaterfall(raw)
            stages.sync(raw: raw, quantized: q, display: .init(display: q), trackWidth: width, theme: .dark)
        }
        sync(5.75, width: 200)
        let first = try #require(stages.segmentWidth(0))
        let old = stages.segmentRevisions[0], line = stages.hairlineRevision
        let fraction = stages.hairlineFraction
        sync(4.6, width: 250)
        let second = try #require(stages.segmentWidth(0))
        #expect(abs(first - 0.5) < 0.0001 && abs(second - 0.4) < 0.0001)
        #expect(stages.segmentRevisions[0] == old + 1)
        #expect(stages.hairlineFraction == fraction && stages.hairlineRevision == line + 1)
        #expect(observer.stageShapes(.rightFull).segmentRevisions[0] == 0)
        #expect(observer.memoryShapes(.rightFull).revisions.0 == 0)
        #expect(observer.memoryShapes(.rightFull).revisions.1 == 0)
    }

    @Test func subTenthStagesAndOlderSampleEditsSpliceIndependently() throws {
        func snapshot(_ early: UInt64) -> PanelSnapshot {
            var s = PanelSnapshot()
            s.window.latency.meanMs = 0.08
            s.window.meanStages = .init(groupMs: [("host", 0.04), ("view", 0.04)])
            s.process.status = .available
            s.process.samples = [
                .init(atMs: 0, residentBytes: early << 20, anonymousResidentBytes: early << 20, heapLiveBytes: 64 << 20),
                .init(atMs: 1000, residentBytes: 140 << 20, anonymousResidentBytes: 140 << 20, heapLiveBytes: 64 << 20),
            ]
            return s
        }
        let panel = PerfPanelState().withLayout(.bottomFull)
        defer { panel.close() }
        panel.installSeeded(snapshot(120))
        let rt = PerfLayoutHarness(panel: panel).build()
        let stages = panel.observer.stageShapes(.bottomFull), memory = panel.observer.memoryShapes(.bottomFull)
        let tip = try #require(rt.element(byKey: "bf-shdr-l")?.help)
        #expect(tip.contains("Runtime: 0.04 ms") && tip.contains("View: 0.04 ms"))
        #expect((stages.segmentWidth(0) ?? 0) > 0 && (stages.segmentWidth(1) ?? 0) > 0)
        #expect((stages.segmentStart(1) ?? 0) > (stages.segmentStart(0) ?? 0))
        let old = memory.revisions
        let memo = try #require(rt.element(byKey: "bf-memory")?.memo)
        panel.installSeeded(snapshot(160))
        rt.invalidate()
        rt.frame(at: 1 / 60)
        #expect(rt.element(byKey: "bf-memory")?.memo == memo)
        #expect(memory.revisions.0 == old.0 + 1 && memory.revisions.1 == old.1)
        #if DEBUG
        #expect(memory.columnBuilds == 1)
        #endif
        #expect(requiredStagesHeight(2) > requiredStagesHeight(1))
        #expect(requiredStagesHeight(1) > requiredStagesHeight(0))
        for key in ["bf-cm", "bf-cp", "bf-ca", "bf-mspark-tray", "bf-msplit"] {
            let tip = try #require(rt.element(byKey: key)?.help)
            #expect(tip.contains("\n") && tip.split(separator: "\n").allSatisfy { $0.unicodeScalars.count <= 72 })
        }
    }

    @Test func steadyOneHzPublishingSkipsColumnRebuildsAndPassiveGeometry() throws {
        let feed = PerfProcessFeed.manual().withOrigin(0)
        let panel = PerfPanelState().withOrigin(0).withLayout(.bottomFull)
        defer { panel.close() }
        for i in 0..<3 { #expect(feed.pushSample(panelMemory(Double(i), 140, 64))) }
        _ = panel.show(feed, now: 0, clock: 0)
        let observer = panel.observer
        func draw(_ start: Double, seq: UInt64, work: Double, hits: UInt32, misses: UInt32) {
            let at = start + work / 1_000
            // Only a complete redraw attempt contributes exclusive stage times.
            observer.observe(.stage(.init(at: start, stage: .redraw, boundary: .begin, seq: seq)))
            observer.observe(.stage(.init(at: start, stage: .paint, boundary: .begin, seq: seq)))
            observer.observe(.stage(.init(at: at, stage: .paint, boundary: .end, seq: seq)))
            observer.observe(.stage(.init(at: at, stage: .redraw, boundary: .end, seq: seq)))
            observer.observeEncoded(at: at, seq: seq, outcome: .drawn, updateMs: work * 0.7, encodeMs: work * 0.3,
                                    inputToFrame: .milliseconds(2),
                                    cache: .init(memoHits: hits, memoMisses: misses, paintHits: hits, paintMisses: misses))
        }
        func sample(_ at: Double, _ kib: UInt64) -> MemorySample {
            var point = panelMemory(at, 140, 64)
            point.usage.resident = (140 << 20) + kib * 1024
            point.usage.residentPeak = (152 << 20) + kib * 1024
            point.usage.anonymousResident = (124 << 20) + kib * 1024
            point.usage.privateCommit = (160 << 20) + kib * 1024
            point.heapLiveBytes = (64 << 20) + Int64(kib * 512)
            return point
        }
        draw(0.2, seq: 1, work: 3.011, hits: 74, misses: 26)
        panel.recordCache(0, counts: .init(hits: 90, misses: 10))
        #expect(panel.tick(feed, 0.4).changed)
        #expect(panel.snapshot?.process.slopeMbPerSec != nil)
        let first = PerfSpanEntry("view.diff", durationUs: 1211, stage: "view", sharePct: 40.1)
        let rt = PerfLayoutHarness(panel: panel, spans: [first]).build()
        let stages = observer.stageShapes(.bottomFull), memory = observer.memoryShapes(.bottomFull)
        let bars = stages.segmentRevisions, line = stages.hairlineRevision, graph = memory.revisions
        #expect((stages.segmentWidth(4) ?? 0) > 0)
        let m = try #require(rt.element(byKey: "bf-memory")?.memo)
        let s = try #require(rt.element(byKey: "bf-stages")?.memo)

        #expect(feed.pushSample(sample(3, 32)))
        draw(1.4, seq: 2, work: 3.014, hits: 148, misses: 52)
        panel.recordCache(0, counts: .init(hits: 180, misses: 20))
        #expect(panel.tick(feed, 3.1).changed)
        rt.state.spans = [.init("view.diff", durationUs: 1214, stage: "view", sharePct: 40.3)]
        rt.state.gauges = [.init("gpu.logical", bytes: 18_604_000)]
        rt.invalidate()
        rt.frame(at: 1 / 60)
        #expect(rt.element(byKey: "bf-stages")?.memo == s && rt.element(byKey: "bf-memory")?.memo == m)
        #if DEBUG
        #expect(stages.columnBuilds == 1 && memory.columnBuilds == 1)
        #endif
        #expect(stages.segmentRevisions == bars && stages.hairlineRevision == line)
        #expect(memory.revisions.0 == graph.0 && memory.revisions.1 == graph.1)

        rt.verifyMemos(.STRICT)
        #expect(feed.pushSample(sample(4, 16)))
        draw(2.6, seq: 3, work: 3.012, hits: 222, misses: 78)
        _ = panel.tick(feed, 4.1)
        rt.invalidate()
        rt.frame(at: 2 / 60)
        #expect(rt.staleMemoReuses().isEmpty)
        #expect(rt.element(byKey: "bf-stages")?.memo == s && rt.element(byKey: "bf-memory")?.memo == m)
        rt.verifyMemos(.OFF)
        #if DEBUG
        let stageBefore = stages.columnBuilds, memoryBefore = memory.columnBuilds
        #endif
        #expect(feed.pushSample(panelMemory(5.2, 184, 96)))
        draw(5.1, seq: 4, work: 9.4, hits: 95, misses: 5)
        _ = panel.tick(feed, 5.3)
        rt.invalidate()
        rt.frame(at: 3 / 60)
        #if DEBUG
        #expect(stages.columnBuilds == stageBefore + 1 && memory.columnBuilds == memoryBefore + 1)
        #endif
        #expect(stages.segmentRevisions[4] > bars[4])
        #expect(memory.revisions.0 > graph.0 && memory.revisions.1 > graph.1)
    }
}

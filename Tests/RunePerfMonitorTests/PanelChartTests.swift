import Testing
import Rune
@testable import RunePerfMonitor

func seededPanelData() -> PanelSnapshot {
    let points = [
        FramePoint(seq: 1, atMs: 10, workMs: 2.5, inputToFrameMs: 11, uiAllocBytes: 4_096, rollingP995: .init(lowerMs: 2)),
        FramePoint(seq: 2, atMs: 20, workMs: 9.2, uiAllocBytes: 30_000, rollingP995: .init(lowerMs: 9)),
    ]
    let peak = FrameDetail(point: points[1], stages: .init(groupMs: [("paint", 9.2)]))
    let latency = LatencyMetrics(count: 2, minimumSamples: 2, breaches: 1, verdict: .breach,
                                 p50: .init(lowerMs: 2.5, upperExclusiveMs: 2.55),
                                 p95: .init(lowerMs: 9, upperExclusiveMs: 9.5),
                                 p99: .init(lowerMs: 9, upperExclusiveMs: 9.5),
                                 p995: .init(lowerMs: 9, upperExclusiveMs: 9.5),
                                 meanMs: 5.85, maxMs: 9.2)
    var window = WindowMetrics(activity: .active(drawnHz: 42), latency: latency, ceilMs: 16,
                               meanAllocBytes: 17_048, inputToFrameP95Ms: 11, latestInputMs: 11,
                               dominantBreachStage: .paint, eligibleStageFrames: 2)
    window.meanStages = .init(groupMs: [("paint", 4.6), ("layout", 1.25)])
    window.worst = peak
    window.frames = points
    let feed = PerfProcessFeed.manual().withOrigin(0)
    feed.pushSample(panelMemory(0, 120, 60))
    feed.pushSample(panelMemory(1, 124, 62))
    feed.pushSample(panelMemory(2, 122, 61))
    feed.recordRestReclaim(at: 1.5, beforeRss: 124 << 20, afterRss: 120 << 20)
    return .init(window: window, process: feed.metrics)
}

@Suite("Performance panel chart geometry")
struct PanelChartTests {
    @MainActor @Test func allKindsAndThemesHandleEdgeSizesAndEmitDeterministicGeometry() {
        let snapshot = seededPanelData()
        var ring = LiveRing()
        for frame in snapshot.window.frames { ring.push(.init(point: frame)) }
        for theme in [PerfTheme.dark, .light] {
            for kind in PerfChartKind.allCases {
                for invalid in [Vec2(0, 0), Vec2(.nan, 40), Vec2(1, .infinity)] {
                    #expect(buildShape(kind, snapshot: snapshot, theme: theme, size: invalid, scale: 2).ops.isEmpty)
                }
                let size = Vec2(240, 80)
                let shape = buildShape(kind, snapshot: snapshot, theme: theme, size: size, scale: 2)
                #expect(!shape.ops.isEmpty)
                if kind.isLiveBar {
                    let live = buildLiveShape(kind, ring: ring, budgetMs: 5, fallbackCeil: 16,
                                              theme: theme, size: size, scale: 2)
                    #expect(live.fixedArity)
                    let rendered = chartInstances(live, size: size, scale: 2).filter { !hiddenChartSlot($0) }
                    #expect(rendered == chartInstances(shape, size: size, scale: 2))
                }
            }
        }
    }

    @Test func framePlotSplitsMissingPercentileRunsAndMarksClippedSpikes() {
        var ring = LiveRing()
        for value: Float in [2, 2, 2, -1, 1, -1, 3, 4] {
            ring.push(.init(workMs: value == 4 ? 30 : 1, p995Ms: value))
        }
        let theme = PerfTheme.dark
        let chart = buildLiveShape(.histogram, ring: ring, budgetMs: 5, fallbackCeil: 8, theme: theme,
                                   size: Vec2(240, 42), scale: 2)
        let runs = chart.ops.compactMap { op -> [Vec2]? in
            if case .segment(let a, let b, _, .round, let color) = op,
               color == opaqueOver(theme.p995, theme.surface1) { return [a, b] }
            return nil
        }
        #expect(runs.map(\.count) == [2, 2])
        #expect(runs.first?.first?.y == runs.first?.last?.y)
        let clipped = chart.ops.contains { op in
            if case .rect(let rect, _, let color) = op { return rect[1] == 0 && rect[3] == 2 && color == theme.vermilion }
            return false
        }
        #expect(clipped)
    }

    @Test func stageRingAvoidsDoubleCountingPacingAndPreservesResiduals() {
        let times = StageBreakdown(groupMs: [("host", 1), ("paint", 2), ("pacing", 2), ("other", 0.5)])
        let under = extractStageSlices(times, refWorkMs: 4)
        #expect(under.total == 4)
        #expect(under.slices.map(\.key) == ["paint", "host", "other", "unattributed"])
        let fit = extractStageSlices(times, refWorkMs: 5.5)
        #expect(fit.total == 5.5)
        #expect(fit.slices.map(\.key) == ["paint", "pacing", "host", "other"])
        let missing = extractStageSlices(times, refWorkMs: .nan)
        #expect(missing.total == 3.5)
        let snapshot = seededPanelData()
        let summary = tapeStageSummary(snapshot.window)
        #expect(summary.highlight && summary.label == "Paint 79%")
        let ring = buildShape(.stageRing, snapshot: snapshot, theme: .dark, size: Vec2(80, 80), scale: 1,
                              opts: .init(stageMode: .spike, culpritKey: "paint"))
        #expect(ring.ops.count == 1)
        guard case let .tris(points, colors) = ring.ops.first else {
            Issue.record("Missing triangle ring")
            return
        }
        #expect(points.count == 144 * 6 && colors == [PerfTheme.dark.vermilion])
        #expect(points.first == points.last)
    }

    @Test func memoryTraceDistinguishesWindowsWorkingSetFromRssAndSkipsEmptyHistory() {
        var snapshot = seededPanelData()
        let theme = PerfTheme.light
        func build(mini: Bool, windows: Bool) -> Shape {
            buildMemorySpark(snapshot, theme: theme, size: Vec2(168, 72), scale: 1.5, mini: mini, isWindows: windows)
        }
        func contains(_ color: Color, in shape: Shape) -> Bool {
            shape.ops.contains {
                switch $0 {
                case .rect(_, _, let c), .stroke(_, _, _, _, let c): c == color
                default: false
                }
            }
        }
        let rss = build(mini: false, windows: false)
        #expect(contains(theme.memHeap, in: rss))
        #expect(contains(theme.memPeak, in: rss))
        #expect(contains(theme.memRest, in: rss))
        #expect(!contains(theme.memPeak, in: build(mini: false, windows: true)))
        let mini = build(mini: true, windows: false)
        #expect(!contains(theme.memHeap, in: mini))
        #expect(!contains(theme.memPeak, in: mini))
        #expect(!contains(theme.memRest, in: mini))
        snapshot.process.samples.removeLast(2)
        #expect(build(mini: true, windows: false).ops.isEmpty)
    }

    @Test func livePaceThrottles165HzAndFlushesImmediatelyOnRiseOrPublication() {
        let feed = PerfProcessFeed.manual().withOrigin(0)
        let panel = PerfPanelState().withOrigin(0).withLayout(.bottomFull)
        _ = panel.show(feed, now: 0, clock: 0)
        let observer = panel.observer
        for i in 0..<18 {
            observer.observeEncoded(at: Double(i) * 0.006, seq: UInt64(i + 1), outcome: .drawn,
                                    updateMs: 2, encodeMs: 0.5)
        }
        #expect(panel.liveRingBars.count == 18)
        #expect(observer.drawnGen == 3)
        panel.draw(at: 0.104, 19, 26)
        #expect(panel.ceilMs > 8)
        #expect(observer.drawnGen == 4)
        panel.draw(at: 0.11, 20, 2.5)
        #expect(observer.drawnGen == 4)
        #expect(panel.tick(feed, 0.4).changed)
        #expect(observer.drawnGen == 5)
        panel.control(.clear, at: 0.41, feed: feed)
        #expect(observer.drawnGen == 6)
    }

    @Test func livePaceFlushesOverBudgetDrawsBelowTheCeiling() {
        let feed = PerfProcessFeed.manual().withOrigin(0)
        let panel = PerfPanelState().withOrigin(0).withLayout(.bottomFull)
        _ = panel.show(feed, now: 0, clock: 0)
        let observer = panel.observer
        let start = observer.drawnGen
        for i in 0..<18 {
            observer.observeEncoded(at: Double(i) * 0.004, seq: UInt64(i + 1), outcome: .drawn,
                                    updateMs: 2, encodeMs: 0.5)
        }
        #expect(panel.liveRingBars.count == 18)
        #expect(observer.drawnGen == start + 2)
        panel.draw(at: 0.069, 19, 26)
        let ceiling = panel.ceilMs
        #expect(ceiling > 19 && observer.drawnGen == start + 3)
        let generation = observer.rawGen
        observer.ignoreUnpromptedDraw = true
        panel.draw(at: 0.070, 20, 19)
        #expect(panel.ceilMs == ceiling && observer.drawnGen == start + 4)
        #expect(observer.rawGen == generation + 1)
        observer.ignoreUnpromptedDraw = true
        panel.draw(at: 0.071, 21, 2.5)
        #expect(panel.liveRingBars.count == 20 && observer.rawGen == generation + 1)
        panel.draw(at: 0.072, 22, 2.5)
        #expect(panel.liveRingBars.count == 21 && observer.drawnGen == start + 4)
        #expect(panel.tick(feed, 0.4).changed)
        #expect(observer.drawnGen == start + 5)
        panel.control(.clear, at: 0.41, feed: feed)
        #expect(observer.drawnGen == start + 6)
        panel.close()
    }
}

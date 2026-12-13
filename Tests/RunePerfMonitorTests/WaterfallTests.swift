import Testing
import Rune
@testable import RunePerfMonitor

@Suite("Display pace and stage attribution")
struct WaterfallTests {
    @Test func culpritSelectionRespectsTiesAndNoiseThresholds() {
        func indices(_ stages: [Double], extra: Double = 0, budget: Double = 5) -> [Int] {
            let mask = waterfallCulpritMask(stages, unattrMs: extra, budgetMs: budget)
            return mask.indices.filter { mask[$0] }
        }
        #expect(indices([0.2, 0.3, 0.1, 0.1, 0.2, 0.1]).isEmpty)
        #expect(indices([0.2, 4.5, 0.14, 0.16, 1.1, 0.9]) == [1])
        #expect(indices([0.3, 0.05, 0.02, 0.03, 3.5, 3.4]) == [4, 5])
        #expect(indices([0, 5, 0, 5, 5, 2]) == [1, 3, 4])
        #expect(indices([0.2, 0.3, 0.1, 0.1, 0.2, 0.1], extra: 7) == [6])
        #expect(indices([0.2, 0.3, 0.1, 0.1, 0.2, 0.1], extra: 0.04).isEmpty)
        #expect(indices([5], budget: 5 - 5e-7).isEmpty)
        #expect(indices([0, 3.5, 0, 0, 3.5 * 0.85 - 5e-7], budget: 5) == [1, 4])
        #expect(indices([], extra: 0.05 - 1e-16, budget: 0.02) == [6])
        var window = WindowMetrics()
        window.latency.meanMs = 100
        window.meanStages = .init(groupMs: [("view", 100)])
        let extreme = resolveWaterfall(window, mode: .avg, budgetMs: 5)
        #expect(extreme.budgetLineFrac < 0.06)
        #expect(abs(extreme.budgetLabelFrac - 0.08) < 1e-5)
        let size = Vec2(100, 6.5)
        #expect(buildWaterfallSegmentShape(size, left: .nan, width: 0.5, fill: .white).ops.isEmpty)
        #expect(buildWaterfallHatchShape(size, left: 0.1, width: .nan, bg: .black, stroke: .white).ops.isEmpty)
        #expect(buildBudgetHairlineShape(size, scale: 1, budgetFrac: .nan, color: .white).ops.isEmpty)
    }

    @Test func hatchSegmentsStayInsideTheRoundedTrackWithoutAnExtraClip() {
        var seen = 0
        for size in [Vec2(0.75, 3), Vec2(4.5, 4.5), Vec2(6.5, 22), Vec2(45, 6.5), Vec2(97, 11)] {
            for r: Float in [0, 1, 2, 3, 100, .nan] {
                var shape = Shape()
                pushHatchRect(&shape, x: 2, y: 3, w: size.x, h: size.y, radius: r, bg: .black, stroke: .white, step: 2)
                let radius = r.isFinite ? min(r, 0.5 * min(size.x, size.y)) : 0
                guard case .rect(_, let radii, _) = shape.ops.first else {
                    Issue.record("Missing rounded hatch background")
                    return
                }
                #expect(radii.allSatisfy { $0 == radius })
                for op in shape.ops.dropFirst() {
                    guard case .segment(let a, let b, let width, let cap, _) = op else {
                        Issue.record("Expected a clipped diagonal")
                        return
                    }
                    seen += 1
                    #expect(cap == .butt && width == 0.9)
                    let inset = width * 0.5
                    let corner = max(0, radius - inset)
                    for point in [a, b] {
                        let x = point.x - 2, y = point.y - 3
                        let dx = max(0, inset + corner - min(x, size.x - x))
                        let dy = max(0, inset + corner - min(y, size.y - y))
                        #expect(dx * dx + dy * dy <= corner * corner + 0.0001)
                    }
                }
            }
        }
        #expect(seen > 100)
    }

    @Test func shortCompositionBarsStayWithinTheirBounds() {
        for width: Float in [2, 3, 5, 6, 12, 220] {
            for fraction: Float in [0, 0.03, 0.45, 0.98, 1] {
                let shape = compositionBar(Vec2(width, 6), shape: Shape(), heapFraction: fraction,
                                           trimmed: false, theme: .dark)
                for op in shape.ops {
                    if case .rect(let rect, _, _) = op {
                        #expect(rect[0] >= 0 && rect[0] + rect[2] <= width)
                    }
                }
            }
        }
    }

    @Test func paceUsesDisplayRatherThanSampleFrequency() {
        let cases: [(Double, Double, Double, UInt32, PaceTier)] = [
            (165, 2.1, 2.15, 165, .calm), (165, 7, 7.05, 142, .slipping), (165, 17, 17.05, 58, .lagging),
            (60, 15, 16, 60, .calm), (60, 20, 20, 50, .slipping), (60, 30, 30, 33, .lagging),
        ]
        for (hz, low, high, speed, tier) in cases {
            let pace = computeDisplayPace(displayHz: hz, count: 240, p95: .init(lowerMs: low, upperExclusiveMs: high))
            #expect(pace.targetHz == UInt32(hz))
            #expect(pace.paceHz == speed)
            #expect(pace.tier == tier)
            #expect(pace.primary == (tier == .calm ? "\(speed) Hz" : "\(speed)/\(UInt32(hz)) Hz"))
            #expect(pace.tooltip(.active(drawnHz: 30), breaches: 0, capture: .live).contains("30 draws/s"))
            #expect(pace.tooltip(.rest, breaches: 0, capture: .live).contains("Rest"))
            #expect(pace.tooltip(.phantomWake(unchangedHz: 12), breaches: 2, capture: .frozen).contains("Phantom wake"))
        }
        for hz in [nil, Double.nan, -12] { #expect(resolveTargetRefresh(hz).targetHz == 60) }
        let empty = computeDisplayPace(displayHz: 165, count: 0, p95: .init(lowerMs: 25))
        #expect(empty.paceHz == 165 && empty.tier == .calm)
        var sample = seededPanelData()
        sample.window.frames = [FramePoint(seq: 1, atMs: 0, workMs: 10)]
        sample.window.latency.budgetMs = 5
        let theme = PerfTheme.dark
        let shape = buildShapeWithBudget(.histogram, snapshot: sample, theme: theme, size: Vec2(140, 32),
                                         scale: 1, opts: .init(), budgetOverride: 1000 / 60)
        for op in shape.ops {
            if case .rect(_, _, let color) = op { #expect(color != theme.vermilion) }
            if case .rectGradient(_, _, let gradient) = op {
                #expect(gradient.stops.allSatisfy { $0.color != theme.vermilion })
            }
        }
    }

    private func draw(_ panel: PerfPanelState, seq: UInt64, start: Double, work: Double,
                      span: Int?, stage: FrameStage = .view, system: String? = nil) {
        let end = start + work / 1000
        let observer = panel.observer
        observer.observe(.stage(.init(at: start, stage: .redraw, boundary: .begin, seq: seq)))
        observer.observe(.stage(.init(at: start, stage: stage, boundary: .begin, seq: seq)))
        if let span {
            let duration = min(4.2, work * 0.5)
            panel.hostSpans.recordHostSpan(HostSpanId(span)!, start: start + 0.0001, end: start + 0.0001 + duration / 1000) {
                if let system { panel.hostSpans.recordSystemSample(system, duration: .microseconds(3100)) }
            }
        }
        observer.observe(.stage(.init(at: end, stage: stage, boundary: .end, seq: seq)))
        observer.observe(.stage(.init(at: end, stage: .redraw, boundary: .end, seq: seq)))
        observer.observeEncoded(at: end, seq: seq, outcome: .drawn, updateMs: work, encodeMs: 0)
    }

    @Test func unchangedAttemptsPreserveLastDrawnAndSpikeSystem() throws {
        let panel = PerfPanelState().withOrigin(0).withHostSpanTable(try .init(["timeline.markdown", "poll.panels_native"]))
        let feed = PerfProcessFeed.manual().withOrigin(0)
        _ = panel.show(feed, now: 0, clock: 0)
        defer { panel.close() }
        draw(panel, seq: 1, start: 0.1, work: 12, span: 0, system: "sys.md_parse")
        for i in 0..<5 {
            panel.observer.observeEncoded(at: 0.13 + Double(i) * 0.01, seq: UInt64(i + 2),
                                          outcome: .unchanged, updateMs: nil, encodeMs: nil)
        }
        #expect(panel.recentHostSpans.first?.name == "timeline.markdown")
        draw(panel, seq: 7, start: 0.2, work: 1.6, span: 1, stage: .runtime)
        panel.tick(feed, 0.5)
        let snapshot = try #require(panel.publishedHostSpans)
        #expect(snapshot.avgSpans.first?.name == "poll.panels_native")
        #expect(snapshot.spikeSpans.first?.name == "timeline.markdown")
        #expect(snapshot.spikeTopSystem?.name == "sys.md_parse")
        let tooltip = formatHostSpansTooltip(snapshot.spikeSpans, topSystem: snapshot.spikeTopSystem)
        #expect(tooltip.contains("timeline.markdown") && tooltip.contains("sys.md_parse"))
        #expect(formatTopSpanLabel("timeline.markdown", index: 0, topSystem: snapshot.spikeTopSystem) ==
            "timeline.markdown › sys.md_parse")
    }

    @Test func ringEvictsOnlyWinningSpanAndNeverSubstitutesTheRecentFrame() throws {
        let panel = try PerfPanelState(.init(peakHold: .milliseconds(50))).withOrigin(0)
            .withHostSpanTable(.init(["span.worst", "span.runner_up", "span.recent"]))
        let feed = PerfProcessFeed.manual().withOrigin(0)
        _ = panel.show(feed, now: 0, clock: 0)
        defer { panel.close() }
        draw(panel, seq: 1, start: 0.01, work: 20, span: 0)
        draw(panel, seq: 2, start: 0.02, work: 14, span: 1)
        for i in 0..<179 {
            draw(panel, seq: UInt64(3 + i), start: 0.03 + Double(i) * 0.002, work: 1.5, span: 2)
        }
        panel.tick(feed, 0.5)
        let first = try #require(panel.publishedHostSpans)
        #expect(first.spikeSpans.first?.name == "span.runner_up")
        #expect(first.avgSpans.first?.name == "span.recent")
        draw(panel, seq: 200, start: 1.5, work: 30, span: nil)
        panel.tick(feed, 1.7)
        let latest = try #require(panel.publishedHostSpans)
        #expect(latest.spikeSpans.isEmpty)
        #expect(latest.spikeTopSystem == nil)
    }
}

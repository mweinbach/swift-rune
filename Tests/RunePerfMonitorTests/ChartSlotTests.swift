import Testing
import Rune
@testable import RunePerfMonitor

@MainActor
func chartInstances(_ shape: Shape, size: Vec2, scale: Float) -> [RenderInstance] {
    let runtime = Runtime(state: (), viewport: size, pixelScale: scale) { _, _ in
        el().size(size.x, size.y).shape(shape)
    }
    return runtime.renderFrame(at: 0).instances
}

func hiddenChartSlot(_ op: RenderInstance) -> Bool {
    op.rect.z == 0 && op.rect.w == 0 && op.fill.w == 0
}

private func chartRing(_ mode: Int) -> LiveRing {
    var ring = LiveRing()
    switch mode {
    case 0: break
    case 1: ring.push(.init(workMs: 2, p995Ms: -1, allocBytes: nil))
    case 2:
        for index in 0..<25 {
            let time: Float = [0, 2.4, 5, 6.8, 19.5][index % 5]
            let q: Float = index % 7 == 0 ? -1 : index <= 6 ? 5.5 : 4.2 + Float(index % 4)
            let bytes: UInt64? = index % 3 == 0 ? 0 : index % 3 == 1 ? nil : UInt64(index + 1) * 1024
            ring.push(.init(workMs: time, p995Ms: q, allocBytes: bytes))
        }
    case 3:
        for _ in 0..<plotCapacity { ring.push(.init(workMs: 1.8, p995Ms: -1, allocBytes: 0)) }
    default:
        for index in 0..<plotCapacity {
            ring.push(.init(workMs: 22 + Float(index % 7), p995Ms: 14 + Float(index % 5),
                            allocBytes: UInt64(index % 11 + 1) * 2048))
        }
    }
    return ring
}

private final class ChartFeed {
    let revision = ShapeRevision()
    var ring = chartRing(0)
}

@Suite("Live performance chart instance reuse")
struct ChartSlotTests {
    @Test func emptyMixedAndSaturatedChartsHaveTheSameOperationCount() {
        let cases: [(PerfChartKind, Vec2, Float)] = [
            (.histogram, Vec2(240, 80), 1), (.histogram, Vec2(240, 80), 1.5),
            (.histogram, Vec2(120, 48), 2), (.alloc, Vec2(240, 20), 1), (.alloc, Vec2(240, 20), 1.5),
            (.tapeH, Vec2(160, 24), 1), (.tapeH, Vec2(160, 24), 2),
            (.tapeV, Vec2(28, 180), 1), (.tapeV, Vec2(28, 180), 1.5),
        ]
        for theme in [PerfTheme.dark, .light] {
            for (kind, size, scale) in cases {
                let span = kind == .tapeV ? size.y : size.x
                let n = min(plotCapacity, PixelGrid(spanPt: span, scale: scale).visible)
                let count: Int
                switch kind {
                case .histogram: count = 4 * n + budgetDashCount(size.x, px: 1 / scale)
                case .alloc: count = n
                default: count = 3 * n + 2
                }
                var recycled = Shape()
                for mode in 0..<5 {
                    recycled.clear()
                    recycled = buildLiveShape(kind, ring: chartRing(mode), budgetMs: 5,
                                              fallbackCeil: 16, theme: theme, size: size,
                                              scale: scale, shape: recycled)
                    #expect(recycled.ops.count == count)
                    #expect(recycled.fixedArity)
                }
            }
        }
    }

    @MainActor @Test func actualRenderSlotsStayStableAcrossVersionedUpdates() {
        let cases: [(PerfChartKind, Vec2, Float)] = [
            (.histogram, Vec2(240, 80), 1), (.alloc, Vec2(240, 20), 1.5),
            (.tapeH, Vec2(180, 24), 1), (.tapeV, Vec2(28, 180), 1),
        ]
        let mixed = chartRing(2)
        var snap = seededPanelData()
        snap.window.frames = mixed.enumerated().map { i, bar in
            FramePoint(seq: UInt64(i + 1), atMs: Double(i) * 16, workMs: Double(bar.workMs),
                       uiAllocBytes: bar.allocBytes, rollingP995: bar.p995MsOpt.map { .init(lowerMs: Double($0)) })
        }
        for (kind, size, scale) in cases {
            let feed = ChartFeed()
            let runtime = Runtime(state: (), viewport: size, pixelScale: scale) { _, _ in
                el().size(size.x, size.y).clipRounded(4).child(
                    el().key("chart").size(size.x, size.y).paintContainedSelf()
                        .shapeWithRev(feed.revision) { box, density, shape in
                            buildLiveShape(kind, ring: feed.ring, budgetMs: 5, fallbackCeil: 16,
                                           theme: .dark, size: box, scale: density, shape: shape)
                        })
            }
            let base = runtime.renderFrame(at: 0).instances
            #expect(!base.isEmpty)
            for mode in 1..<5 {
                feed.ring = chartRing(mode)
                feed.revision.bump()
                let rows = runtime.renderFrame(at: Double(mode) / 60).instances
                #expect(rows.count == base.count)
                #expect(rows != base || (kind == .alloc && mode != 2 && mode != 4))
                #expect(rows.filter(hiddenChartSlot).allSatisfy { $0.rect == .zero && $0.clip == .zero })
            }
            let live = buildLiveShape(kind, ring: mixed, budgetMs: 5, fallbackCeil: 16,
                                      theme: .dark, size: size, scale: 1)
            let frozen = buildShape(kind, snapshot: snap, theme: .dark, size: size, scale: 1)
            let visible = chartInstances(live, size: size, scale: 1).filter { !hiddenChartSlot($0) }
            let reference = chartInstances(frozen, size: size, scale: 1)
            #expect(visible == reference)
            if kind == .histogram {
                #expect(visible.contains { $0.params.y == KIND_SEGMENT })
            }
        }
    }

    @MainActor @Test func localOpacityDoesNotDropChartSlots() {
        let feed = ChartFeed()
        let size = Vec2(240, 20)
        var faded = PerfTheme.dark
        faded.chartAlloc.a = 0.0008
        let runtime = Runtime(state: (), viewport: size, pixelScale: 1) { _, _ in
            el().size(size.x, size.y).opacity(0.5).shapeWithRev(feed.revision) { box, scale, shape in
                buildLiveShape(.alloc, ring: feed.ring, budgetMs: 5, fallbackCeil: 16,
                               theme: faded, size: box, scale: scale, shape: shape)
            }
        }
        let empty = runtime.renderFrame(at: 0).instances
        feed.ring = chartRing(4)
        feed.revision.bump()
        let saturated = runtime.renderFrame(at: 1.0 / 60).instances
        #expect(!empty.isEmpty)
        #expect(saturated.count == empty.count)
    }
}

import Rune

public let stageDefs: [(key: String, label: String, ramp: Int)] = [
    ("host", "Runtime", 5), ("text", "Text", 4), ("layout", "Layout", 3),
    ("paint", "Paint", 2), ("view", "View", 1), ("encodeSubmit", "Encode", 0),
]

public enum PerfChartKind: Hashable, Sendable, CaseIterable {
    case histogram, alloc, tapeH, tapeV, stageRing, memorySpark, memorySparkMini

    public var isLiveBar: Bool {
        switch self {
        case .histogram, .alloc, .tapeH, .tapeV: true
        default: false
        }
    }

    public var accessibleLabel: String {
        switch self {
        case .histogram: "Frame time histogram"
        case .alloc: "UI allocations lane"
        case .tapeH, .tapeV: "Frame time tape"
        case .stageRing: "Stage attribution ring"
        case .memorySpark, .memorySparkMini: "Process memory sparkline"
        }
    }
}

public struct ChartOpts: Hashable, Sendable {
    public var stageMode: StageMode
    public var ceilMs: Float?
    public var strokeWidth: Float?
    public var culpritKey: String?

    public init(stageMode: StageMode = .avg, ceilMs: Float? = nil,
                strokeWidth: Float? = nil, culpritKey: String? = nil) {
        self.stageMode = stageMode
        self.ceilMs = ceilMs
        self.strokeWidth = strokeWidth
        self.culpritKey = culpritKey
    }
}

public struct StageSlice: Hashable, Sendable {
    public var key: String
    public var label: String
    public var ramp: Int
    public var ms: Double
    public init(key: String, label: String, ramp: Int, ms: Double) {
        self.key = key
        self.label = label
        self.ramp = ramp
        self.ms = ms
    }
}

public func computeFrameCeil(_ frames: [FramePoint], budgetMs: Float, latestP995: Float? = nil) -> Float {
    var maximum: Double = 0
    for pt in frames.suffix(plotCapacity) {
        if let ms = pt.workMs, ms.isFinite { maximum = max(maximum, ms) }
        if let ms = pt.rollingP995?.lowerMs, ms.isFinite { maximum = max(maximum, ms) }
    }
    if let latestP995, latestP995.isFinite { maximum = max(maximum, Double(latestP995)) }
    return ceilRungForMax(maximum, budgetMs: budgetMs)
}

func panelHairline(_ px: Float, _ limit: Float) -> Float {
    min(limit, max(px, 0.75))
}

private func chartScale(_ scale: Float) -> Float {
    scale.isFinite && scale > 0 ? max(0.25, scale) : 1
}

/// Append a live frame, tape or allocation chart to a reusable shape.
public func buildLiveShape(_ kind: PerfChartKind, ring: LiveRing, budgetMs: Float, fallbackCeil: Float,
                           theme: PerfTheme, size: Vec2, scale: Float, opts: ChartOpts = .init(),
                           shape: consuming Shape = .init()) -> Shape {
    guard kind.isLiveBar, size.x.isFinite, size.y.isFinite, size.x >= 1, size.y >= 1 else { return shape }
    let budget = sanitizeBudgetMs(budgetMs)
    let ceil: Float
    if let requested = opts.ceilMs, requested.isFinite && requested >= budget {
        ceil = requested
    } else if fallbackCeil.isFinite && fallbackCeil >= budget {
        ceil = max(fallbackCeil, baseCeilForBudget(budget))
    } else {
        ceil = baseCeilForBudget(budget)
    }
    let grid = PixelGrid(spanPt: kind == .tapeV ? size.y : size.x, scale: chartScale(scale))
    shape = shape.withFixedArity()
    let bars = ring.iterTail(grid.visible)
    let range = ChartRange(grid: grid, size: size, budget: budget, ceil: ceil, theme: theme)
    range.draw(kind, bars: bars, maxBytes: kind == .alloc ? ring.maxAllocBytes : 0, into: &shape)
    return shape
}

/// Build a chart from a published or seeded snapshot with no live observer.
public func buildShape(_ kind: PerfChartKind, snapshot: PanelSnapshot, theme: PerfTheme,
                       size: Vec2, scale: Float, opts: ChartOpts = .init()) -> Shape {
    buildShapeWithBudget(kind, snapshot: snapshot, theme: theme, size: size, scale: scale,
                         opts: opts, budgetOverride: nil)
}

func buildShapeWithBudget(_ kind: PerfChartKind, snapshot: PanelSnapshot, theme: PerfTheme,
                          size: Vec2, scale: Float, opts: ChartOpts, budgetOverride: Float?) -> Shape {
    guard size.x.isFinite, size.y.isFinite, size.x >= 1, size.y >= 1 else { return .init() }
    let scale = chartScale(scale)
    let w = snapshot.window
    switch kind {
    case .stageRing:
        return buildStageRing(w, theme: theme, size: size, opts: opts)
    case .memorySpark, .memorySparkMini:
        return buildMemorySpark(snapshot, theme: theme, size: size, scale: scale,
                                mini: kind == .memorySparkMini, isWindows: panelIsWindows)
    case .histogram, .alloc, .tapeH, .tapeV:
        let budget = sanitizeBudgetMs(budgetOverride ?? Float(w.latency.budgetMs))
        let grid = PixelGrid(spanPt: kind == .tapeV ? size.y : size.x, scale: scale)
        let retained = w.frames.suffix(plotCapacity)
        let ceil: Float
        if let c = opts.ceilMs ?? w.ceilMs, c.isFinite && c >= budget {
            ceil = c
        } else {
            ceil = max(budget, computeFrameCeil(w.frames, budgetMs: budget,
                                                latestP995: w.latency.p995.map { Float($0.lowerMs) }))
        }
        let maxBytes: UInt64 = kind == .alloc ? retained.reduce(0) { max($0, $1.uiAllocBytes ?? 0) } : 0
        let bars = retained.suffix(grid.visible).lazy.map(LiveBar.init(point:))
        var shape = Shape.withCapacity(bars.count + 4)
        ChartRange(grid: grid, size: size, budget: budget, ceil: ceil, theme: theme)
            .draw(kind, bars: bars, maxBytes: maxBytes, into: &shape)
        return shape
    }
}

private let straightCorners: [Float] = [0, 0, 0, 0]

extension Shape {
    mutating func panelRect(_ x: Float, _ y: Float, _ w: Float, _ h: Float,
                            _ color: Color, bottom: Color? = nil) {
        guard w > 0, h > 0, x.isFinite, y.isFinite, w.isFinite, h.isFinite else { return }
        if let bottom {
            appendOp(.rectGradient(rect: [x, y, w, h], radii: straightCorners, gradient: .vertical(color, bottom)))
        } else {
            appendOp(.rect(rect: [x, y, w, h], radii: straightCorners, color: color))
        }
    }

    mutating func panelStroke(_ points: [Vec2], width: Float, color: Color) {
        guard points.count >= 2, width > 0 else { return }
        appendOp(.stroke(points: points, closed: false, width: width, cap: .round, color: color))
    }
}

func budgetDashCount(_ width: Float, px: Float) -> Int {
    // A corrupt canvas size must not convert an unbounded Float to Int or
    // grow the shape without limit. 65,536 dashes cover 458,752 points.
    let count = (max(0, width - px * 0.125) / 7).rounded(.down)
    return 1 + Int(min(count, 65_535))
}

func opaqueOver(_ foreground: Color, _ background: Color) -> Color {
    let a = min(1, max(0, foreground.a))
    guard a > 0.0005 && a < 0.9995 else { return foreground }
    let b = 1 - a
    return Color(r: foreground.r * a + background.r * b,
                 g: foreground.g * a + background.g * b,
                 b: foreground.b * a + background.b * b, a: 1)
}

private extension Shape {
    mutating func chartRect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ color: Color,
                            bottom: Color? = nil, minimum: Float = 0) {
        if w > 0, h > 0, w >= minimum, h >= minimum,
           !fixedArity || color.a > 0.0005 || (bottom?.a ?? 0) > 0.0005 {
            panelRect(x, y, w, h, color, bottom: bottom)
        } else if fixedArity {
            appendOp(.hidden)
        }
    }

    mutating func reserveChartSlots(_ count: Int) {
        if fixedArity && count > 0 {
            for _ in 0..<count { appendOp(.hidden) }
        }
    }
}

private struct ChartRange {
    let grid: PixelGrid
    let size: Vec2
    let budget: Float
    let ceil: Float
    let theme: PerfTheme

    func draw(_ kind: PerfChartKind, bars: some Collection<LiveBar>, maxBytes: UInt64, into shape: inout Shape) {
        switch kind {
        case .histogram, .tapeH: vertical(bars, full: kind == .histogram, into: &shape)
        case .alloc: allocation(bars, maxBytes: maxBytes, into: &shape)
        case .tapeV: horizontal(bars, into: &shape)
        default: break
        }
    }

    // All layouts are right- or bottom-aligned by PixelGrid. Empty slots
    // precede the oldest visible sample, preserving its physical position.
    private var slots: Int { min(grid.visible, plotCapacity) }

    private func vertical(_ bars: some Collection<LiveBar>, full: Bool, into shape: inout Shape) {
        let w = size.x, h = size.y, px = grid.px
        let top = min(full ? 3 : 2, h * 0.25)
        let bottom = min(1, h * 0.25)
        let plot = full && h >= 14 ? h - 4 : max(h - top - bottom, 1)
        let zero = min(top + plot, h)
        let budgetLine = top + plot * (1 - budget / ceil)
        let yBudget = min(max(0, budgetLine), max(0, zero - px))
        let minimum = shape.fixedArity ? px * 0.125 : 0
        shape.chartRect(0, 0, w, yBudget, theme.chartOver, minimum: minimum)
        let barWidth = grid.barPt, invCeil = 1 / ceil
        let cap = min(full ? 2 : 1.5, h)
        let calmSpan = max(zero - yBudget, 1e-3)
        let tipSpan = max(yBudget - top, 1e-3)
        let baseMax = max(zero - 1, yBudget)
        let tipMax = max(yBudget - px, 0)
        let count = bars.count
        shape.reserveChartSlots(3 * (slots - count))
        // Gaps split the percentile trace. Only runs of two or more measured
        // samples produce visible edges.
        var line = [Vec2]()
        var runs = [[Vec2]]()
        if full { line.reserveCapacity(count) }
        for (index, bar) in bars.enumerated() {
            let x = grid.slotPos(index, count: count)
            if let ms = bar.workMsPos {
                let base = min(baseMax, max(yBudget, top + plot * (1 - min(ms, budget) * invCeil)))
                let t = min(1, max(0, (base - yBudget) / calmSpan))
                let calm = full ? theme.barCalmTop.mix(with: theme.barCalm, t: t) : theme.barCalmTop
                shape.chartRect(x, base, barWidth, zero - base, calm,
                                bottom: full ? theme.barCalm : nil, minimum: minimum)
                let raw = top + plot * (1 - min(ms, ceil) * invCeil)
                if ms > budget && yBudget > 0 && yBudget >= minimum && budgetLine - raw > 0.15 {
                    let tip = min(tipMax, max(0, raw))
                    let t = min(1, max(0, (tip - top) / tipSpan))
                    let ink = full ? theme.vermilionTop.mix(with: theme.vermilion, t: t) : theme.vermilion
                    shape.chartRect(x, tip, barWidth, yBudget - tip, ink,
                                    bottom: full ? theme.vermilion : nil, minimum: minimum)
                } else {
                    shape.reserveChartSlots(1)
                }
                shape.chartRect(x, 0, barWidth, ms > ceil ? cap : 0, theme.vermilion, minimum: minimum)
            } else {
                shape.reserveChartSlots(3)
            }
            if full {
                if let q = bar.p995MsOpt {
                    pushCollinearPt(&line, x: x + barWidth * 0.5, y: top + plot * (1 - min(ceil, q) * invCeil))
                } else if line.count >= 2 {
                    runs.append(line)
                    line = []
                } else {
                    line.removeAll(keepingCapacity: true)
                }
            }
        }
        let hairline = panelHairline(px, h)
        let lineY = min(yBudget, h - hairline)
        guard full else {
            shape.chartRect(0, lineY, w, hairline, theme.chartBudget)
            return
        }
        for index in 0..<budgetDashCount(w, px: px) {
            let x = Float(index) * 7
            shape.chartRect(x, lineY, min(3, max(0, w - x)), hairline, theme.chartBudget, minimum: px * 0.125)
        }
        if line.count >= 2 { runs.append(line) }
        let ink = opaqueOver(theme.p995, theme.surface1)
        if shape.fixedArity {
            var remaining = slots - 1
            if ink.a > 0.0005 {
                for run in runs {
                    for i in 1..<run.count {
                        shape.appendOp(.segment(a: run[i - 1], b: run[i], width: 1.25, cap: .round, color: ink))
                        remaining -= 1
                    }
                }
            }
            shape.reserveChartSlots(remaining)
        } else {
            for run in runs { shape.panelStroke(run, width: 1.25, color: ink) }
        }
    }

    private func allocation(_ bars: some Collection<LiveBar>, maxBytes: UInt64, into shape: inout Shape) {
        let h = size.y, pad = min(1, h * 0.25)
        let plot = max(h - pad * 2, 1)
        let zero = max(1, h - pad)
        let inverse = maxBytes > 0 ? plot / Float(maxBytes) : 0
        let count = bars.count
        shape.reserveChartSlots(slots - count)
        for (index, bar) in bars.enumerated() {
            guard maxBytes > 0, let bytes = bar.allocBytes, bytes > 0 else {
                shape.reserveChartSlots(1)
                continue
            }
            let height = min(zero, max(min(1, plot), Float(bytes) * inverse))
            shape.chartRect(grid.slotPos(index, count: count), max(0, zero - height),
                            grid.barPt, height, theme.chartAlloc)
        }
    }

    private func horizontal(_ bars: some Collection<LiveBar>, into shape: inout Shape) {
        let w = size.x, h = size.y, px = grid.px
        let left = min(1, w * 0.25)
        let plot = max(w - left - 2.5, min(1, max(0.5, w - left)))
        let lineWidth = panelHairline(px, w)
        let upper = max(w - lineWidth, 0)
        let lower = min(upper, left + px)
        let line = left + (plot * budget) / ceil
        let xBudget = min(upper, max(lower, line))
        let tip = min(w, xBudget + lineWidth)
        let minimum = shape.fixedArity ? px * 0.125 : 0
        shape.chartRect(tip, 0, w - tip, h, theme.chartOver, minimum: minimum)
        let barHeight = grid.barPt, inverse = plot / ceil
        let baseMin = min(tip, left + 1), tipMin = min(w, tip + px)
        let cap = min(1.75, tip < w ? w - tip : w)
        let count = bars.count
        shape.reserveChartSlots(3 * (slots - count))
        for (index, bar) in bars.enumerated() {
            guard let ms = bar.workMsPos else {
                shape.reserveChartSlots(3)
                continue
            }
            let y = grid.slotPos(index, count: count)
            let end = min(tip, max(baseMin, left + min(ms, budget) * inverse))
            shape.chartRect(left, y, end - left, barHeight, theme.barCalmTop, minimum: minimum)
            let raw = left + min(ms, ceil) * inverse
            let endTip = ms > budget && tip < w && raw - line > 0.15 ? min(w, max(tipMin, raw)) : tip
            shape.chartRect(tip, y, endTip - tip, barHeight, theme.vermilion, minimum: minimum)
            shape.chartRect(w - cap, y, ms > ceil ? cap : 0, barHeight, theme.vermilion, minimum: minimum)
        }
        shape.chartRect(xBudget, 0, lineWidth, h, theme.chartBudget)
    }
}

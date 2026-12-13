import Rune

let waterfallStageKeys = ["host", "view", "layout", "text", "paint", "encodeSubmit"]
let waterfallStageLabels = ["Runtime", "View", "Layout", "Text", "Paint", "Encode"]
let culpritNearTieRatio = 0.85
let unattributedMinMs = 0.05
private let waterfallEpsilon = 0.000_001

/// Mark just enough of the most expensive stages to get under budget,
/// then include costs within 15% of the smallest contributor in that set.
func waterfallCulpritMask(_ stages: [Double], unattrMs: Double, budgetMs: Double) -> [Bool] {
    var slots = [Double](repeating: 0, count: 7)
    for i in 0..<min(6, stages.count) where stages[i].isFinite && stages[i] > 0 { slots[i] = stages[i] }
    if unattrMs.isFinite && unattrMs >= unattributedMinMs - waterfallEpsilon { slots[6] = unattrMs }
    var mask = [Bool](repeating: false, count: 7)
    var remainder = slots.reduce(0, +)
    guard budgetMs.isFinite && budgetMs > 0 && remainder > budgetMs + waterfallEpsilon else { return mask }
    let order = slots.indices.sorted { slots[$0] == slots[$1] ? $0 < $1 : slots[$0] > slots[$1] }
    var cutoff = 0.0
    for index in order where slots[index] > 0 {
        mask[index] = true
        cutoff = slots[index]
        remainder -= cutoff
        if remainder <= budgetMs + waterfallEpsilon { break }
    }
    if cutoff > 0 {
        for i in order where slots[i] > 0 && slots[i] + waterfallEpsilon >= cutoff * culpritNearTieRatio {
            mask[i] = true
        }
    }
    return mask
}

struct WaterfallData: Equatable, Sendable {
    let stages: [Double]
    let unattrMs: Double
    let totalMs: Double
    let budgetMs: Double
    let budgetPct: UInt32
    let culpritMask: [Bool]
    let hasData: Bool
    var hasCulprits: Bool { culpritMask.contains(true) }
    var scaleMax: Double { max(budgetMs * 1.15, totalMs * 1.04, 0.1) }
    var budgetLineFrac: Float {
        let fraction = Float(budgetMs / scaleMax)
        return fraction.isFinite ? min(1, max(0, fraction)) : 0.5
    }
    var budgetLabelFrac: Float { min(0.92, max(0.08, budgetLineFrac)) }

    init(_ breakdown: StageBreakdown?, workMs: Double?, budgetMs: Double) {
        let budget = budgetMs.isFinite && budgetMs > 0 ? budgetMs : 5
        self.budgetMs = budget
        let costs = waterfallStageKeys.map { breakdown?.groupLookup($0) ?? 0 }
        stages = costs
        let known = costs.reduce(0, +)
        let other = breakdown?.groupLookup("other") ?? 0
        let measured = workMs.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let unaccounted = known + other > 0 ? max(other, (measured ?? 0) - known) : 0
        unattrMs = unaccounted >= unattributedMinMs - waterfallEpsilon ? unaccounted : 0
        totalMs = known + unattrMs
        hasData = totalMs > 0
        budgetPct = UInt32(min(Double(UInt32.max), max(0, (totalMs / budget * 100).rounded())))
        culpritMask = waterfallCulpritMask(costs, unattrMs: unattrMs, budgetMs: budget)
    }

    init(display q: QuantizedWaterfall) {
        stages = q.stages.map { Double($0) / 100 }
        unattrMs = Double(q.unattributed) / 100
        totalMs = Double(q.total) / 100
        budgetMs = Double(q.budget) / 100
        budgetPct = q.budgetPct
        culpritMask = q.culpritMask
        hasData = q.hasData
    }

    var culpritNames: [String] {
        let slots = stages + [unattrMs]
        return slots.indices.filter { culpritMask[$0] }.sorted {
            slots[$0] == slots[$1] ? $0 < $1 : slots[$0] > slots[$1]
        }.map { $0 < 6 ? waterfallStageLabels[$0] : "Unattributed" }
    }

    func tapeCulpritTag(compact: Bool) -> String? {
        let names = culpritNames
        guard let first = names.first else { return nil }
        if names.count == 1 { return first }
        if !compact && names.count == 2 { return first + " + " + names[1] }
        return "\(first) +\(names.count - 1)"
    }

    func isSpanHot(stage: String?, durationMs: Double) -> Bool {
        guard hasCulprits else { return false }
        if let index = stageNameToWaterfallIdx(stage), culpritMask[index] { return true }
        return durationMs.isFinite && durationMs >= budgetMs * 0.25
    }
}

func stageNameToWaterfallIdx(_ stage: String?) -> Int? {
    switch stage {
    case "host", "runtime", "redraw", "input", "motion", "a11y": 0
    case "view", "commit": 1
    case "layout", "apply": 2
    case "text", "glyph_atlas", "text_warm", "system_font_fallback": 3
    case "paint": 4
    case "encode", "submit", "upload", "encodeSubmit": 5
    default: nil
    }
}

func resolveWaterfall(_ window: WindowMetrics, mode: StageMode, budgetMs: Double) -> WaterfallData {
    switch mode {
    case .avg: return .init(window.meanStages, workMs: window.latency.meanMs, budgetMs: budgetMs)
    case .spike:
        let spike = pickWorstSpike(window)
        return .init(spike?.stages, workMs: spike?.point.workMs, budgetMs: budgetMs)
    }
}

/// Clip diagonal centerlines against the rounded bar inset by half the
/// stroke width. This also contains the corners of the butt-capped stroke.
func pushHatchRect(_ shape: inout Shape, x: Float, y: Float, w: Float, h: Float, radius: Float,
                   bg: Color, stroke: Color, step: Float) {
    guard x.isFinite, y.isFinite, w.isFinite, h.isFinite, w > 0, h > 0 else { return }
    let strokeWidth: Float = 0.9
    let half = strokeWidth * 0.5
    let r = radius.isFinite ? min(max(0, radius), 0.5 * min(w, h)) : 0
    shape.appendOp(.rect(rect: [x, y, w, h], radii: .init(repeating: r, count: 4), color: bg))
    let iw = w - strokeWidth, ih = h - strokeWidth
    guard iw > 0, ih > 0 else { return }
    let corner = max(0, r - half)
    let square = corner * corner
    // Bound work on malformed or extremely large user-provided viewports.
    let spacing = max(2, step, max(w, h) / 16_384)
    var s = -ih
    while s < iw {
        defer { s += spacing }
        // The inset centerline has coordinates (s + t, ih - t). Intersect
        // its legal interval with each corner arc it can reach.
        var lo = max(0, -s)
        var hi = min(ih, iw - s)
        if corner > 0 {
            if abs(s) < corner {
                let disc = 0.5 * (square - 0.5 * s * s)
                guard disc > 0 else { continue }
                lo = max(lo, corner - 0.5 * s - disc.squareRoot())
            }
            let opposite = (iw - ih) - s
            if abs(opposite) < corner {
                let disc = 0.5 * (square - 0.5 * opposite * opposite)
                guard disc > 0 else { continue }
                hi = min(hi, (ih - corner) + 0.5 * opposite + disc.squareRoot())
            }
            if s < corner - ih || s > iw - corner {
                let nearTop = s < corner - ih
                let distance = nearTop ? s + ih - 2 * corner : s - (iw - 2 * corner)
                let disc = 0.5 * (square - 0.5 * distance * distance)
                guard disc > 0 else { continue }
                let mid = 0.5 * ((nearTop ? ih : iw) - s)
                let delta = disc.squareRoot()
                lo = max(lo, mid - delta)
                hi = min(hi, mid + delta)
            }
        }
        if hi > lo + 0.1 {
            shape.appendOp(.segment(a: Vec2(x + half + s + lo, y + h - half - lo),
                                    b: Vec2(x + half + s + hi, y + h - half - hi),
                                    width: strokeWidth, cap: .butt, color: stroke))
        }
    }
}

private func waterfallSegment(_ size: Vec2, left: Float, width: Float) -> (x: Float, w: Float)? {
    let w = size.x, h = size.y
    guard w.isFinite && h.isFinite && left.isFinite && width.isFinite && w >= 1 && h >= 1 && width > 0 else {
        return nil
    }
    let x = min(min(1, max(0, left)) * w, max(0, w - 1.5))
    let available = min(w, max(0, w - x))
    guard available > 0 else { return nil }
    return (x, min(max(min(1, width) * w, 2), available))
}

func buildWaterfallSegmentShape(_ size: Vec2, left: Float, width: Float, fill: Color) -> Shape {
    guard let rect = waterfallSegment(size, left: left, width: width) else { return Shape() }
    return Shape().roundedRect([rect.x, 0, rect.w, size.y], radius: min(size.y * 0.5, 2), color: fill)
}

func buildWaterfallHatchShape(_ size: Vec2, left: Float, width: Float, bg: Color, stroke: Color) -> Shape {
    var shape = Shape()
    if let rect = waterfallSegment(size, left: left, width: width) {
        pushHatchRect(&shape, x: rect.x, y: 0, w: rect.w, h: size.y,
                      radius: min(size.y * 0.5, 2), bg: bg, stroke: stroke, step: 4.2)
    }
    return shape
}

func buildBudgetHairlineShape(_ size: Vec2, scale: Float, budgetFrac: Float, color: Color) -> Shape {
    var shape = Shape()
    guard size.x.isFinite, size.y.isFinite, size.x >= 1, size.y >= 1, budgetFrac.isFinite else { return shape }
    let sc = scale.isFinite && scale > 0 ? max(scale, 0.25) : 1
    let lineWidth = max(panelHairline(1 / sc, size.x), 1)
    let x = min(min(1, max(0, budgetFrac)) * size.x, max(0, size.x - lineWidth))
    var y: Float = 0
    while y < size.y {
        shape.panelRect(x, y, lineWidth, min(3, size.y - y), color)
        y += max(6, size.y / 16_384)
    }
    return shape
}

func buildHatchSwatchShape(_ size: Vec2, bg: Color, stroke: Color) -> Shape {
    var shape = Shape()
    pushHatchRect(&shape, x: 0, y: 0, w: size.x, h: size.y, radius: 1, bg: bg, stroke: stroke, step: 2.5)
    return shape
}

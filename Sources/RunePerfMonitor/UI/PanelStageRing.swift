import Foundation
import Rune

/// The six ordinary work groups sort by cost. Include pacing only when it
/// fits inside the work measurement, then append explicit and residual work.
public func extractStageSlices(_ stages: StageBreakdown, refWorkMs: Double?) -> (slices: [StageSlice], total: Double) {
    let work = refWorkMs.flatMap { $0.isFinite ? $0 : nil }
    var slices = [StageSlice]()
    slices.reserveCapacity(stageDefs.count + 3)
    var known = 0.0
    for stage in stageDefs {
        let ms = stages.groupLookup(stage.key)
        known += ms
        if ms > 0 { slices.append(.init(key: stage.key, label: stage.label, ramp: stage.ramp, ms: ms)) }
    }
    let other = stages.groupLookup("other"), pacing = stages.groupLookup("pacing")
    var total = known
    if let work, pacing >= 0.005, known + other + pacing <= work + 0.05 {
        slices.append(.init(key: "pacing", label: "Pacing", ramp: 6, ms: pacing))
        total += pacing
    }
    slices.sort { $0.ms > $1.ms }
    let measured = total + other
    if other >= 0.005 {
        slices.append(.init(key: "other", label: "Other", ramp: 7, ms: other))
        total += other
    }
    if let work, work > 0, measured > 0, work - total >= 0.05 {
        slices.append(.init(key: "unattributed", label: "Unattributed", ramp: 8, ms: work - total))
        total += work - total
    }
    return (slices, total)
}

func pickWorstSpike(_ window: WindowMetrics) -> FrameDetail? {
    guard let peak = window.heldPeak else { return window.worst }
    guard let worst = window.worst else { return peak }
    let a = peak.point.workMs.flatMap { $0.isFinite ? $0 : nil } ?? -1
    let b = worst.point.workMs.flatMap { $0.isFinite ? $0 : nil } ?? -1
    return a > b || (a == b && peak.stages != nil) ? peak : worst
}

func resolveStageSlices(_ window: WindowMetrics, mode: StageMode) -> (slices: [StageSlice], total: Double, center: Double)? {
    switch mode {
    case .avg:
        guard let stages = window.meanStages else { return nil }
        let work = window.latency.meanMs.flatMap { $0.isFinite ? $0 : nil }
        let (slices, total) = extractStageSlices(stages, refWorkMs: work)
        return (slices, total, total > 0 ? total : work ?? 0)
    case .spike:
        guard let frame = pickWorstSpike(window), let stages = frame.stages else { return nil }
        let work = frame.point.workMs.flatMap { $0.isFinite ? $0 : nil }
        let (slices, total) = extractStageSlices(stages, refWorkMs: work)
        return (slices, total, work ?? total)
    }
}

struct TapeStageSummary: Hashable {
    let label: String
    let shortLabel: String
    let shortPct: String
    let highlight: Bool
}

func tapeStageSummary(_ window: WindowMetrics) -> TapeStageSummary {
    let data = resolveStageSlices(window, mode: .avg)
    let stage = window.latency.verdict == .breach ? window.dominantBreachStage : nil
    if let data, data.total > 0 {
        let slice: StageSlice?
        if let stage { slice = data.slices.first { $0.key == stageToGroupKey(stage) } }
        else { slice = data.slices.first }
        if let slice, slice.ms > 0 {
            let ratio = slice.ms / data.total
            let pct = "\(ratio.isFinite ? Int((ratio * 100).rounded()) : 0)%"
            return TapeStageSummary(label: "\(slice.label) \(pct)", shortLabel: slice.label,
                                    shortPct: pct, highlight: stage != nil)
        }
    }
    let label = stage.map(stagePrettyLabel) ?? "—"
    return TapeStageSummary(label: label, shortLabel: label, shortPct: "", highlight: stage != nil)
}

private struct Annulus {
    let center: Vec2
    let inner: Float
    let outer: Float

    func triangles(from start: Float = 0, sweep: Float = 360) -> [Vec2] {
        let closed = sweep == 360
        let steps = closed ? 144 : max(1, Int((sweep / 2.5).rounded(.up)))
        func point(_ step: Int) -> (Vec2, Vec2) {
            let fraction = Float(step) / Float(steps)
            let angle = (closed ? fraction * (2 * Float.pi) : (start + sweep * fraction) * (.pi / 180)) - .pi / 2
            let x = cos(angle), y = sin(angle)
            return (Vec2(center.x + inner * x, center.y + inner * y), Vec2(center.x + outer * x, center.y + outer * y))
        }
        let first = point(0)
        var (i0, o0) = first
        var result = [Vec2]()
        result.reserveCapacity(steps * 6)
        for step in 1...steps {
            let (i1, o1) = closed && step == steps ? first : point(step)
            result.append(contentsOf: [i0, o0, o1, i0, o1, i1])
            (i0, o0) = (i1, o1)
        }
        return result
    }
}

func buildStageRing(_ window: WindowMetrics, theme: PerfTheme, size: Vec2, opts: ChartOpts) -> Shape {
    let side = min(size.x, size.y)
    guard side.isFinite, side > 0 else { return .init() }
    let stroke = min(side * 0.5, opts.strokeWidth.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 6.5)
    let available = max((side - stroke) * 0.5, 0)
    let radius = max(available - 1, min(8, available))
    let ring = Annulus(center: Vec2(size.x * 0.5, size.y * 0.5),
                       inner: max(radius - stroke * 0.5, 0), outer: radius + stroke * 0.5)
    guard ring.outer.isFinite && ring.outer > ring.inner else { return .init() }
    var arcs = [(start: Float, sweep: Float, color: Color)]()
    if let data = resolveStageSlices(window, mode: opts.stageMode) {
        let sum = data.slices.reduce(0) { $0 + $1.ms }
        let denominator = data.center.isFinite ? max(sum, data.center) : sum
        if denominator.isFinite, denominator > 0 {
            let kerf: Float = data.slices.count > 1 ? 1.5 : 0
            var angle: Float = 0
            for slice in data.slices where slice.ms.isFinite && slice.ms > 0 {
                let sweep = Float(slice.ms / denominator * 360)
                let draw = max(0, sweep - kerf)
                if draw >= 0.4 {
                    let normal = theme.stages.indices.contains(slice.ramp) ? theme.stages[slice.ramp] : theme.barCalm
                    arcs.append((angle + kerf * 0.5, draw, opts.culpritKey == slice.key ? theme.vermilion : normal))
                }
                angle += sweep
            }
        }
    }
    var shape = Shape.withCapacity(arcs.count + 1)
    if arcs.count == 1, let arc = arcs.first, arc.sweep >= 359.5 {
        shape.appendOp(.tris(points: ring.triangles(), colors: [arc.color]))
    } else {
        shape.appendOp(.tris(points: ring.triangles(), colors: [theme.ringTrack]))
        for arc in arcs {
            shape.appendOp(.tris(points: ring.triangles(from: arc.start, sweep: arc.sweep), colors: [arc.color]))
        }
    }
    return shape
}

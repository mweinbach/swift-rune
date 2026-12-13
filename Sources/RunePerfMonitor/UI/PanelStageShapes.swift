import Rune

func quantizeHundredthMs(_ ms: Double) -> UInt32 {
    guard ms.isFinite, ms > 0 else { return 0 }
    return UInt32(min(Double(UInt32.max), (ms * 100).rounded()))
}

struct QuantizedWaterfall: Hashable {
    let hasData: Bool
    let budget, total, unattributed: UInt32
    let stages: [UInt32]
    let nonzeroMask: UInt8
    let budgetPct: UInt32
    let culpritMask: [Bool]

    init(_ wf: WaterfallData) {
        hasData = wf.hasData
        budget = quantizeHundredthMs(wf.budgetMs)
        total = quantizeHundredthMs(wf.totalMs)
        unattributed = quantizeHundredthMs(wf.unattrMs)
        stages = wf.stages.map(quantizeHundredthMs)
        culpritMask = wf.culpritMask
        budgetPct = wf.budgetPct
        // Sub-0.005 ms samples still own an active row and a thin segment.
        var active: UInt8 = wf.unattrMs.isFinite && wf.unattrMs > 0 ? 1 << 6 : 0
        for (i, ms) in wf.stages.enumerated() where ms.isFinite && ms > 0 { active |= 1 << i }
        nonzeroMask = active
    }

    func isActive(_ index: Int) -> Bool { nonzeroMask & (1 << index) != 0 }
    var hasUnattributed: Bool { isActive(6) }
}

struct PanelCacheKey: Hashable {
    let percent: UInt64
    let cold: Bool
    let whole: UInt8?
    let empty: Bool

    init(_ c: CacheCounts) {
        (percent, cold) = formatCachePctKey(c)
        whole = c.hitRate.flatMap { rate in
            guard rate.isFinite else { return nil }
            return UInt8(min(100, max(0, rate * 100)).rounded(.toNearestOrEven))
        }
        empty = c.total == 0
    }
}

func quantizeTopSpans(_ spans: [PerfSpanEntry]) -> [PerfSpanEntry] {
    var ranked = rankedSpans(spans, limit: 5)
    for i in ranked.indices {
        ranked[i].durationUs = UInt64(quantizeHundredthMs(ranked[i].durationMs)) * 10
        if let pct = ranked[i].sharePct {
            ranked[i].sharePct = pct.isFinite ? min(100, max(0, pct.rounded())) : nil
        }
    }
    return ranked
}

final class StageShapes {
    private struct Segment {
        let left, width: Float
        let fill: Color
        let stroke: Color?
    }
    private struct Rule {
        let fraction: Float
        let ink: Color
    }
    private let segments = (0..<7).map { _ in PanelShapeSource<Segment>() }
    private let rule = PanelShapeSource<Rule>()
    var segmentRevisions: [UInt64] { segments.map { $0.revision.get() } }
    var hairlineRevision: UInt64 { rule.revision.get() }
    func segmentStart(_ index: Int) -> Float? { segments[index].spec?.left }
    func segmentWidth(_ index: Int) -> Float? { segments[index].spec?.width }
    var hairlineFraction: Float? { rule.spec?.fraction }
    #if DEBUG
    private(set) var columnBuilds = 0
    func didBuild() { columnBuilds &+= 1 }
    #endif

    func sync(raw: WaterfallData, quantized q: QuantizedWaterfall, display: WaterfallData,
              trackWidth: Float, theme: PerfTheme) {
        let track = quantizedWidth(trackWidth)
        let peak = q.stages.max() ?? 0
        var cursor = 0.0
        for i in 0..<(q.hasUnattributed ? 7 : 6) {
            let extra = i == 6
            let ticks = extra ? q.unattributed : q.stages[i]
            let active = q.isActive(i)
            let culprit = q.culpritMask[i]
            let ms = ticks > 0 ? Double(ticks) / 100 : (active ? (extra ? raw.unattrMs : raw.stages[i]) : 0)
            let left = Float(cursor / display.scaleMax)
            let width = Float(ms / (ticks > 0 ? display.scaleMax : raw.scaleMax))
            cursor += ms
            let fill: Color
            let stroke: Color?
            if extra {
                fill = culprit ? theme.vermilionSoft : theme.surface2
                stroke = culprit ? theme.vermilion : theme.hatchStroke
            } else {
                let dominant = !display.hasCulprits && active && ticks == peak
                fill = culprit ? theme.vermilion :
                    dominant ? theme.stagePeak : ticks > 25 ? theme.stageMid : theme.stageLow
                stroke = nil
            }
            let start = width > 0 ? quantizeHalfPx(min(1, max(0, left)) * track) : 0
            let count = width > 0 ? max(1, quantizeHalfPx(min(1, max(0, width)) * track)) : 0
            let key = panelVersion(track, start, count, fill, stroke)
            segments[i].sync(key, Segment(left: left, width: width, fill: fill, stroke: stroke))
        }
        let line = display.budgetLineFrac
        let digest = panelVersion(track, quantizeHalfPx(line * track), theme.borderStrong)
        rule.sync(digest, Rule(fraction: line, ink: theme.borderStrong))
    }

    func track<State>(_ index: Int, fill: Color) -> El<State> {
        let slot = segments[index]
        return el().grow().minW(0).h(6.5).rounded(2).bg(fill)
            .shapeWithRev(slot.revision) { size, _, shape in
                guard let spec = slot.spec else { return shape }
                if let stroke = spec.stroke {
                    return buildWaterfallHatchShape(size, left: spec.left, width: spec.width, bg: spec.fill, stroke: stroke)
                }
                return buildWaterfallSegmentShape(size, left: spec.left, width: spec.width, fill: spec.fill)
            }
    }

    func hairline<State>(_ prefix: String, bottom: Float) -> El<State> {
        el().key(prefix + "-wf-hairline").pin(top: -1, right: 44, bottom: bottom, left: 54)
            .shapeWithRev(rule.revision) { [rule] size, scale, shape in
                guard let spec = rule.spec else { return shape }
                return buildBudgetHairlineShape(size, scale: scale, budgetFrac: spec.fraction, color: spec.ink)
            }
    }
}

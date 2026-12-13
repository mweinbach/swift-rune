import Rune

extension Duration {
    var panelMs: Double { monitorSeconds * 1_000 }
}

func panelOffsetMs(_ instant: Double, origin: Double) -> Double {
    Double(elapsedNanos(origin, instant)) * 1e-6
}

public enum VerdictKind: String, Hashable, Sendable {
    case warming, calm, breach

    public init(_ verdict: BudgetVerdict) {
        switch verdict {
        case .warming: self = .warming
        case .calm: self = .calm
        case .breach: self = .breach
        }
    }
}

public struct BinMetrics: Equatable, Sendable {
    public var lowerMs: Double
    public var upperExclusiveMs: Double?

    public init(lowerMs: Double, upperExclusiveMs: Double? = nil) {
        self.lowerMs = lowerMs
        self.upperExclusiveMs = upperExclusiveMs
    }

    public init(_ range: BinRange) {
        self.init(lowerMs: range.lower.panelMs, upperExclusiveMs: range.upperExclusive?.panelMs)
    }
}

public struct LatencyMetrics: Equatable, Sendable {
    public var count: Int
    public var minimumSamples: UInt16
    public var budgetMs: Double
    public var breaches: Int
    public var verdict: VerdictKind
    public var p50: BinMetrics?
    public var p95: BinMetrics?
    public var p99: BinMetrics?
    public var p995: BinMetrics?
    public var meanMs: Double?
    public var maxMs: Double?

    public init(count: Int = 0, minimumSamples: UInt16 = 200, budgetMs: Double = Double(defaultBudgetMs),
                breaches: Int = 0, verdict: VerdictKind = .warming,
                p50: BinMetrics? = nil, p95: BinMetrics? = nil, p99: BinMetrics? = nil, p995: BinMetrics? = nil,
                meanMs: Double? = nil, maxMs: Double? = nil) {
        self.count = count
        self.minimumSamples = minimumSamples
        self.budgetMs = budgetMs
        self.breaches = breaches
        self.verdict = verdict
        self.p50 = p50
        self.p95 = p95
        self.p99 = p99
        self.p995 = p995
        self.meanMs = meanMs
        self.maxMs = maxMs
    }
}

public struct StageBreakdown: Equatable, Sendable {
    public var groupMs: [(key: String, ms: Double)]
    public init(groupMs: [(String, Double)] = []) { self.groupMs = groupMs }
    public init(times: StageTimes) {
        groupMs = StageGroup.allCases.map { ($0.rawValue, times.group($0).panelMs) }
    }
    public func groupLookup(_ key: String) -> Double {
        guard let ms = groupMs.first(where: { $0.key == key })?.ms, ms.isFinite else { return 0 }
        return max(0, ms)
    }

    public static func == (left: Self, right: Self) -> Bool {
        left.groupMs.elementsEqual(right.groupMs) { $0.key == $1.key && $0.ms == $1.ms }
    }
}

public struct FramePoint: Equatable, Sendable {
    public var seq: UInt64
    public var atMs: Double
    public var workMs: Double?
    public var inputToFrameMs: Double?
    public var uiAllocBytes: UInt64?
    public var rollingP995: BinMetrics?

    public init(seq: UInt64, atMs: Double, workMs: Double? = nil, inputToFrameMs: Double? = nil,
                uiAllocBytes: UInt64? = nil, rollingP995: BinMetrics? = nil) {
        self.seq = seq
        self.atMs = atMs
        self.workMs = workMs
        self.inputToFrameMs = inputToFrameMs
        self.uiAllocBytes = uiAllocBytes
        self.rollingP995 = rollingP995
    }

    init(_ sample: FrameSample, origin: Double?) {
        self.init(seq: sample.seq, atMs: origin.map { panelOffsetMs(sample.at, origin: $0) } ?? 0,
                  workMs: sample.work?.panelMs, inputToFrameMs: sample.inputToFrame?.panelMs,
                  uiAllocBytes: sample.uiAlloc?.bytes, rollingP995: sample.rollingP995.map(BinMetrics.init))
    }
}

public struct FrameDetail: Equatable, Sendable {
    public var point: FramePoint
    public var stages: StageBreakdown?

    public init(point: FramePoint, stages: StageBreakdown? = nil) {
        self.point = point
        self.stages = stages
    }

    init(_ sample: FrameSample, origin: Double?) {
        self.init(point: FramePoint(sample, origin: origin), stages: sample.stages.map(StageBreakdown.init(times:)))
    }
}

public struct CacheMetrics: Equatable, Sendable {
    public var memo: CacheCounts
    public var paint: CacheCounts
    public var app: CacheCounts

    public init(memo: CacheCounts = .init(), paint: CacheCounts = .init(), app: CacheCounts = .init()) {
        self.memo = memo
        self.paint = paint
        self.app = app
    }
}

public struct WindowMetrics: Equatable, Sendable {
    public var revision: UInt64
    public var capture: Capture
    public var readiness: Readiness
    public var activity: Activity
    public var latency: LatencyMetrics
    public var ceilMs: Float?
    public var meanAllocBytes: Double?
    public var inputToFrameP95Ms: Double?
    public var latestInputMs: Double?
    public var dominantBreachStage: FrameStage?
    public var eligibleStageFrames: Int
    public var meanStages: StageBreakdown?
    public var heldPeak: FrameDetail?
    public var worst: FrameDetail?
    public var caches: CacheMetrics
    /// Number of drawn frames still in the monitor ring. The live panel
    /// projects summary data but reads its chart bars directly from LiveRing.
    public var drawnFrameCount: Int
    public var frames: [FramePoint]

    public init(revision: UInt64 = 0, capture: Capture = .live, readiness: Readiness = .warming(seen: 0, needed: 200),
                activity: Activity = .unknown, latency: LatencyMetrics = .init(), ceilMs: Float? = baseCeilMs,
                meanAllocBytes: Double? = nil, inputToFrameP95Ms: Double? = nil, latestInputMs: Double? = nil,
                dominantBreachStage: FrameStage? = nil, eligibleStageFrames: Int = 0, meanStages: StageBreakdown? = nil,
                heldPeak: FrameDetail? = nil, worst: FrameDetail? = nil, caches: CacheMetrics = .init(),
                frames: [FramePoint] = [], drawnFrameCount: Int = 0) {
        self.revision = revision
        self.capture = capture
        self.readiness = readiness
        self.activity = activity
        self.latency = latency
        self.ceilMs = ceilMs
        self.meanAllocBytes = meanAllocBytes
        self.inputToFrameP95Ms = inputToFrameP95Ms
        self.latestInputMs = latestInputMs
        self.dominantBreachStage = dominantBreachStage
        self.eligibleStageFrames = eligibleStageFrames
        self.meanStages = meanStages
        self.heldPeak = heldPeak
        self.worst = worst
        self.caches = caches
        self.drawnFrameCount = max(0, drawnFrameCount)
        self.frames = frames
    }

    public var frameCount: Int { max(drawnFrameCount, frames.count) }
    public var hasFrames: Bool { latency.count > 0 || frameCount > 0 }
    public var resolvedCeilMs: Float {
        let budget = sanitizeBudgetMs(Float(latency.budgetMs))
        if let ceilMs, ceilMs.isFinite && ceilMs >= budget { return ceilMs }
        return baseCeilForBudget(budget)
    }
}

public struct PanelSnapshot: Equatable, Sendable {
    public var window: WindowMetrics
    public var process: ProcessMetrics

    public init(window: WindowMetrics = .init(), process: ProcessMetrics = .init()) {
        self.window = window
        self.process = process
    }
}

public func projectWindowMetrics(_ monitor: WindowMonitor, at: Double, origin: Double? = nil,
                                 revision: UInt64, ceilMs: Float) -> WindowMetrics {
    projectWindowMetrics(monitor, at: at, origin: origin, revision: revision, ceilMs: ceilMs, omitLiveFrames: false)
}

private func projectWindowMetrics(_ monitor: WindowMonitor, at: Double, origin: Double?, revision: UInt64,
                                  ceilMs: Float, omitLiveFrames: Bool) -> WindowMetrics {
    let snapshot = monitor.panelSnapshot(at: at)
    let start = origin ?? snapshot.epoch
    let frames: [FramePoint] = omitLiveFrames && snapshot.capture == .live
        ? [] : snapshot.frames.map { FramePoint($0, origin: start) }
    let latest = snapshot.frames.last { $0.inputToFrame != nil }?.inputToFrame?.panelMs
    let latency = snapshot.latency
    let budget = Float(latency.budget.panelMs)
    let stats = LatencyMetrics(
        count: latency.count, minimumSamples: monitor.config.minimumSamples, budgetMs: latency.budget.panelMs,
        breaches: latency.breaches, verdict: VerdictKind(snapshot.verdict),
        p50: latency.quantile(.p50).map(BinMetrics.init), p95: latency.quantile(.p95).map(BinMetrics.init),
        p99: latency.quantile(.p99).map(BinMetrics.init), p995: latency.quantile(.p995).map(BinMetrics.init),
        meanMs: latency.mean?.panelMs, maxMs: latency.max?.panelMs
    )
    let ceiling = ceilMs.isFinite && ceilMs >= budget ? ceilMs : baseCeilForBudget(budget)
    return WindowMetrics(
        revision: revision, capture: snapshot.capture, readiness: snapshot.readiness,
        activity: snapshot.activity, latency: stats, ceilMs: ceiling,
        meanAllocBytes: snapshot.meanAllocBytes, inputToFrameP95Ms: snapshot.inputToFrameP95?.panelMs,
        latestInputMs: latest, dominantBreachStage: snapshot.dominantBreachStage,
        eligibleStageFrames: snapshot.eligibleStageFrames,
        meanStages: snapshot.meanStages.map(StageBreakdown.init(times:)),
        heldPeak: snapshot.heldPeak.map { FrameDetail($0, origin: start) },
        worst: snapshot.worst.map { FrameDetail($0, origin: start) },
        caches: .init(memo: snapshot.cacheSummary.memo, paint: snapshot.cacheSummary.paint, app: snapshot.totalAppCache),
        frames: frames, drawnFrameCount: snapshot.frames.count
    )
}

/// Cheap live publication. Explicit projections and triggered, armed and
/// frozen views continue to materialize the entire frame sequence.
public func projectLiveSnapshot(_ monitor: WindowMonitor, at: Double, origin: Double? = nil,
                                winRevision: UInt64, ceilMs: Float, process: ProcessMetrics) -> PanelSnapshot {
    .init(window: projectWindowMetrics(monitor, at: at, origin: origin, revision: winRevision,
                                       ceilMs: ceilMs, omitLiveFrames: true), process: process)
}

public func projectSnapshot(_ monitor: WindowMonitor, at: Double, origin: Double? = nil,
                            winRevision: UInt64, ceilMs: Float, process: ProcessMetrics) -> PanelSnapshot {
    .init(window: projectWindowMetrics(monitor, at: at, origin: origin, revision: winRevision, ceilMs: ceilMs),
          process: process)
}

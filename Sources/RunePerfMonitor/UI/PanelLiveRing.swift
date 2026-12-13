import Rune

public let plotCapacity = 180
public let defaultBudgetMs: Float = 5
public let baseCeilMs: Float = 8
public let ceilRungs: [Float] = [8, 16, 24, 32, 48, 64]
public let ceilHoldDown: Duration = .milliseconds(1_800)

public func sanitizeBudgetMs(_ budgetMs: Float) -> Float {
    budgetMs.isFinite && budgetMs > 0 ? budgetMs : defaultBudgetMs
}

public func baseCeilForBudget(_ budgetMs: Float) -> Float {
    let raw = max(Double(baseCeilMs), Double(sanitizeBudgetMs(budgetMs)) * 1.6)
    return min(Float.greatestFiniteMagnitude, Float(raw))
}

public func ceilRungForMax(_ maximum: Double, budgetMs: Float) -> Float {
    let base = baseCeilForBudget(budgetMs)
    guard maximum.isFinite, maximum > Double(base) else { return base }
    let target = maximum * 1.08
    return ceilRungs.first { Double($0) >= target && $0 >= base } ?? max(base, ceilRungs.last!)
}

public struct LiveBar: Equatable, Sendable {
    public var workMs: Float
    public var p995Ms: Float
    public var allocBytes: UInt64?

    public init(workMs: Float = -1, p995Ms: Float = -1, allocBytes: UInt64? = nil) {
        self.workMs = workMs
        self.p995Ms = p995Ms
        self.allocBytes = allocBytes
    }

    static func barMs(_ value: Double?) -> Float {
        guard let value, value >= 0, value <= Double(Float.greatestFiniteMagnitude) else { return -1 }
        return Float(value)
    }

    public init(sample: FrameSample) {
        self.init(workMs: Self.barMs(sample.work?.panelMs), p995Ms: Self.barMs(sample.rollingP995?.lower.panelMs),
                  allocBytes: sample.uiAlloc?.bytes)
    }

    public init(point: FramePoint) {
        self.init(workMs: Self.barMs(point.workMs), p995Ms: Self.barMs(point.rollingP995?.lowerMs),
                  allocBytes: point.uiAllocBytes)
    }

    public var workMsPos: Float? { workMs.isFinite && workMs > 0 ? workMs : nil }
    public var p995MsOpt: Float? { p995Ms.isFinite && p995Ms >= 0 ? p995Ms : nil }
}

/// Fixed-length chronological frame bars. After initial reservation the
/// observer can append at frame rate without growing the backing buffer.
public struct LiveRing: RandomAccessCollection, Sendable {
    private var bars = MonitorRing<LiveBar>(capacity: plotCapacity)
    public init() { bars.reserveFull() }

    public var startIndex: Int { bars.startIndex }
    public var endIndex: Int { bars.endIndex }
    public subscript(index: Int) -> LiveBar { bars[index] }
    public func getOldest(_ offset: Int) -> LiveBar? { indices.contains(offset) ? bars[offset] : nil }
    public func iterTail(_ count: Int) -> Slice<Self> { suffix(Swift.max(0, count)) }

    /// A chronological snapshot of the retained bars.
    public func toArray() -> [LiveBar] { bars.orderedSnapshot() }

    /// Reuses a caller-owned ring without changing the producer's write position.
    public func copyInto(_ destination: inout Self) { bars.copyInto(&destination.bars) }

    public mutating func push(_ bar: LiveBar) { bars.push(bar) }
    public mutating func clear() { bars.clear() }
    public var maxAllocBytes: UInt64 { reduce(0) { Swift.max($0, $1.allocBytes ?? 0) } }

    public func rawCeilRung(budgetMs: Float, latestP995: Float? = nil) -> Float {
        var maximum: Float = 0
        for bar in self { maximum = Swift.max(maximum, bar.workMsPos ?? 0, bar.p995MsOpt ?? 0) }
        if let latestP995, latestP995.isFinite { maximum = Swift.max(maximum, latestP995) }
        return ceilRungForMax(Double(maximum), budgetMs: budgetMs)
    }
}

public enum CeilState: Equatable, Sendable {
    case settled(rungMs: Float)
    case holdingDown(rungMs: Float, holdUntil: Double)

    public init(budgetMs: Float) { self = .settled(rungMs: baseCeilForBudget(budgetMs)) }
    public var rungMs: Float {
        switch self {
        case .settled(let ms), .holdingDown(let ms, _): ms
        }
    }
}

public enum CeilEvent: Equatable, Sendable {
    case sample(rawRung: Float, now: Double)
    case clear(baseCeil: Float)
    case frozen
}

/// Move up immediately. Hold the higher rung for 1.8 seconds before
/// shrinking so a single spike does not cause two successive scale jumps.
public func stepCeil(_ state: inout CeilState, _ event: CeilEvent) {
    switch event {
    case .frozen: return
    case .clear(let base): state = .settled(rungMs: base.isFinite && base > 0 ? base : baseCeilMs)
    case .sample(let raw, let now):
        guard raw.isFinite, raw > 0 else { return }
        if raw >= state.rungMs {
            state = .settled(rungMs: raw)
        } else {
            switch state {
            case .settled(let ms):
                state = .holdingDown(rungMs: ms, holdUntil: now + ceilHoldDown.monitorSeconds)
            case .holdingDown(_, let deadline):
                if now >= deadline { state = .settled(rungMs: raw) }
            }
        }
    }
}

public struct PixelGrid: Equatable, Sendable {
    public let spanPx: Float
    public let stepPx: Float
    public let visible: Int
    public let barPt: Float
    public let px: Float

    public init(spanPt: Float, scale: Float) {
        let scale = scale.isFinite && scale > 0 ? max(0.25, scale) : 1
        let span = spanPt.isFinite && spanPt > 0 ? spanPt : 1
        let scaled = span * scale
        spanPx = scaled.isFinite ? max(1, scaled.rounded(.down)) : Float(UInt16.max)
        stepPx = max(1, (spanPx / Float(plotCapacity)).rounded(.up))
        visible = Int(min(Float(plotCapacity), max(1, (spanPx / stepPx).rounded(.down))))
        let step = stepPx < Float(UInt32.max) ? UInt32(stepPx) : UInt32.max
        let barPx: Float
        switch step {
        case 0...2: barPx = 1
        case 3: barPx = 2
        default: barPx = Float(step - max(1, step / 4))
        }
        px = 1 / scale
        barPt = barPx * px
    }

    public static func forSpan(_ spanPt: Float, scale: Float) -> PixelGrid {
        PixelGrid(spanPt: spanPt, scale: scale)
    }

    public func slotPos(_ index: Int, count: Int) -> Float {
        (spanPx - Float(max(0, count - max(0, index))) * stepPx) * px
    }
}

public func pushCollinearPt(_ points: inout [Vec2], x: Float, y: Float) {
    let n = points.count
    if n >= 2 && abs(points[n - 1].y - y) <= 1e-4 && abs(points[n - 2].y - y) <= 1e-4 {
        points[n - 1].x = x
    } else {
        points.append(Vec2(x, y))
    }
}

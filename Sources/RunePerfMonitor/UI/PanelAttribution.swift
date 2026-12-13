public enum StageMode: String, Hashable, Sendable, CaseIterable { case avg, spike }

public enum PerfAction: Hashable, Sendable {
    case setLayout(PerfLayout)
    case setStageMode(StageMode)
    case control(Control)
    case copySummary
    case exportTrace
    case close
}

public struct PerfSpanEntry: Hashable, Sendable {
    public var name: String
    public var stage: String?
    public var durationUs: UInt64
    public var sharePct: Float?

    public init(_ name: String, durationUs: UInt64, stage: String? = nil, sharePct: Float? = nil) {
        self.name = name
        self.durationUs = durationUs
        self.stage = stage
        self.sharePct = sharePct
    }

    public func withStage(_ stage: String) -> Self {
        var next = self
        next.stage = stage
        return next
    }

    public func withSharePct(_ share: Float) -> Self {
        var next = self
        next.sharePct = share
        return next
    }

    public var durationMs: Double { Double(durationUs) / 1_000 }

    public static func fromHostSummary(_ summary: HostSpanSummary, table: HostSpanTable) -> [Self] {
        let total = summary.totalMeasuredUs
        return summary.entries.compactMap { row in
            guard let name = table.nameByIndex(Int(row.spanId)) else { return nil }
            let stage = stageNames[min(Int(row.stageIdx), stageNames.endIndex - 1)]
            let share = total > 0 ? Float(Double(row.us) / Double(total) * 100) : nil
            return Self(name, durationUs: UInt64(row.us), stage: stage, sharePct: share)
        }
    }
}

public struct PerfByteGauge: Hashable, Sendable {
    public var name: String
    public var bytes: UInt64
    public var detail: String?

    public init(_ name: String, bytes: UInt64, detail: String? = nil) {
        self.name = name
        self.bytes = bytes
        self.detail = detail
    }

    public func withDetail(_ detail: String) -> Self {
        var next = self
        next.detail = detail
        return next
    }
}

public struct PerfAttribution: Hashable, Sendable {
    public var spans: [PerfSpanEntry]
    public var gauges: [PerfByteGauge]

    public init(spans: [PerfSpanEntry] = [], gauges: [PerfByteGauge] = []) {
        self.spans = spans
        self.gauges = gauges
    }

    public var isEmpty: Bool { spans.isEmpty && gauges.isEmpty }
}

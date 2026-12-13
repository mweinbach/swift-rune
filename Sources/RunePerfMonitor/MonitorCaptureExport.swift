import Rune
import struct RunePerf.RssTrend

public let exportSchemaVersion = "rune.perf.v1"

/// Optional, app-supplied labels. Captures do not inspect application state,
/// text, paths or private document names.
public struct ExportMeta: Equatable, Sendable {
    public var app: String
    public var appVersion: String
    public var channel: String
    public var os: String
    public var arch: String
    public var routeKind: String
    public var windowKind: String
    public var theme: String
    public var exportedAtMs: UInt64?
    public var displayHz: Float?
    public var scaleFactor: Float
    public var viewport: SIMD2<UInt32>
    public var windowCount: UInt16
    public var tabCount: UInt16
    public var runningPluginCount: UInt16
    public var serverCount: UInt16

    public init(app: String = "unknown", appVersion: String = "0.0.0", channel: String = "unknown",
                os: String = "unknown", arch: String = "unknown", routeKind: String = "unknown",
                windowKind: String = "unknown", theme: String = "unknown", exportedAtMs: UInt64? = nil,
                displayHz: Float? = nil, scaleFactor: Float = 1, viewport: SIMD2<UInt32> = .zero,
                windowCount: UInt16 = 0, tabCount: UInt16 = 0, runningPluginCount: UInt16 = 0,
                serverCount: UInt16 = 0) {
        self.app = app
        self.appVersion = appVersion
        self.channel = channel
        self.os = os
        self.arch = arch
        self.routeKind = routeKind
        self.windowKind = windowKind
        self.theme = theme
        self.exportedAtMs = exportedAtMs
        self.displayHz = displayHz
        self.scaleFactor = scaleFactor
        self.viewport = viewport
        self.windowCount = windowCount
        self.tabCount = tabCount
        self.runningPluginCount = runningPluginCount
        self.serverCount = serverCount
    }
}

struct TopHostSpan: Sendable {
    var totalUs: UInt64 = 0
    var breachTotalUs: UInt64 = 0
    var maxUs: UInt32 = 0
    var count: UInt32 = 0
    let stageIdx: UInt8
    let spanId: UInt8
}

struct TopSystem: Sendable {
    let name: String
    var totalUs: UInt64 = 0
    var maxUs: UInt32 = 0
    var count: UInt32 = 0
}

struct MemoryRow: Sendable {
    let atUsSigned: MonitorDelta
    let rss: UInt64?
    let footprint: UInt64?
    let commit: UInt64?
    let heapLive: Int64?
    let rssPeak: UInt64?
    let footprintPeak: UInt64?
    let anonRss: UInt64?
}

struct RestReclaimExport: Sendable {
    let atUsSigned: MonitorDelta
    let deltaBytes: MonitorDelta
}

struct RollingWindowSummary: Sendable {
    let samples: Int
    let breaches: Int
    let p50: BinRange?
    let p95: BinRange?
    let p99: BinRange?
    let p995: BinRange?
    let meanUs: UInt64?
    let maxUs: UInt64?
    let inputToFrameP95Us: UInt64?
    let meanAllocBytes: Double?
    let dominantBreachStage: String?
}

struct RingSummary: Sendable {
    let retained: Int
    let capacity: Int
    let spanUs: UInt64
    let outcomeCounts: [UInt64]
    let omittedQuietAttempts: UInt64
    let hostUnavailableCount: UInt64
}

extension Duration {
    var roundedMicroseconds: UInt64 {
        guard self > .zero else { return 0 }
        let (_, attoseconds) = components
        return monitorMicroseconds.addingClamped(attoseconds % 1_000_000_000_000 >= 500_000_000_000 ? 1 : 0)
    }
}

/// An immutable copy of the measured data. Memory gauges, residency and
/// fast path reports are separate optional supplements to the capture.
public struct CaptureExport: Sendable {
    let meta: ExportMeta
    let hostSpanTable: HostSpanTable
    let verdict: BudgetVerdict
    let captureMode: Capture
    let activity: Activity
    let budgetUs: UInt64
    let rolling: RollingWindowSummary
    let memoCache: CacheCounts
    let paintCache: CacheCounts
    let appCache: CacheCounts
    let ring: RingSummary
    let topHostSpans: [TopHostSpan]
    let topSystems: [TopSystem]
    let topSystemNames: [String]
    let gpuSummary: GpuTimingSummary?
    public private(set) var gpuMeta: GpuMeta?
    let spikes: [ExportFrame]
    let processStatus: String
    let memoryPrimary: String
    let slopeRssBytesPerSec: Double?
    let lastRestReclaim: RestReclaimExport?
    let memoryRows: [MemoryRow]
    let frames: [ExportFrame]
    private var procwatchKeys: Set<TextUTF8Key>
    public private(set) var fastPaths: FastPathsReport?
    public private(set) var memoryBreakdown: [GaugeReading]
    public private(set) var residency: WindowResidency?
    public private(set) var layerPools: LayerSurfacePools?

    public var schema: String { exportSchemaVersion }
    public var frameCount: Int { frames.count }
    public var spikeCount: Int { spikes.count }
    public var memorySampleCount: Int { memoryRows.count }

    init(_ source: MonitorExportSource, meta: ExportMeta, process: ProcessHistory?, processStatus: String) {
        self.meta = meta
        self.processStatus = processStatus
        let snapshot = source.snapshot
        hostSpanTable = source.hostSpanTable
        verdict = snapshot.verdict
        captureMode = snapshot.capture
        activity = snapshot.activity
        budgetUs = source.config.workBudget.roundedMicroseconds
        let latency = snapshot.latency
        rolling = RollingWindowSummary(
            samples: latency.count, breaches: latency.breaches,
            p50: latency.quantile(.p50), p95: latency.quantile(.p95),
            p99: latency.quantile(.p99), p995: latency.quantile(.p995),
            meanUs: latency.mean?.roundedMicroseconds, maxUs: latency.max?.roundedMicroseconds,
            inputToFrameP95Us: source.inputToFrameP95?.roundedMicroseconds,
            meanAllocBytes: source.meanAllocBytes, dominantBreachStage: snapshot.dominantBreachStage.map(stageName)
        )
        memoCache = snapshot.cacheSummary.memo
        paintCache = snapshot.cacheSummary.paint
        appCache = source.appCache
        frames = source.frames
        var minimum = frames.first?.atUs ?? 0
        var maximum = minimum
        for frame in frames {
            minimum = min(minimum, frame.atUs)
            maximum = max(maximum, frame.atUs)
        }
        ring = RingSummary(retained: frames.count, capacity: source.capacity, spanUs: maximum - minimum,
                           outcomeCounts: source.outcomeCounts, omittedQuietAttempts: source.omittedQuietAttempts,
                           hostUnavailableCount: source.hostUnavailableCount)
        var names = source.topSystemNames
        (topHostSpans, topSystems) = Self.rankedContributors(frames, names: names)
        fastPaths = snapshot.fastPaths
        spikes = Self.collectSpikes(source, names: &names)
        topSystemNames = names
        gpuMeta = source.gpuMeta
        gpuSummary = GpuTimingSummary(frames)
        memoryBreakdown = source.gauges
        procwatchKeys = Set(source.gauges.map { TextUTF8Key($0.name) })
        (memoryRows, memoryPrimary, slopeRssBytesPerSec, lastRestReclaim) = Self.memory(
            process, epoch: source.epoch, frozenAt: source.frozenAt
        )
    }

    public func withGpuMeta(_ meta: GpuMeta) -> Self {
        var result = self
        result.gpuMeta = meta
        return result
    }

    public mutating func setGpuMeta(_ meta: GpuMeta?) { gpuMeta = meta }

    public func withFastPaths(_ report: FastPathsReport) -> Self {
        var copy = self
        copy.fastPaths = report
        return copy
    }

    public mutating func setFastPaths(_ report: FastPathsReport?) { fastPaths = report }

    public func withResidency(_ snapshot: WindowResidency) -> Self {
        var copy = self
        copy.residency = snapshot
        return copy
    }

    public mutating func setResidency(_ snapshot: WindowResidency?) { residency = snapshot }

    public func withLayerPools(_ pools: LayerSurfacePools?) -> Self {
        var copy = self
        copy.setLayerPools(pools)
        return copy
    }

    public mutating func setLayerPools(_ pools: LayerSurfacePools?) { layerPools = pools }

    /// Attach totals and their optional layer breakdown from one renderer walk.
    /// An owner-only publication clears the previous breakdown.
    public func withResidencySample(_ sample: ResidencySample) -> Self {
        var copy = self
        copy.residency = sample.residency
        copy.layerPools = sample.layerPools
        return copy
    }

    public func withMemoryBreakdown(_ entries: [GaugeReading]) -> Self {
        var copy = self
        copy.mergeGauges(entries, procwatch: false)
        return copy
    }

    public mutating func setMemoryBreakdown(_ entries: [GaugeReading]) {
        memoryBreakdown.removeAll(keepingCapacity: true)
        procwatchKeys.removeAll()
        mergeGauges(entries, procwatch: false)
    }

    public func withProcwatchGauges() -> Self {
        var copy = self
        copy.memoryBreakdown.removeAll { procwatchKeys.contains(TextUTF8Key($0.name)) }
        copy.procwatchKeys.removeAll(keepingCapacity: true)
        copy.mergeGauges(gaugeBreakdown(), procwatch: true)
        return copy
    }

    private mutating func mergeGauges(_ entries: [GaugeReading], procwatch: Bool) {
        var values = Dictionary(uniqueKeysWithValues: memoryBreakdown.map { (TextUTF8Key($0.name), $0.bytes) })
        for (name, bytes) in entries {
            let key = TextUTF8Key(name)
            if procwatch { procwatchKeys.insert(key) } else { procwatchKeys.remove(key) }
            values[key] = bytes
        }
        memoryBreakdown = values.map { ($0.key.source, $0.value) }.sorted(by: gaugeReadingOrder)
    }

    private static func memory(_ process: ProcessHistory?, epoch: Double?, frozenAt: Double?)
        -> ([MemoryRow], String, Double?, RestReclaimExport?) {
        guard let process else { return ([], "rss", nil, nil) }
        func atUs(_ at: Double, _ origin: Double) -> MonitorDelta {
            .init(nanosToUsRound64(elapsedNanos(origin, at)), minus: nanosToUsRound64(elapsedNanos(at, origin)))
        }
        var rows = [MemoryRow]()
        rows.reserveCapacity(process.exportSampleCount)
        var first: Double?
        var footprint = false
        var trend = RssTrend()
        for s in process.exportSamples {
            if let frozenAt, s.at > frozenAt { continue }
            let start = first ?? s.at
            first = start
            if s.usage.footprint != nil { footprint = true }
            if frozenAt != nil, let rss = s.usage.resident {
                trend.push(.nanoseconds(elapsedNanos(start, s.at)), residentBytes: rss)
            }
            rows.append(MemoryRow(
                atUsSigned: atUs(s.at, epoch ?? start), rss: s.usage.resident,
                footprint: s.usage.footprint, commit: s.usage.privateCommit,
                heapLive: s.heapLiveBytes, rssPeak: s.usage.residentPeak,
                footprintPeak: s.usage.footprintPeak, anonRss: s.usage.anonymousResident
            ))
        }
        let slope = frozenAt == nil ? process.rssBytesPerSecond : trend.bytesPerSecond
        var reclaim: RestReclaimExport?
        if let rest = process.lastRestReclaim, rest.at <= (frozenAt ?? .infinity) {
            reclaim = RestReclaimExport(atUsSigned: atUs(rest.at, epoch ?? first ?? rest.at),
                                        deltaBytes: rest.deltaBytes)
        }
        return (rows, footprint ? "footprint" : "rss", slope, reclaim)
    }
}

extension WindowMonitor {
    public func captureExport(meta: ExportMeta = .init(), process: ProcessHistory? = nil,
                              processStatus: String = "off") -> CaptureExport {
        captureExport(at: monitorNow(), meta: meta, process: process, processStatus: processStatus)
    }

    public func captureExport(at: Double, meta: ExportMeta = .init(), process: ProcessHistory? = nil,
                              processStatus: String = "off") -> CaptureExport {
        CaptureExport(exportSource(at: at), meta: meta, process: process, processStatus: processStatus)
    }
}

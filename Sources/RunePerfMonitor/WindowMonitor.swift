import Foundation
import Rune
import class RunePerf.GaugeRegistry
import class RunePerf.MemoryGauge
import class RunePerf.MemoryLease
import class RunePerf.ProcessCountingAllocator

public let appCacheSlots = 8

public enum Capture: Equatable, Sendable { case live, armedTrigger, frozen }
public enum Control: Hashable, Sendable { case arm, freeze, resume, clear }

public enum Readiness: Equatable, Sendable {
    case warming(seen: UInt16, needed: UInt16)
    case ready
}

public struct FrameSample: Equatable, Sendable {
    public let seq: UInt64
    public let at: Double
    public fileprivate(set) var work: Duration?
    public fileprivate(set) var stages: StageTimes?
    public let inputToFrame: Duration?
    public let uiAlloc: ThreadTraffic?
    public let cache: FrameCacheCounts?
    public fileprivate(set) var rollingP995: BinRange?

    fileprivate mutating func addA11y(_ duration: Duration) {
        var updated = stages ?? StageTimes()
        updated.addStage(.a11y, duration: duration)
        stages = updated
    }
}

public typealias GaugeReading = (name: String, bytes: UInt64)

/// Positive live gauges, largest first with label order as the tiebreaker.
public func gaugeBreakdown() -> [GaugeReading] {
    gaugeBreakdown(GaugeRegistry.shared.measurements())
}

func gaugeBreakdown(_ measurements: [(name: String, bytes: Int64)]) -> [GaugeReading] {
    struct Totals {
        var positive = MonitorSum()
        var negative = MonitorSum()
        var bytes: UInt64 {
            guard positive > negative else { return 0 }
            let (low, borrow) = positive.low.subtractingReportingOverflow(negative.low)
            let high = positive.high - negative.high - (borrow ? 1 : 0)
            return high == 0 ? low : .max
        }
    }
    var byName = [TextUTF8Key: Totals]()
    for (name, bytes) in measurements {
        let key = TextUTF8Key(name)
        if bytes > 0 { byName[key, default: Totals()].positive.add(bytes.magnitude) }
        if bytes < 0 { byName[key, default: Totals()].negative.add(bytes.magnitude) }
    }
    return byName.compactMap { item -> GaugeReading? in
        let bytes = item.value.bytes
        return bytes > 0 ? (item.key.source, bytes) : nil
    }.sorted(by: gaugeReadingOrder)
}

func gaugeReadingOrder(_ lhs: GaugeReading, _ rhs: GaugeReading) -> Bool {
    lhs.bytes == rhs.bytes ? lhs.name.utf8.lexicographicallyPrecedes(rhs.name.utf8) : lhs.bytes > rhs.bytes
}

private struct AppCaches: Sendable {
    var hits = SIMD8<UInt64>.zero
    var misses = SIMD8<UInt64>.zero

    subscript(slot: Int) -> CacheCounts {
        get {
            guard (0..<appCacheSlots).contains(slot) else { return .init() }
            return CacheCounts(hits: hits[slot], misses: misses[slot])
        }
        set {
            guard (0..<appCacheSlots).contains(slot) else { return }
            hits[slot] = newValue.hits
            misses[slot] = newValue.misses
        }
    }

    var total: CacheCounts {
        var result = CacheCounts()
        for i in 0..<appCacheSlots { result = result.saturatingAdd(self[i]) }
        return result
    }
}

public struct FrameHistory: RandomAccessCollection, Sendable {
    fileprivate let values: MonitorRing<FrameSample>
    public var startIndex: Int { values.startIndex }
    public var endIndex: Int { values.endIndex }
    public subscript(index: Int) -> FrameSample { values[index] }
}

/// Stable read-only observations at the requested time or the freeze instant.
public struct WindowSnapshot: Sendable {
    public let capture: Capture
    public let activity: Activity
    public let latency: LatencyHistogram
    public let frames: FrameHistory
    public let recentBreaches: FrameHistory
    public let heldPeak: FrameSample?
    public let heldPeakHostSpans: HostSpanSummary?
    public let lastDrawnHostAttribution: HostAttribution?
    public let displayHz: Double?
    fileprivate let retainedSpans: MonitorRing<(UInt64, HostSpanSummary?)>
    public var worstHostSpans: HostSpanSummary? {
        guard let sequence = worst?.seq else { return nil }
        if heldPeak?.seq == sequence { return heldPeakHostSpans }
        return retainedSpans.last { $0.0 == sequence }?.1
    }
    public let meanStages: StageTimes?
    public let dominantBreachStage: FrameStage?
    public let eligibleStageFrames: Int
    public let cacheSummary: FrameCacheSummary
    public let fastPaths: FastPathsReport?
    let epoch: Double?
    let meanAllocBytes: Double?
    let inputToFrameP95: Duration?
    fileprivate let appCaches: AppCaches
    fileprivate let minimumSamples: UInt16
    var totalAppCache: CacheCounts { appCaches.total }

    public var readiness: Readiness {
        let seen = UInt16(clamping: latency.count)
        return seen >= minimumSamples ? .ready : .warming(seen: seen, needed: minimumSamples)
    }
    public var verdict: BudgetVerdict { latency.verdict(Int(minimumSamples)) }
    public func appCache(_ slot: Int) -> CacheCounts { appCaches[slot] }

    public var worst: FrameSample? { frames.worst }
}

private extension FrameHistory {
    var worst: FrameSample? {
        var candidate: FrameSample?
        for sample in self {
            guard let work = sample.work else { continue }
            if let best = candidate?.work, best >= work { continue }
            candidate = sample
        }
        return candidate
    }
}

struct MonitorExportSource {
    let snapshot: WindowSnapshot
    let config: MonitorConfig
    let epoch: Double?
    let frozenAt: Double?
    let gauges: [GaugeReading]
    let hostSpanTable: HostSpanTable
    let meanAllocBytes: Double?
    let inputToFrameP95: Duration?
    let appCache: CacheCounts
    let frames: [ExportFrame]
    let capacity: Int
    let outcomeCounts: [UInt64]
    let omittedQuietAttempts: UInt64
    let hostUnavailableCount: UInt64
    let heldPeak: ExportFrame?
    let heldPeakTopSystem: String?
    let topSystemNames: [String]
    let gpuMeta: GpuMeta?
}

/// Tracks one window. Install `gate` with App.onFrameObservationWhen and send
/// the observations to `observe`. Hidden monitors start with the gate closed.
public final class WindowMonitor: @unchecked Sendable {
    private struct HeldPeak {
        var sample: FrameSample
        var frame: ExportFrame?
        var topSystem: String?
        var hostSpans: HostSpanSummary?
        let expiresAt: Double
    }

    private static let memory = MemoryGauge.heap("rune.perf.monitor")
    private let lease = MemoryLease.empty(gauge: WindowMonitor.memory)
    private let lock = NSLock()

    public let config: MonitorConfig
    public let gate: FrameGate
    public let hostSpans: HostSpanHandle

    private var visible = false
    private var capture = Capture.live
    private var frozenAt: Double?
    private var frozenGauges: [GaugeReading]?
    private var attempt: AttemptReducer
    private var lastAttribution: HostAttribution?
    private var drawnAttribution: HostAttribution?
    private var frameSpans = MonitorRing<(UInt64, HostSpanSummary?)>(capacity: 180)
    private var lastRefreshHz: Double?
    private var fastPaths: FastPathObserver?
    private var exportRing = ExportRingState.inactive
    private var gpuMeta: GpuMeta?
    private var epoch: Double?
    private var latency: LatencyHistogram
    private var frames = MonitorRing<FrameSample>(capacity: 180)
    private var breaches = MonitorRing<FrameSample>(capacity: 16)
    private var heldPeak: HeldPeak?
    private var stats = StatsWindow()
    private var appCaches = AppCaches()
    private var activity = ActivityTracker()

    public convenience init(_ config: MonitorConfig = .init()) throws(ConfigError) {
        try self.init(config, counter: .shared)
    }

    public convenience init(config: MonitorConfig) throws(ConfigError) { try self.init(config) }

    init(_ config: MonitorConfig, counter: ProcessCountingAllocator) throws(ConfigError) {
        try config.validate()
        self.config = config
        let gate = FrameGate(false)
        self.gate = gate
        self.hostSpans = HostSpanHandle(gate: gate)
        self.attempt = AttemptReducer(counter: counter)
        self.latency = LatencyHistogram(budget: config.workBudget)
        syncGauge()
    }

    deinit { hostSpans.detach() }

    private func withLock<T>(_ action: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return action()
    }

    public var retainedBytes: Int { withLock { retainedSize() } }
    public var hostSpanTable: HostSpanTable { withLock { hostSpans.table } }
    public var lastHostAttribution: HostAttribution? { withLock { lastAttribution } }
    public var latestFrame: FrameSample? { withLock { frames.last } }
    public var lastDrawnHostAttribution: HostAttribution? { withLock { drawnAttribution } }
    public var displayHz: Double? { withLock { lastRefreshHz } }

    public func heldPeakHostSpans(at: Double) -> HostSpanSummary? {
        withLock {
            guard let heldPeak, (frozenAt ?? at) < heldPeak.expiresAt else { return nil }
            return heldPeak.hostSpans
        }
    }

    /// A held peak may be older than all 180 entries in the rolling plot.
    public func hostSpansForSeq(_ seq: UInt64) -> HostSpanSummary? {
        withLock {
            if let heldPeak, heldPeak.sample.seq == seq { return heldPeak.hostSpans }
            return frameSpans.last { $0.0 == seq }?.1
        }
    }

    public var worstHostSpans: HostSpanSummary? {
        withLock {
            guard let worst = FrameHistory(values: frames).worst else { return nil }
            if let heldPeak, heldPeak.sample.seq == worst.seq { return heldPeak.hostSpans }
            return frameSpans.last { $0.0 == worst.seq }?.1
        }
    }
    var captureState: Capture { withLock { capture } }
    var frozenInstant: Double? { withLock { frozenAt } }
    public var exportFrameCount: Int { withLock { exportRing.readable?.count ?? 0 } }
    public var isExportRingAllocated: Bool { withLock { exportRing.readable != nil } }

    private func retainedSize() -> Int {
        var total = MemoryLayout<LatencyHistogram>.size
        total += frames.retainedBytes + breaches.retainedBytes + stats.retainedBytes + frameSpans.retainedBytes
        if let ring = exportRing.readable {
            total += ring.retainedBytes
        }
        if let gpu = gpuMeta {
            total += MemoryLayout<GpuMeta>.stride + gpu.adapterName.utf8.count + gpu.backend.utf8.count
            total += gpu.driver.utf8.count + gpu.driverInfo.utf8.count
            total += gpu.surfaceFormat.utf8.count + gpu.presentMode.utf8.count
        }
        total += MemoryLayout<GaugeReading>.stride * (frozenGauges?.count ?? 0)
        if fastPaths != nil { total += FastPathObserver.retainedBytes }
        return total
    }

    private func syncGauge() { lease.set(Int64(clamping: retainedSize())) }
    private func syncGate() { gate.setEnabled(visible && capture != .frozen) }

    private func reserveRings() {
        frames.reserveFull()
        // An application may record polls or top systems without registering
        // span names. Keep the plot allocation stable from its first draw.
        frameSpans.reserveFull()
        breaches.reserveFull()
        stats.reserveFull()
    }

    @discardableResult
    public func withHostSpanTable(_ table: HostSpanTable) -> Self {
        setHostSpanTable(table)
        return self
    }

    public func setHostSpanTable(_ table: HostSpanTable) {
        withLock {
            guard hostSpans.setTable(table) else { return }
            lastAttribution = nil
            drawnAttribution = nil
            frameSpans = MonitorRing(capacity: 180)
            if visible { frameSpans.reserveFull() }
            exportRing.clear(visible: visible)
            heldPeak?.hostSpans = nil
            heldPeak?.frame = nil
            heldPeak?.topSystem = nil
            syncGauge()
        }
    }

    public func setExportRecording(_ active: Bool) {
        withLock {
            if active && visible { reserveRings() }
            exportRing.setRecording(active, visible: visible, frozen: capture == .frozen, capacity: config.exportCapacity)
            syncGauge()
        }
    }

    public func releaseExportRing() {
        withLock {
            exportRing = .inactive
            hostSpans.releaseScratch()
            if !visible && capture != .frozen {
                fastPaths = nil
                gpuMeta = nil
            }
            syncGauge()
        }
    }

    private func resetTrackers() {
        attempt.reset()
        hostSpans.reset()
        activity.reset()
    }

    private func freeze(at: Double) {
        fastPaths?.freeze()
        capture = .frozen
        frozenAt = at
        frozenGauges = gaugeBreakdown()
    }

    public func setVisible(_ enabled: Bool) {
        withLock {
            guard visible != enabled else { return }
            visible = enabled
            if capture != .frozen {
                fastPaths?.resetLive()
                if visible { resetTrackers() }
            }
            if visible {
                _ = exportRing.materialize()
                reserveRings()
                syncGauge()
            } else if capture != .frozen {
                exportRing.hideUnfrozen()
                syncGauge()
            }
            syncGate()
        }
    }

    public func observe(_ event: FrameObservation) {
        withLock {
            guard capture != .frozen else { return }
            switch event {
            case .stage(let stage):
                if let post = attempt.onStage(stage) {
                    recordPostFrameA11y(seq: post.seq, duration: post.duration)
                }
                hostSpans.onStage(stage)
            case .interrupted:
                attempt.onInterrupted()
                hostSpans.onInterrupted()
            case .fastPaths(let sample):
                if fastPaths == nil { fastPaths = FastPathObserver() }
                fastPaths?.observe(sample)
                syncGauge()
            case .gpuMeta(let meta):
                gpuMeta = meta
                syncGauge()
            case .gpuTime(let completed):
                exportRing.activeRing?.backfillGpuUs(seq: completed.seq, gpuUs: completed.gpuUs)
                if heldPeak?.sample.seq == completed.seq { heldPeak?.frame?.setGpuUs(completed.gpuUs) }
            case .encoded(let encoded):
                if let hz = encoded.refreshHz, hz.isFinite && hz > 0 { lastRefreshHz = hz }
                accept(at: encoded.at, seq: encoded.seq, outcome: encoded.outcome,
                       updateMs: encoded.updateMs, encodeMs: encoded.encodeMs,
                       inputToFrame: encoded.inputToFrame, cache: encoded.cacheCounts, gpuStats: encoded.gpuStats)
            }
        }
    }

    public func control(_ command: Control, at: Double) {
        withLock {
            switch command {
            case .arm, .resume:
                if capture == .frozen {
                    resetTrackers()
                    exportRing.unfreeze(visible: visible)
                    frozenAt = nil
                    frozenGauges = nil
                }
                fastPaths?.resetLive()
                capture = command == .arm ? .armedTrigger : .live
            case .freeze:
                if capture != .frozen { freeze(at: at) }
            case .clear:
                resetTrackers()
                lastAttribution = nil
                drawnAttribution = nil
                frameSpans.clear()
                exportRing.clear(visible: visible)
                epoch = nil
                latency.clear()
                frames.clear()
                breaches.clear()
                heldPeak = nil
                stats.clear()
                appCaches = AppCaches()
                if capture == .frozen {
                    fastPaths = nil
                    freeze(at: at)
                } else { fastPaths?.resetLive() }
            }
            syncGate()
            syncGauge()
        }
    }

    public func rest(at: Double) {
        withLock {
            if capture != .frozen { activity.onRest(at: at) }
        }
    }

    public func surface(at: Double, totals: SurfaceCounts) {
        withLock {
            if capture != .frozen { activity.onSurface(at: at, totals: totals) }
        }
    }

    public func recordCache(_ slot: Int, counts: CacheCounts) {
        withLock {
            guard visible && capture != .frozen else { return }
            appCaches[slot] = appCaches[slot].saturatingAdd(counts)
        }
    }

    public func snapshot(at: Double) -> WindowSnapshot {
        withLock { snapshotUnlocked(at: frozenAt ?? at) }
    }

    func panelSnapshot(at: Double) -> WindowSnapshot {
        withLock { snapshotUnlocked(at: frozenAt ?? at, includeInputs: true) }
    }

    private func snapshotUnlocked(at: Double, includeInputs: Bool = false) -> WindowSnapshot {
        let peak = heldPeak.flatMap { at < $0.expiresAt ? $0.sample : nil }
        return WindowSnapshot(
            capture: capture, activity: activity.classify(now: at, config: config),
            latency: latency, frames: FrameHistory(values: frames), recentBreaches: FrameHistory(values: breaches),
            heldPeak: peak, heldPeakHostSpans: peak == nil ? nil : heldPeak?.hostSpans,
            lastDrawnHostAttribution: drawnAttribution, displayHz: lastRefreshHz, retainedSpans: frameSpans,
            meanStages: stats.meanStages, dominantBreachStage: stats.dominantBreachStage,
            eligibleStageFrames: stats.eligibleCount, cacheSummary: stats.cacheSummary,
            fastPaths: capture == .frozen ? fastPaths?.frozenReport : fastPaths?.liveReport,
            epoch: epoch, meanAllocBytes: stats.meanAllocBytes, inputToFrameP95: includeInputs ? stats.inputToFrameP95 : nil,
            appCaches: appCaches, minimumSamples: config.minimumSamples
        )
    }

    func exportSource(at: Double) -> MonitorExportSource {
        withLock {
            let time = frozenAt ?? at
            let snapshot = snapshotUnlocked(at: time, includeInputs: true)
            let ring = exportRing.readable
            return MonitorExportSource(
                snapshot: snapshot, config: config, epoch: epoch, frozenAt: frozenAt,
                gauges: frozenGauges ?? gaugeBreakdown(), hostSpanTable: hostSpans.table,
                meanAllocBytes: snapshot.meanAllocBytes, inputToFrameP95: snapshot.inputToFrameP95,
                appCache: appCaches.total, frames: ring?.frames() ?? [],
                capacity: ring?.capacity ?? config.exportCapacity, outcomeCounts: ring?.outcomeCounts ?? [0, 0, 0],
                omittedQuietAttempts: ring?.omittedQuietAttempts ?? 0,
                hostUnavailableCount: ring?.hostUnavailableCount ?? 0,
                heldPeak: snapshot.heldPeak == nil ? nil : heldPeak?.frame,
                heldPeakTopSystem: heldPeak?.topSystem, topSystemNames: ring?.topSystems ?? [], gpuMeta: gpuMeta
            )
        }
    }

    /// Direct observation for embedders which lack one or both timing values.
    public func observeEncoded(at: Double, seq: UInt64, outcome: FrameOutcome,
                               updateMs: Double?, encodeMs: Double?, inputToFrame: Duration? = nil,
                               cache: FrameCacheCounts? = nil, gpuStats: FrameGpuStats? = nil) {
        _ = acceptForPanel(at: at, seq: seq, outcome: outcome, updateMs: updateMs, encodeMs: encodeMs,
                           inputToFrame: inputToFrame, cache: cache, gpuStats: gpuStats)
    }

    /// One lock protects the trigger transition and the sample that caused
    /// it. The observer can publish a live bar without reading a full snapshot.
    func acceptForPanel(at: Double, seq: UInt64, outcome: FrameOutcome, updateMs: Double?, encodeMs: Double?,
                        inputToFrame: Duration?, cache: FrameCacheCounts?,
                        gpuStats: FrameGpuStats? = nil, refreshHz: Double? = nil) -> (froze: Bool, frame: FrameSample?)? {
        withLock {
            guard capture != .frozen else { return nil }
            if let refreshHz, refreshHz.isFinite && refreshHz > 0 { lastRefreshHz = refreshHz }
            accept(at: at, seq: seq, outcome: outcome, updateMs: updateMs, encodeMs: encodeMs,
                   inputToFrame: inputToFrame, cache: cache, gpuStats: gpuStats)
            return (capture == .frozen, outcome == .drawn ? frames.last : nil)
        }
    }

    /// Runs under the monitor lock. Only the latest draw owns the current
    /// latency slot, but a delayed event can still address the export ring
    /// or a held peak by its original attempt sequence.
    private func recordPostFrameA11y(seq: UInt64?, duration: Duration) {
        var updated: FrameSample?
        var newlyBreached = false
        var breached = false
        if var sample = frames.last, seq == nil || seq == sample.seq {
            sample.addA11y(duration)
            if let previous = sample.work {
                let work = previous + duration
                breached = work >= config.workBudget
                newlyBreached = breached && previous < config.workBudget
                sample.work = work
                latency.replaceLatest(work)
                sample.rollingP995 = latency.quantile(.p995)
                stats.addLatestStage(.a11y, duration: duration, nowBreached: breached)
            }
            frames.replaceNewest(sample)
            updated = sample
        }
        let target = updated?.seq ?? seq
        let trigger = newlyBreached && capture == .armedTrigger
        let ring = exportRing.activeRing
        let exported = ring?.backfillStage(seq: target, stage: .a11y, duration: duration,
                                           work: updated?.work, breached: breached, triggerHit: trigger)
        guard let target else { return }
        if var last = breaches.last, last.seq == target {
            if let updated { last = updated } else { last.addA11y(duration) }
            breaches.replaceNewest(last)
        } else if newlyBreached, let updated {
            breaches.push(updated)
            syncGauge()
        }
        if var peak = heldPeak, peak.sample.seq == target {
            if let updated { peak.sample = updated } else { peak.sample.addA11y(duration) }
            peak.frame?.addStage(.a11y, duration: duration, work: updated?.work,
                                 breached: breached, triggerHit: trigger)
            heldPeak = peak
        } else if let updated, let work = updated.work,
                  heldPeak == nil || updated.at >= heldPeak!.expiresAt || work >= (heldPeak?.sample.work ?? .zero) {
            let spans = frameSpans.last { $0.0 == target }?.1
            heldPeak = HeldPeak(sample: updated, frame: exported, topSystem: spans?.topSystem,
                                hostSpans: spans, expiresAt: updated.at + config.peakHold.monitorSeconds)
        }
        if trigger, let updated {
            freeze(at: updated.at)
            syncGate()
        }
    }

    private func accept(at: Double, seq: UInt64, outcome: FrameOutcome,
                        updateMs: Double?, encodeMs: Double?, inputToFrame: Duration?, cache: FrameCacheCounts?,
                        gpuStats: FrameGpuStats?) {
        if epoch == nil { epoch = at }
        activity.onOutcome(at: at, outcome: outcome)
        let (stages, traffic) = attempt.takeForEncoded(seq)
        let host = hostSpans.takeForEncoded(seq)
        lastAttribution = host
        let work = outcome == .drawn ? frameWork(updateMs, encodeMs) : nil
        let breached = work.map { $0 >= config.workBudget } ?? false
        let triggered = capture == .armedTrigger && breached
        let recorded = exportRing.materialize()?.recordAttempt(AttemptRecord(
            seq: seq, epoch: epoch ?? at, at: at, outcome: outcome, work: work, stages: stages, hostAttr: host,
            inputToFrame: inputToFrame, uiAlloc: traffic, gpuStats: gpuStats, breached: breached, triggerHit: triggered,
            quietThresholdUs: config.quietAttemptThresholdUs
        ))
        guard outcome == .drawn else {
            if recorded != nil { syncGauge() }
            return
        }
        var rolling: BinRange?
        if let work {
            latency.push(work)
            stats.push(stages: stages, cache: cache, inputToFrame: inputToFrame, uiAllocBytes: traffic?.bytes,
                       breached: breached)
            rolling = latency.quantile(.p995)
        }
        let sample = FrameSample(seq: seq, at: at, work: work, stages: stages, inputToFrame: inputToFrame,
                                 uiAlloc: traffic, cache: cache, rollingP995: rolling)
        drawnAttribution = host
        let drawnSpans: HostSpanSummary?
        if case .available(let summary) = host { drawnSpans = summary }
        else { drawnSpans = nil }
        frames.push(sample)
        if drawnSpans != nil || hostSpans.table.count > 0 { frameSpans.push((seq, drawnSpans)) }
        if breached { breaches.push(sample) }
        if let work, heldPeak == nil || at >= heldPeak!.expiresAt || work >= (heldPeak?.sample.work ?? .zero) {
            heldPeak = HeldPeak(sample: sample, frame: recorded, topSystem: drawnSpans?.topSystem,
                                hostSpans: drawnSpans,
                                expiresAt: at + config.peakHold.monitorSeconds)
        }
        if triggered {
            freeze(at: at)
            syncGate()
        }
        syncGauge()
    }
}

private func frameWork(_ updateMs: Double?, _ encodeMs: Double?) -> Duration? {
    guard let updateMs, let encodeMs, updateMs >= 0, encodeMs >= 0 else { return nil }
    let seconds = (updateMs + encodeMs) / 1_000
    guard seconds.isFinite, seconds < Double(UInt64.max) else { return nil }
    let whole = UInt64(seconds)
    return .seconds(whole) + .nanoseconds(monitorNanos(seconds - Double(whole)))
}

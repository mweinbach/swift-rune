import Rune

public let memorySampleInterval: Duration = .seconds(1)
let liveChartPace: Duration = .milliseconds(33)
private let commonOrigin = monitorNow()
public func launchOrigin() -> Double { commonOrigin }

enum LiveChartPace: Equatable {
    case idle
    case paced(lastBump: Double)
    case pending(lastBump: Double)
}

enum LiveChartEvent: Equatable {
    case barPushed(now: Double, immediate: Bool)
    case publishFlush(now: Double)
    case reset
}

func stepLiveChartPace(_ state: inout LiveChartPace, _ event: LiveChartEvent) -> Bool {
    switch (state, event) {
    case (_, .reset):
        state = .idle
    case (.idle, .barPushed(let now, _)), (.pending, .publishFlush(let now)):
        state = .paced(lastBump: now)
    case let (.paced(last), .barPushed(now, immediate)), let (.pending(last), .barPushed(now, immediate)):
        guard immediate || elapsedNanos(last, now) >= liveChartPace.monitorNanoseconds else {
            state = .pending(lastBump: last)
            return false
        }
        state = .paced(lastBump: now)
    case (_, .publishFlush): return false
    }
    return true
}

/// Read-only point-in-time projection for custom panel views.
public struct WindowMonitorSnapshot: Sendable {
    public let snapshot: WindowSnapshot
    public let origin: Double
    public let monitor: WindowMonitor
    public let ceilMs: Float
    public let lastHostAttribution: HostAttribution?
    public let hostSpanTable: HostSpanTable
    public var config: MonitorConfig { monitor.config }
    public var fastPaths: FastPathsReport? { snapshot.fastPaths }
    public func atMs(_ instant: Double) -> Double { panelOffsetMs(instant, origin: origin) }

    public var recentHostSpans: [PerfSpanEntry] {
        guard case .available(let summary) = monitor.lastDrawnHostAttribution ?? lastHostAttribution else { return [] }
        return PerfSpanEntry.fromHostSummary(summary, table: hostSpanTable)
    }
}

/// A window owns one observer. It does not retain the panel state, allowing
/// the app's observation callback to outlive closing or replacing the panel.
public final class PerfObserverHandle {
    let monitor: WindowMonitor
    var origin = commonOrigin
    var ring = LiveRing()
    var ceilState: CeilState
    private var pace = LiveChartPace.idle
    private var waker: Waker?
    private var readCount = 0
    private var observing = false
    var ignoreUnpromptedDraw = false
    var rawGen: UInt64 = 0
    let chartRevision = ShapeRevision()

    // A panel may be mounted in both full layouts. Each dock owns independent
    // passive geometry so the last view rendered cannot resize its sibling.
    private let stageLayers = [StageShapes(), StageShapes()]
    func stageShapes(_ layout: PerfLayout) -> StageShapes {
        stageLayers[layout.isRight ? 1 : 0]
    }

    private let memoryLayers = [MemoryShapes(), MemoryShapes()]
    func memoryShapes(_ layout: PerfLayout) -> MemoryShapes {
        memoryLayers[layout.isRight ? 1 : 0]
    }
    var drawnGen: UInt64 { chartRevision.get() }

    init(_ monitor: WindowMonitor) {
        self.monitor = monitor
        self.ceilState = CeilState(budgetMs: Float(monitor.config.workBudget.panelMs))
    }

    public var gate: FrameGate { monitor.gate }
    public var hostSpans: HostSpanHandle { monitor.hostSpans }
    public var launchOrigin: Double { origin }
    var budgetMs: Float { Float(monitor.config.workBudget.panelMs) }

    public func setWaker(_ waker: Waker?) {
        if !observing && readCount == 0 { self.waker = waker }
    }

    public func windowSnapshot(at: Double) -> WindowMonitorSnapshot? {
        guard !observing else { return nil }
        return WindowMonitorSnapshot(snapshot: monitor.snapshot(at: at), origin: origin, monitor: monitor,
                                     ceilMs: ceilState.rungMs, lastHostAttribution: monitor.lastHostAttribution,
                                     hostSpanTable: monitor.hostSpanTable)
    }

    public func withWindowSnapshot<T>(at: Double, _ body: (WindowSnapshot, Double) throws -> T) rethrows -> T? {
        guard !observing else { return nil }
        readCount += 1
        defer { readCount -= 1 }
        return try body(monitor.snapshot(at: at), origin)
    }

    public var displayHz: Double? { observing ? nil : monitor.displayHz }
    public var lastHostAttribution: HostAttribution? { observing ? nil : monitor.lastHostAttribution }
    public var hostSpanTable: HostSpanTable { monitor.hostSpanTable }
    public var recentHostSpans: [PerfSpanEntry] {
        guard case .available(let summary) = monitor.lastDrawnHostAttribution ?? lastHostAttribution else { return [] }
        return PerfSpanEntry.fromHostSummary(summary, table: hostSpanTable)
    }

    func resetLiveChartPace() {
        if stepLiveChartPace(&pace, .reset) { chartRevision.bump() }
    }

    func flushLiveChartPace(at now: Double) {
        if stepLiveChartPace(&pace, .publishFlush(now: now)) { chartRevision.bump() }
    }

    public func observe(_ event: FrameObservation) {
        guard !observing && readCount == 0 else { return }
        if case let .encoded(frame) = event {
            observeEncoded(at: frame.at, seq: frame.seq, outcome: frame.outcome,
                           updateMs: frame.updateMs, encodeMs: frame.encodeMs,
                           inputToFrame: frame.inputToFrame, cache: frame.cacheCounts, gpuStats: frame.gpuStats,
                           refreshHz: frame.refreshHz)
        } else {
            observing = true
            monitor.observe(event)
            observing = false
        }
    }

    func observeEncoded(at: Double, seq: UInt64, outcome: FrameOutcome,
                        updateMs: Double?, encodeMs: Double?, inputToFrame: Duration? = nil,
                        cache: FrameCacheCounts? = nil, gpuStats: FrameGpuStats? = nil, refreshHz: Double? = nil) {
        guard !observing && readCount == 0 else { return }
        observing = true
        let sample = monitor.acceptForPanel(at: at, seq: seq, outcome: outcome, updateMs: updateMs,
                                            encodeMs: encodeMs, inputToFrame: inputToFrame, cache: cache,
                                            gpuStats: gpuStats, refreshHz: refreshHz)
        let wake: Waker?
        if let sample {
            wake = finishEncoded(at: at, drew: outcome == .drawn, hasInput: inputToFrame != nil,
                                 froze: sample.froze, frame: sample.frame)
        } else {
            stepCeil(&ceilState, .frozen)
            wake = nil
        }
        observing = false
        // Reentrant reads and follow-up observations can only see a complete frame.
        wake?.wake()
    }

    private func finishEncoded(at: Double, drew: Bool, hasInput: Bool,
                               froze: Bool, frame: FrameSample?) -> Waker? {
        let previous = ceilState.rungMs
        let quietSelfDraw = ignoreUnpromptedDraw && !hasInput && !froze
        var breached = false
        if drew, let frame {
            let bar = LiveBar(sample: frame)
            let budget = budgetMs
            breached = bar.workMsPos.map { $0 > budget || $0 > previous } ?? false
            if !quietSelfDraw || breached {
                ring.push(bar)
                let raw = ring.rawCeilRung(budgetMs: budget, latestP995: bar.p995MsOpt)
                stepCeil(&ceilState, .sample(rawRung: raw, now: at))
                let immediate = froze || ceilState.rungMs != previous || breached
                if stepLiveChartPace(&pace, .barPushed(now: at, immediate: immediate)) {
                    chartRevision.bump()
                }
            }
        }
        let rose = ceilState.rungMs > previous
        if ignoreUnpromptedDraw {
            if drew {
                ignoreUnpromptedDraw = false
                if quietSelfDraw && !rose && !breached { return nil }
            } else if !hasInput {
                return nil
            }
        }
        rawGen &+= 1
        return froze || rose || breached ? waker : nil
    }
}

/// Process data shared by all panels. Only a visible, live panel can request
/// sampling work, and all windows share one rate limit.
public final class PerfProcessFeed {
    public let sampler: ProcessSampler
    public var history = ProcessHistory()
    public private(set) var origin = commonOrigin
    public private(set) var revision: UInt64 = 0
    public var activeLeases: Int { sampler.activeLeases }
    private var lastSampleAt: Double?
    private var lastRequestAt: Double?
    private var automatic = true

    public init(sampler: ProcessSampler = .init()) { self.sampler = sampler }

    static func manual() -> PerfProcessFeed {
        let feed = PerfProcessFeed()
        feed.automatic = false
        return feed
    }

    @discardableResult
    public func withOrigin(_ origin: Double) -> Self {
        self.origin = origin
        return self
    }

    @discardableResult
    public func pushSample(_ sample: MemorySample) -> Bool {
        if let lastSampleAt, sample.at <= lastSampleAt { return false }
        lastSampleAt = sample.at
        history.push(sample)
        revision &+= 1
        return true
    }

    @discardableResult
    public func ingestLatest() -> Bool {
        guard let sample = sampler.latest else { return false }
        return pushSample(sample)
    }

    @discardableResult
    public func requestIfDue(_ lease: SamplingLease, now: Double) -> Bool {
        guard ProcessStatus.initial != .unsupported && automatic else { return false }
        if let lastRequestAt, elapsedNanos(lastRequestAt, now) < memorySampleInterval.monitorNanoseconds { return false }
        lastRequestAt = now
        lease.request()
        return true
    }

    public func recordRestReclaim(at: Double, beforeRss: UInt64, afterRss: UInt64) {
        history.recordRestReclaim(at: at, beforeRss: beforeRss, afterRss: afterRss)
        revision &+= 1
    }

    public func clear() {
        history.clear()
        lastSampleAt = nil
        lastRequestAt = nil
        revision &+= 1
    }

    public var metrics: ProcessMetrics { .fromHistory(history, origin: origin, revision: revision) }
}

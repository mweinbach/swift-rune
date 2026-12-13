import Rune

public let perfWakeKey = WakeKey(0x7065_7266_5f77_616b)

/// A poll can replace or cancel an existing wake without publishing anything.
/// Apply the outcome even when `changed` is false.
public struct PanelPollOutcome: Equatable, Sendable {
    public var changed: Bool
    public var wakeAt: Double?
    public var cancelWake: Bool

    public init(changed: Bool = false, wakeAt: Double? = nil, cancelWake: Bool = false) {
        self.changed = changed
        self.wakeAt = wakeAt
        self.cancelWake = cancelWake
    }

    @discardableResult
    public func applyTx(_ tx: inout Tx) -> Bool {
        if let wakeAt { tx.wakeAtKey(perfWakeKey, wakeAt) }
        else if cancelWake { tx.cancelWake(perfWakeKey) }
        return changed
    }
}

/// Cached controls route through one slot per panel. A new view can update
/// its callback without rebuilding the memoized button subtrees.
final class PanelActionSink {
    private var callback: Any?

    func set<State>(_ body: @escaping (inout State, PerfAction, inout Tx) -> Void) {
        callback = body
    }

    func dispatch<State>(_ state: inout State, _ action: PerfAction, _ tx: inout Tx) {
        // Copy before invoking. A handler may close the panel or replace itself.
        let body = callback as? (inout State, PerfAction, inout Tx) -> Void
        body?(&state, action, &tx)
    }

    func clear() { callback = nil }
}

/// Per-window controls and publication state. Use one feed for the process and
/// register `observer` with the window's gated frame observation hook.
public final class PerfPanelState {
    let actionSink = PanelActionSink()
    public let observer: PerfObserverHandle
    public private(set) var lifecycle = PanelLifecycle()
    public private(set) var fastPaths: FastPathsReport?
    private(set) var publishedHostSpans: PublishedHostSpans?
    private var lease: SamplingLease?
    private var cancelPending = false
    public var layout: PerfLayout = .bottomTape
    public var stageMode: StageMode = .avg

    public init(_ config: MonitorConfig) throws(ConfigError) {
        observer = PerfObserverHandle(try WindowMonitor(config))
    }

    public convenience init() {
        // The default work budget, minimum sample count and rates are valid.
        try! self.init(.init())
    }

    deinit {
        actionSink.clear()
        lease = nil
        observer.monitor.setVisible(false)
    }

    @discardableResult
    public func withLayout(_ layout: PerfLayout) -> Self {
        self.layout = layout
        return self
    }

    @discardableResult
    public func withHostSpanTable(_ table: HostSpanTable) -> Self {
        observer.monitor.setHostSpanTable(table)
        return self
    }

    @discardableResult
    public func withOrigin(_ origin: Double) -> Self {
        observer.origin = origin
        return self
    }

    public var gate: FrameGate { observer.gate }
    public var hostSpans: HostSpanHandle { observer.hostSpans }
    public var hasActiveLease: Bool { lease != nil }

    public var isVisible: Bool {
        if case .hidden = lifecycle { return false }
        return true
    }

    public var isWarming: Bool {
        if case .visible(_, _, let phase, _, _) = lifecycle { return phase.isWarming }
        return false
    }

    public var isSteady: Bool {
        if case .visible(_, _, let phase, _, _) = lifecycle { return phase.isSteady }
        return false
    }

    public var isFrozen: Bool {
        if case .seeded(let snapshot, _) = lifecycle { return snapshot.window.capture == .frozen }
        return observer.monitor.frozenInstant != nil
    }

    var allowsLiveBars: Bool {
        if case .visible = lifecycle { return !isFrozen }
        return false
    }

    public var pubRev: UInt64 { lifecycle.publication }
    public var ceilMs: Float { observer.ceilState.rungMs }
    public var liveRingBars: [LiveBar] { observer.ring.toArray() }

    /// Reuses a scratch ring so polling a live chart does not retain its producer buffer.
    public func copyLiveRingInto(_ destination: inout LiveRing) {
        observer.ring.copyInto(&destination)
    }

    public var isSeeded: Bool {
        if case .seeded = lifecycle { return true }
        return false
    }

    public var launchOrigin: Double { observer.launchOrigin }
    public var displayHz: Double? { isSeeded ? nil : observer.displayHz }

    public func windowSnapshot(at: Double) -> WindowMonitorSnapshot? {
        isSeeded ? nil : observer.windowSnapshot(at: at)
    }

    public func withWindowSnapshot<T>(at: Double, _ body: (WindowSnapshot, Double) throws -> T) rethrows -> T? {
        guard !isSeeded else { return nil }
        return try observer.withWindowSnapshot(at: at, body)
    }

    public var lastHostAttribution: HostAttribution? { isSeeded ? nil : observer.lastHostAttribution }
    public var recentHostSpans: [PerfSpanEntry] { isSeeded ? [] : observer.recentHostSpans }

    public var snapshot: PanelSnapshot? {
        switch lifecycle {
        case .hidden(let retained, _, _): retained
        case .visible(_, _, let published, _, _): published.snapshot
        case .seeded(let snapshot, _): snapshot
        }
    }

    public func setExportRecording(_ active: Bool) { observer.monitor.setExportRecording(active) }
    public func releaseExportRing() { observer.monitor.releaseExportRing() }

    public func show(_ feed: PerfProcessFeed, now: Double, clock: Double) -> PanelPollOutcome {
        pollDisplayed(true, feed: feed, now: now, clock: clock, appChanged: true)
    }

    public func setVisible(_ visible: Bool, feed: PerfProcessFeed, now: Double, clock: Double) -> PanelPollOutcome {
        if visible { return show(feed, now: now, clock: clock) }
        let changed = isVisible
        hide(feed.history)
        return .init(changed: changed, cancelWake: takeCancelWake())
    }

    public func hide(_ history: ProcessHistory? = nil) {
        actionSink.clear()
        applyTransition(.hide(fallbackHistory: history))
    }

    public func close() {
        actionSink.clear()
        fastPaths = nil
        publishedHostSpans = nil
        applyTransition(.close)
    }

    public func poll(_ feed: PerfProcessFeed, tx: inout Tx, now: Double, appChanged: Bool) -> Bool {
        pollWithClock(feed, now: now, clock: tx.clock, appChanged: appChanged).applyTx(&tx)
    }

    public func pollWithClock(_ feed: PerfProcessFeed, now: Double, clock: Double,
                              appChanged: Bool) -> PanelPollOutcome {
        pollDisplayed(isVisible, feed: feed, now: now, clock: clock, appChanged: appChanged)
    }

    private func pollDisplayed(_ displayed: Bool, feed: PerfProcessFeed, now: Double, clock: Double,
                               appChanged: Bool) -> PanelPollOutcome {
        guard !isSeeded else { return .init() }
        var outcome = PanelPollOutcome(cancelWake: takeCancelWake())
        if !displayed && !isVisible { return outcome }
        let capture = observer.monitor.captureState
        if capture != .frozen, let lease {
            feed.ingestLatest()
            feed.requestIfDue(lease, now: now)
        }

        let needsFallback: Bool
        switch lifecycle {
        case .visible(.live, _, _, _, _): needsFallback = capture == .frozen
        case .hidden(let retained, let history, _):
            needsFallback = capture == .frozen && displayed && (retained == nil || history == nil)
        default: needsFallback = false
        }
        let event = PanelEvent.poll(displayed: displayed, appChanged: appChanged, clock: clock, now: now,
                                    capture: capture, rawGen: observer.rawGen, ceilMs: ceilMs, procRev: feed.revision,
                                    fallbackProcess: needsFallback ? feed.metrics : nil,
                                    fallbackHistory: needsFallback ? feed.history : nil)
        for effect in stepLifecycle(&lifecycle, event) {
            switch effect {
            case .acquireLease where lease == nil:
                let acquired = feed.sampler.subscribe()
                feed.requestIfDue(acquired, now: now)
                lease = acquired
            case let .publish(nextWinRev, hasNewWin, settleDue, onlySettle, selfOnlyDraw):
                let process: ProcessMetrics
                if case .visible(.frozen(let retained, _), _, _, _, _) = lifecycle {
                    process = retained
                } else {
                    process = feed.metrics
                }
                let next = projectLiveSnapshot(observer.monitor, at: now, origin: observer.origin,
                                           winRevision: nextWinRev, ceilMs: ceilMs, process: process)
                let result: PanelEvent
                if onlySettle && snapshot?.window.activity == next.window.activity {
                    result = .settleNoChange
                } else {
                    let published = observer.monitor.snapshot(at: now)
                    fastPaths = published.fastPaths
                    publishedHostSpans = PublishedHostSpans(observer.monitor, snapshot: published)
                    observer.flushLiveChartPace(at: now)
                    outcome.changed = true
                    result = .published(snapshot: next, now: now, clock: clock, rawGen: observer.rawGen,
                                        winRev: nextWinRev, hasNewWin: hasNewWin, settleDue: settleDue,
                                        selfOnlyDraw: selfOnlyDraw)
                }
                for post in stepLifecycle(&lifecycle, result) {
                    applyCommon(post, outcome: &outcome, polling: true)
                }
            default: applyCommon(effect, at: now, outcome: &outcome, polling: true)
            }
        }
        return outcome
    }

    public func onRest(at: Double) {
        applyTransition(.rest, at: at)
    }

    public func onRest(at: Double, tx: inout Tx) {
        onRest(at: at)
        if takeCancelWake() { tx.cancelWake(perfWakeKey) }
    }

    public func surface(at: Double, totals: SurfaceCounts) { observer.monitor.surface(at: at, totals: totals) }
    public func recordCache(_ slot: Int, counts: CacheCounts) { observer.monitor.recordCache(slot, counts: counts) }

    public func control(_ command: Control, at: Double, feed: PerfProcessFeed) {
        observer.monitor.control(command, at: at)
        if command == .clear {
            observer.ring.clear()
            stepCeil(&observer.ceilState, .clear(baseCeil: baseCeilForBudget(observer.budgetMs)))
        }
        if command == .clear || command == .resume { observer.resetLiveChartPace() }
        observer.rawGen &+= 1
        let current = observer.monitor.snapshot(at: at)
        fastPaths = current.fastPaths
        publishedHostSpans = PublishedHostSpans(observer.monitor, snapshot: current)
        let enteringFrozen: Bool
        if case .visible(.live, _, _, _, _) = lifecycle {
            enteringFrozen = current.capture == .frozen
        } else {
            enteringFrozen = false
        }
        let fallback = enteringFrozen ? feed.metrics : nil
        var frozen: PanelSnapshot?
        if current.capture == .frozen,
           case .visible(let lease, _, let published, _, let counters) = lifecycle {
            let process = lease.retainedProcess ?? published.frozenProcess(fallback)
            frozen = projectLiveSnapshot(observer.monitor, at: at, origin: observer.origin,
                                         winRevision: counters.winRev &+ 1, ceilMs: ceilMs, process: process)
        }
        applyTransition(.controlApplied(captureAfter: current.capture,
                                        fallbackProcess: fallback,
                                        fallbackHistory: enteringFrozen ? feed.history : nil),
                        at: at, feed: feed, frozen: frozen)
    }

    /// Returns copy and export actions to the app for platform-specific handling.
    @discardableResult
    public func applyAction(_ action: PerfAction, at: Double, feed: PerfProcessFeed) -> PerfAction? {
        switch action {
        case .setLayout(let layout): self.layout = layout
        case .setStageMode(let mode): stageMode = mode
        case .control(let command): control(command, at: at, feed: feed)
        case .close: close()
        case .copySummary, .exportTrace: return action
        }
        return nil
    }

    public func installSeeded(_ snapshot: PanelSnapshot, fastPaths: FastPathsReport? = nil) {
        self.fastPaths = fastPaths
        publishedHostSpans = nil
        applyTransition(.installSeeded(snapshot))
    }

    public func captureExport(meta: ExportMeta = .init(), feed: PerfProcessFeed) -> CaptureExport {
        captureExport(at: monitorNow(), meta: meta, feed: feed)
    }

    public func captureExport(at: Double, meta: ExportMeta = .init(), feed: PerfProcessFeed) -> CaptureExport {
        let retained: ProcessHistory?
        switch lifecycle {
        case .visible(.frozen(_, let history), _, _, _, _), .hidden(_, let history, _): retained = history
        default: retained = nil
        }
        let history = retained ?? feed.history
        let status: ProcessStatus = ProcessStatus.initial == .unsupported
            ? .unsupported : history.samples.isEmpty ? .waiting : .available
        return observer.monitor.captureExport(at: at, meta: meta, process: history, processStatus: status.rawValue)
    }

    private func takeCancelWake() -> Bool {
        defer { cancelPending = false }
        return cancelPending
    }

    private func applyTransition(_ event: PanelEvent, at: Double? = nil, feed: PerfProcessFeed? = nil,
                                 frozen: PanelSnapshot? = nil) {
        var ignored = PanelPollOutcome()
        for effect in stepLifecycle(&lifecycle, event, frozenSnapshot: frozen, at: at ?? 0, rawGen: observer.rawGen) {
            if case .acquireLease = effect, lease == nil, let feed {
                lease = feed.sampler.subscribe()
            } else {
                applyCommon(effect, at: at, outcome: &ignored, polling: false)
            }
        }
    }

    private func applyCommon(_ effect: PanelEffect, at: Double? = nil,
                             outcome: inout PanelPollOutcome, polling: Bool) {
        switch effect {
        case .setGateVisible(let visible):
            observer.monitor.setVisible(visible)
            if !visible { observer.ignoreUnpromptedDraw = false }
        case .dropLease:
            lease = nil
            observer.ignoreUnpromptedDraw = false
        case .noteRest:
            if let at { observer.monitor.rest(at: at) }
        case .wakeAt(let due) where polling:
            outcome.wakeAt = due
            outcome.cancelWake = false
        case .cancelWake:
            if !polling { cancelPending = true }
            else if outcome.wakeAt == nil { outcome.cancelWake = true }
        case .suppressNextSelfDraw where polling:
            observer.ignoreUnpromptedDraw = true
        default: break
        }
    }
}

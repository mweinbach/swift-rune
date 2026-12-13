import Foundation
import RuneMotion
import RunePerf
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif os(Android)
import Android
#elseif os(Windows)
import CRuneWin32
#endif

// MARK: - Frame Outcome, Encoded & Reports (frame/encoded.rs)

/// Whether a frame actually encoded GPU/CPU draw work, had nothing dirty, or was skipped.
public enum FrameOutcome: String, Sendable, Equatable, Codable {
    case drawn
    case unchanged
    case skipped
}

/// Telemetry reported after encoding or presenting a frame (`rune::FrameEncoded`).
public struct FrameEncoded: Sendable, Equatable, Codable {
    public var at: Double
    /// When the live window's CPU present call returned (`FrameEncoded::present_returned`, `#2531`).
    public var presentReturned: Double?
    public var outcome: FrameOutcome
    public var skipped: FrameSkip?
    public var inputToFrame: Duration?
    public var cacheCounts: FrameCacheCounts?
    /// Counters collected while rendering a GPU frame, when available.
    public var gpuStats: FrameGpuStats?
    public var window: String?
    public var seq: UInt64
    public var presentsAt: Double?
    public var started: Double?
    public var refreshHz: Double?
    public var frameMs: Double
    public var updateMs: Double
    public var encodeMs: Double
    /// Whether one-shot urgent admission bypassed macOS display-link `Wait` (`FrameEncoded::urgent_admitted`, `#2567`).
    public var urgentAdmitted: Bool
    public var committed: Bool
    public var primitives: Int
    public var glyphs: Int
    public var animating: Bool
    public var compositorAnimating: Bool
    public var drawCount: Int
    public var compositorSummary: String?

    public init(
        outcome: FrameOutcome = .drawn,
        frameMs: Double = 0.0,
        updateMs: Double = 0.0,
        encodeMs: Double = 0.0,
        committed: Bool = false,
        primitives: Int = 0,
        glyphs: Int = 0,
        animating: Bool = false,
        compositorAnimating: Bool = false,
        drawCount: Int = 0,
        compositorSummary: String? = nil,
        at: Double = 0.0,
        window: String? = nil,
        seq: UInt64 = 0,
        presentsAt: Double? = nil,
        started: Double? = nil,
        refreshHz: Double? = nil,
        presentReturned: Double? = nil,
        urgentAdmitted: Bool = false,
        skipped: FrameSkip? = nil,
        inputToFrame: Duration? = nil,
        cacheCounts: FrameCacheCounts? = nil,
        gpuStats: FrameGpuStats? = nil
    ) {
        self.at = at
        self.presentReturned = presentReturned
        self.outcome = outcome
        self.skipped = skipped
        self.inputToFrame = inputToFrame
        self.cacheCounts = cacheCounts
        self.gpuStats = gpuStats
        self.window = window
        self.seq = seq
        self.presentsAt = presentsAt
        self.started = started
        self.refreshHz = refreshHz
        self.frameMs = frameMs
        self.updateMs = updateMs
        self.encodeMs = encodeMs
        self.urgentAdmitted = urgentAdmitted
        self.committed = committed
        self.primitives = primitives
        self.glyphs = glyphs
        self.animating = animating
        self.compositorAnimating = compositorAnimating
        self.drawCount = drawCount
        self.compositorSummary = compositorSummary
    }
}

/// Manages `onFrameEncoded` and `onFrameDrawn` reporting across frames (`frame::FrameReports`).
public final class FrameReports<State> {
    public var onFrameEncoded: ((FrameEncoded) -> Void)?
    public var onFrameDrawn: ((inout State, FrameEncoded, inout Tx) -> Void)?
    public var onInspectDrawn: ((Runtime<State>) -> Void)?
    /// Minimum interval between `onFrameDrawn` state updates (upstream throttles state callbacks so
    /// high-refresh loops aren't self-invalidated at 120Hz). Set to `0` for immediate delivery.
    public var drawnInterval: Double
    public var windowKey: String?
    /// Tracks per-window `seq` even when `onFrameEncoded` is nil (for `onFramePresented` / `onFrameStage`).
    public var trackSequence: Bool
    public private(set) var droppedCount: Int = 0
    public private(set) var reportCount: UInt64 = 0
    public private(set) var refreshHz: Double?

    private var pendingDrawn: FrameEncoded?
    private var lastDrawnAt: Double = -.infinity
    private var attempt: (enabled: Bool, epoch: UInt64)?
    private var lastObservationEpoch: UInt64?
    private var pendingCache: FrameCacheCounts?
    private var pendingGpuStats: FrameGpuStats?
    private var input = FrameInputLatency()
    private var observation: ObservationSlot?
    var host: HostObservability?
    var presentations: FramePresentReports?

    public init(
        onFrameEncoded: ((FrameEncoded) -> Void)? = nil,
        onFrameDrawn: ((inout State, FrameEncoded, inout Tx) -> Void)? = nil,
        onInspectDrawn: ((Runtime<State>) -> Void)? = nil,
        drawnInterval: Double = 0.1,
        windowKey: String? = nil,
        trackSequence: Bool = false,
        observation: ObservationSlot? = nil
    ) {
        self.onFrameEncoded = onFrameEncoded
        self.onFrameDrawn = onFrameDrawn
        self.onInspectDrawn = onInspectDrawn
        self.drawnInterval = max(0.0, drawnInterval)
        self.windowKey = windowKey
        self.trackSequence = trackSequence
        self.observation = observation
        self.lastObservationEpoch = observation?.gate.state().epoch
    }

    /// Creates frame reporting, also numbering frames when `trackSeq` is true (`FrameReports::with_presented_seq`).
    public static func withPresentedSeq(
        onFrameEncoded: ((FrameEncoded) -> Void)?,
        trackSeq: Bool,
        windowKey: String? = nil
    ) -> FrameReports<State> {
        FrameReports(
            onFrameEncoded: onFrameEncoded,
            windowKey: windowKey,
            trackSequence: trackSeq
        )
    }

    /// Attaches an unthrottled runtime inspection hook (`FrameReports::inspecting`).
    public func inspecting(_ drawn: ((Runtime<State>) -> Void)?) -> FrameReports<State> {
        self.onInspectDrawn = drawn
        return self
    }

    /// Whether anyone reads the reports, so a host asks only for what they need (`FrameReports::wanted`).
    private var activeEpoch: UInt64? {
        guard let observation else { return nil }
        let state = attempt ?? observation.gate.state()
        return state.enabled ? state.epoch : nil
    }

    public var wanted: Bool { onFrameEncoded != nil || activeEpoch != nil }
    public var isInactive: Bool { onFrameEncoded == nil && !trackSequence && observation == nil }

    /// The sequence number the next reported frame will carry when sequence tracking is active (`FrameReports::next_seq`).
    public var nextSeq: UInt64? {
        isInactive ? nil : reportCount
    }

    /// The last reported attempt. Absent until tracking has reported a frame.
    public var lastSeq: UInt64? {
        isInactive || reportCount == 0 ? nil : reportCount - 1
    }

    public static func withObservability(
        onFrameEncoded: ((FrameEncoded) -> Void)?,
        trackSeq: Bool,
        observation: ObservationSlot?,
        windowKey: String? = nil
    ) -> FrameReports<State> {
        FrameReports(onFrameEncoded: onFrameEncoded, windowKey: windowKey,
                     trackSequence: trackSeq, observation: observation)
    }

    public func beginAttempt(_ state: (enabled: Bool, epoch: UInt64)?) -> SavedAttempt {
        let saved = SavedAttempt(observation: attempt, cache: pendingCache, gpuStats: pendingGpuStats)
        pendingCache = nil
        pendingGpuStats = nil
        attempt = state ?? (false, 0)
        if let state {
            if onFrameEncoded == nil && (!state.enabled || lastObservationEpoch != state.epoch) {
                clearInput()
            }
            lastObservationEpoch = state.epoch
        }
        return saved
    }

    public func endAttempt(_ saved: SavedAttempt) {
        attempt = saved.observation
        pendingCache = saved.cache
        pendingGpuStats = saved.gpuStats
    }

    public func recordUnchangedNoReport(_ saved: SavedAttempt) {
        input.unchanged()
        endAttempt(saved)
    }

    public func setCacheCounts(_ counts: FrameCacheCounts) {
        if wanted { pendingCache = counts }
    }

    public func setGpuStats(_ stats: FrameGpuStats) {
        if wanted { pendingGpuStats = stats }
    }

    public var obsFastPathTarget: (epoch: UInt64, seq: UInt64)? {
        activeEpoch.map { ($0, reportCount) }
    }

    public func deliverFastPaths(_ snapshot: FrameFastPaths) {
        if activeEpoch != nil { observation?.deliverFastPaths(snapshot) }
    }

    public func deliverGpuTime(_ completed: CompletedGpuTime) {
        if activeEpoch != nil { observation?.deliverGpuTime(completed) }
    }

    public func deliverGpuMeta(_ meta: GpuMeta) {
        if activeEpoch != nil { observation?.deliverGpuMeta(meta) }
    }

    public var wantsInputClock: Bool { onFrameEncoded != nil || observation?.gate.enabled == true }

    public func noteInputDispatch(at: Double) {
        if onFrameEncoded == nil {
            guard let observation else { return }
            let state = observation.gate.state()
            if lastObservationEpoch != state.epoch {
                lastObservationEpoch = state.epoch
                clearInput()
            }
            guard state.enabled else { clearInput(); return }
        }
        input.note(at)
    }

    public func noteInputNow() {
        guard wantsInputClock else { clearInput(); return }
        noteInputDispatch(at: RuneExecutionContext.hostUptime)
    }

    public func latchInput() { input.latch() }
    public func clearInput() { input = FrameInputLatency() }

    /// Captures a timestamp only when an `onFrameEncoded` hook is present (`FrameReports::stamp`).
    public func stamp() -> Double? {
        wanted ? RuneExecutionContext.hostUptime : nil
    }

    /// Sets the display refresh carried on subsequent reports until changed (`FrameReports::set_refresh`).
    public func setRefresh(_ hz: Double?) {
        guard !isInactive else { return }
        refreshHz = hz.flatMap { ($0.isFinite && $0 > 0.0) ? $0 : nil }
    }

    /// Records a `.drawn` frame encoded at `at` (from `stamp()`), starting at `started` (`FrameReports::drawn`).
    @discardableResult
    public func drawn(at: Double?, presentsAt: Double? = nil, started: Double, updateMs: Double) -> UInt64? {
        drawnWithPresent(
            at: at,
            presentReturned: nil,
            presentsAt: presentsAt,
            started: started,
            updateMs: updateMs,
            urgentAdmitted: false
        )
    }

    /// Records a `.drawn` frame with live CPU present-return time and urgent admission flag (`FrameReports::drawn_with_present`).
    @discardableResult
    public func drawnWithPresent(
        at: Double?,
        presentReturned: Double?,
        presentsAt: Double? = nil,
        started: Double,
        updateMs: Double,
        urgentAdmitted: Bool = false
    ) -> UInt64? {
        guard !isInactive else { return nil }
        let seq = reportCount
        if wanted, let at {
            let clampedUpdate = max(0.0, updateMs)
            let encodeMs = max(0.0, max(0.0, at - started) * 1000.0 - clampedUpdate)
            record(
                FrameEncoded(
                    outcome: .drawn,
                    frameMs: clampedUpdate + encodeMs,
                    updateMs: clampedUpdate,
                    encodeMs: encodeMs,
                    at: at,
                    window: windowKey,
                    seq: seq,
                    presentsAt: presentsAt,
                    started: started,
                    refreshHz: refreshHz,
                    presentReturned: presentReturned,
                    urgentAdmitted: urgentAdmitted
                )
            )
        } else {
            clearInput()
            attempt = nil
            pendingCache = nil
            pendingGpuStats = nil
            reportCount &+= 1
        }
        return seq
    }

    /// Records an `.unchanged` frame (`FrameReports::unchanged`).
    public func unchanged(presentsAt: Double? = nil) {
        guard !isInactive else { return }
        if wanted {
            record(
                FrameEncoded(
                    outcome: .unchanged,
                    at: RuneExecutionContext.hostUptime,
                    window: windowKey,
                    seq: reportCount,
                    presentsAt: presentsAt,
                    refreshHz: refreshHz
                )
            )
        } else {
            input.unchanged()
            attempt = nil
            pendingCache = nil
            pendingGpuStats = nil
            reportCount &+= 1
        }
    }

    /// Records a `.skipped` frame (`FrameReports::skipped`).
    public func skipped(_ reason: FrameSkip = .surface) {
        guard !isInactive else { return }
        if wanted {
            record(
                FrameEncoded(
                    outcome: .skipped,
                    at: RuneExecutionContext.hostUptime,
                    window: windowKey,
                    seq: reportCount,
                    refreshHz: refreshHz,
                    skipped: reason
                )
            )
        } else {
            clearInput()
            attempt = nil
            pendingCache = nil
            pendingGpuStats = nil
            reportCount &+= 1
        }
    }

    /// Invokes `App::on_frame_drawn` unthrottled runtime inspector after a `Drawn` frame (`FrameReports::inspect`).
    public func inspect(_ runtime: Runtime<State>) {
        runtime.inspectDrawn(onInspectDrawn)
    }

    /// Emits `onFrameEncoded` immediately (when set) and queues a drawn report if `outcome == .drawn`.
    public func record(_ encoded: FrameEncoded) {
        var entry = encoded
        let observe = activeEpoch != nil
        switch entry.outcome {
        case .drawn:
            let latency = input.drawn(at: entry.at)
            if entry.inputToFrame == nil { entry.inputToFrame = latency }
            if entry.cacheCounts == nil { entry.cacheCounts = pendingCache }
            if entry.gpuStats == nil { entry.gpuStats = pendingGpuStats }
        case .unchanged: input.unchanged()
        case .skipped: clearInput()
        }
        attempt = nil
        pendingCache = nil
        pendingGpuStats = nil
        if entry.seq == 0 {
            entry.seq = reportCount
        }
        if entry.window == nil {
            entry.window = windowKey
        }
        if entry.refreshHz == nil {
            entry.refreshHz = refreshHz
        }
        reportCount &+= 1
        onFrameEncoded?(entry)
        if observe { observation?.deliverEncoded(entry) }
        guard onFrameDrawn != nil, entry.outcome == .drawn else { return }
        if pendingDrawn != nil {
            droppedCount += 1
        }
        pendingDrawn = entry
    }

    /// Flushes a queued `onFrameDrawn` callback if `drawnInterval` has elapsed (or `force` is true).
    /// Returns `true` if a callback ran.
    @discardableResult
    public func flush(
        state: inout State,
        tx: inout Tx,
        at now: Double,
        force: Bool = false
    ) -> Bool {
        guard let hook = onFrameDrawn, let report = pendingDrawn else { return false }
        if !force, (now - lastDrawnAt) < drawnInterval {
            return false
        }
        pendingDrawn = nil
        lastDrawnAt = now
        hook(&state, report, &tx)
        return true
    }

    public func hasPendingDrawn(at now: Double) -> Bool {
        guard pendingDrawn != nil, onFrameDrawn != nil else { return false }
        return (now - lastDrawnAt) >= drawnInterval
    }
}

// MARK: - Surface Stats & Meter (frame/surface_stats.rs)

/// Cumulative frame/surface counters (`rune::frame::surface_stats::SurfaceCounts`).
public struct SurfaceCounts: Sendable, Equatable, Codable {
    public var redraws: UInt64
    public var unpaced: UInt64
    public var presents: UInt64
    public var skipped: UInt64
    public var occluded: UInt64
    public var timeouts: UInt64
    public var outdated: UInt64
    public var turns: UInt64
    public var wakes: UInt64
    /// Successful surface configurations, including the initial drawable size.
    public var configures: UInt64

    public init(
        redraws: UInt64 = 0,
        unpaced: UInt64 = 0,
        presents: UInt64 = 0,
        skipped: UInt64 = 0,
        occluded: UInt64 = 0,
        timeouts: UInt64 = 0,
        outdated: UInt64 = 0,
        turns: UInt64 = 0,
        wakes: UInt64 = 0,
        configures: UInt64 = 0
    ) {
        self.redraws = redraws
        self.unpaced = unpaced
        self.presents = presents
        self.skipped = skipped
        self.occluded = occluded
        self.timeouts = timeouts
        self.outdated = outdated
        self.turns = turns
        self.wakes = wakes
        self.configures = configures
    }

    public init(from decoder: Decoder) throws {
        // Snapshots saved before the configuration counter remain readable.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            redraws: c.decode(UInt64.self, forKey: .redraws),
            unpaced: c.decode(UInt64.self, forKey: .unpaced),
            presents: c.decode(UInt64.self, forKey: .presents),
            skipped: c.decode(UInt64.self, forKey: .skipped),
            occluded: c.decode(UInt64.self, forKey: .occluded),
            timeouts: c.decode(UInt64.self, forKey: .timeouts),
            outdated: c.decode(UInt64.self, forKey: .outdated),
            turns: c.decode(UInt64.self, forKey: .turns),
            wakes: c.decode(UInt64.self, forKey: .wakes),
            configures: c.decodeIfPresent(UInt64.self, forKey: .configures) ?? 0
        )
    }

    public static func - (lhs: SurfaceCounts, rhs: SurfaceCounts) -> SurfaceCounts {
        SurfaceCounts(
            redraws: lhs.redraws &- rhs.redraws,
            unpaced: lhs.unpaced &- rhs.unpaced,
            presents: lhs.presents &- rhs.presents,
            skipped: lhs.skipped &- rhs.skipped,
            occluded: lhs.occluded &- rhs.occluded,
            timeouts: lhs.timeouts &- rhs.timeouts,
            outdated: lhs.outdated &- rhs.outdated,
            turns: lhs.turns &- rhs.turns,
            wakes: lhs.wakes &- rhs.wakes,
            configures: lhs.configures &- rhs.configures
        )
    }

    public var failedCount: UInt64 {
        occluded &+ timeouts &+ outdated
    }

    public func scaledPerSecond(elapsed: Double) -> SurfaceCounts {
        guard elapsed > 0 else { return SurfaceCounts() }
        func scale(_ v: UInt64) -> UInt64 {
            let rate = (Double(v) / elapsed).rounded()
            return rate >= Double(UInt64.max) ? .max : UInt64(rate)
        }
        return SurfaceCounts(
            redraws: scale(redraws),
            unpaced: scale(unpaced),
            presents: scale(presents),
            skipped: scale(skipped),
            occluded: scale(occluded),
            timeouts: scale(timeouts),
            outdated: scale(outdated),
            turns: scale(turns),
            wakes: scale(wakes),
            configures: scale(configures)
        )
    }
}

/// Active surface pacing state (`rune::frame::surface_stats::Pacing`).
public enum Pacing: Sendable, Equatable, Codable {
    case idle
    case paced
    case unpaced
    case vsync
    case failed(Int32)

    public var label: String {
        switch self {
        case .idle: return "idle"
        case .paced: return "display link"
        case .unpaced: return "unpaced"
        case .vsync: return "vsync"
        case .failed(let code): return "display link failed (\(code))"
        }
    }
}

/// Reason a surface presentation missed its target.
public enum SurfaceMissed: Sendable, Equatable {
    case occluded
    case timeout
    case outdated
    case unconfigured
}

/// Snapshot published to `App.devStats` (`rune::SurfaceStats`).
public struct SurfaceStats: Sendable, Equatable, Codable {
    public static let staleSeconds: Double = 2.0

    public var name: String
    public var totals: SurfaceCounts
    public var rates: SurfaceCounts
    public var pacing: Pacing
    public var spinWarning: String?
    public internal(set) var publishedAt: Double?

    public init(
        name: String = "",
        totals: SurfaceCounts = SurfaceCounts(),
        rates: SurfaceCounts = SurfaceCounts(),
        pacing: Pacing = .idle,
        spinWarning: String? = nil,
        publishedAt: Double? = nil
    ) {
        self.name = name
        self.totals = totals
        self.rates = rates
        self.pacing = pacing
        self.spinWarning = spinWarning
        self.publishedAt = publishedAt
    }

    /// Zeroes per-second rates if no roll was published within `staleSeconds` (`SurfaceStats::aged`).
    public func aged(at now: Double) -> SurfaceStats {
        var copy = self
        if let publishedAt, max(0.0, now - publishedAt) <= Self.staleSeconds {
            return copy
        }
        copy.rates = SurfaceCounts()
        return copy
    }

    public func summary() -> String {
        "\(name): \(rates.redraws) redraws/s (\(rates.unpaced) unpaced), \(rates.presents) presents/s, " +
            "\(rates.failedCount) failed acquires/s (occluded \(rates.occluded), timeout \(rates.timeouts), outdated \(rates.outdated)), " +
            "\(rates.skipped) skipped/s, \(rates.turns) loop turns/s (\(rates.wakes) wakes); " +
            "totals \(totals.presents) presents, \(totals.failedCount) failed, \(totals.skipped) skipped, " +
            "\(totals.configures) configures; pacing: \(pacing.label)"
    }
}

/// Tracks surface redraw cadence, rolled 1-second rates, and spin warnings (`frame::surface_stats::SurfaceMeter`).
public final class SurfaceMeter: @unchecked Sendable {
    public static let spinRateThreshold: UInt64 = 400
    public static let spinSecondsThreshold: UInt32 = 2

    private enum SpinState {
        case calm
        case hot(seconds: UInt32)
        case warned
    }

    private let lock = NSLock()
    private let label: String
    /// Window key or overlay name for diagnostics, if this meter has one.
    public var name: String? { label.isEmpty ? nil : label }
    private let useWallClock: Bool
    private let logWarnings: Bool
    private var totals = SurfaceCounts()
    private var base = SurfaceCounts()
    private var rates = SurfaceCounts()
    private var started: Double
    private var pacing: Pacing = .idle
    private var waited: Bool = false
    private var spin: SpinState = .calm
    private var spinWarning: String?
    private var configuredExtent: SIMD2<Int>?
    private var lastPublishedAt: Double? = nil

    public convenience init(name: String, now: Double? = nil) {
        self.init(name: name, now: now, logWarnings: true)
    }

    /// A capture or test can consume the warning returned by tick directly.
    init(name: String, now: Double?, logWarnings: Bool) {
        self.label = name
        self.logWarnings = logWarnings
        self.useWallClock = (now == nil)
        self.started = now ?? ProcessInfo.processInfo.systemUptime
    }

    public func currentStats() -> SurfaceStats {
        lock.lock()
        defer { lock.unlock() }
        return SurfaceStats(
            name: label,
            totals: totals,
            rates: rates,
            pacing: pacing,
            spinWarning: spinWarning,
            publishedAt: lastPublishedAt
        )
    }

    public func totalsSnapshot() -> SurfaceCounts {
        lock.lock()
        defer { lock.unlock() }
        return totals
    }

    @discardableResult
    public func redraw(paced: Bool, now: Double? = nil) -> String? {
        record {
            totals.redraws += 1
            if !paced && !waited {
                totals.unpaced += 1
            }
            waited = false
            return autoTickLocked(now: now)
        }
    }

    /// A host timer fired within a run-loop turn that the run-loop observer counts separately.
    func noteDeadlineWake() {
        lock.withLock { totals.wakes += 1 }
    }

    public func noteWaited() {
        lock.lock()
        defer { lock.unlock() }
        waited = true
    }

    @discardableResult
    public func presented(now: Double? = nil) -> String? {
        record {
            totals.presents += 1
            return autoTickLocked(now: now)
        }
    }

    @discardableResult
    public func configured(now: Double? = nil) -> String? {
        record {
            totals.configures += 1
            return autoTickLocked(now: now)
        }
    }

    /// SDL and ANGLE reconfigure the backing surface on the first successful
    /// draw at a new size. A recreated context starts a fresh extent.
    func noteDrawableExtent(width: Int, height: Int, recreated: Bool = false) {
        guard width > 0, height > 0 else { return }
        let extent = SIMD2(width, height)
        _ = record {
            guard recreated || extent != configuredExtent else { return nil }
            configuredExtent = extent
            totals.configures += 1
            return autoTickLocked(now: nil)
        }
    }

    @discardableResult
    public func skipped(now: Double? = nil) -> String? {
        record {
            totals.skipped += 1
            return autoTickLocked(now: now)
        }
    }

    @discardableResult
    public func failed(_ missed: SurfaceMissed, now: Double? = nil) -> String? {
        record {
            switch missed {
            case .occluded: totals.occluded += 1
            case .timeout: totals.timeouts += 1
            case .outdated, .unconfigured: totals.outdated += 1
            }
            return autoTickLocked(now: now)
        }
    }

    @discardableResult
    public func turn(woke: Bool, waited: Bool, now: Double? = nil) -> String? {
        record {
            totals.turns += 1
            if woke { totals.wakes += 1 }
            self.waited = self.waited || waited
            return autoTickLocked(now: now)
        }
    }

    public func setPacing(_ pacing: Pacing) {
        lock.lock()
        defer { lock.unlock() }
        self.pacing = pacing
    }

    @discardableResult
    public func tick(now: Double = ProcessInfo.processInfo.systemUptime) -> String? {
        record {
            return rollIfNeededLocked(now: now)
        }
    }

    /// A diagnostic listener may synchronously read this same surface. Keep
    /// both dispatch and stderr outside the state lock after publication.
    @inline(__always)
    private func record(_ change: () -> String?) -> String? {
        guard let warning = lock.withLock(change) else { return nil }
        if logWarnings { RuneStandardIO.error(warning + "\n") }
        Diagnostic.emit(.surface, .error, .surfaceSpinDetected, window: name, message: warning)
        return warning
    }

    private func autoTickLocked(now: Double?) -> String? {
        if let explicit = now {
            return rollIfNeededLocked(now: explicit)
        }
        if useWallClock {
            return rollIfNeededLocked(now: ProcessInfo.processInfo.systemUptime)
        }
        return nil
    }

    private func rollIfNeededLocked(now: Double) -> String? {
        let elapsed = max(0.0, now - started)
        guard elapsed >= 1.0 else { return nil }
        let delta = totals - base
        rates = delta.scaledPerSecond(elapsed: elapsed)
        lastPublishedAt = now
        base = totals
        started = now

        let spinning = rates.failedCount > Self.spinRateThreshold || rates.unpaced > Self.spinRateThreshold
        switch spin {
        case .warned:
            return nil
        case .calm:
            if spinning {
                spin = .hot(seconds: 1)
            }
            return nil
        case .hot(let prev):
            let next = spinning ? prev + 1 : 0
            if next >= Self.spinSecondsThreshold {
                spin = .warned
                let stats = SurfaceStats(name: label, totals: totals, rates: rates, pacing: pacing, spinWarning: nil)
                let msg = "rune: surface has spun for \(next) s, a bug in Rune: \(stats.summary())"
                spinWarning = msg
                return msg
            }
            spin = next == 0 ? .calm : .hot(seconds: next)
            return nil
        }
    }
}

// MARK: - Frame Clock (frame/clock.rs)

/// How much a frame step advances already-running motion (`catchUp`) vs newly started motion (`dt`).
public struct FrameClockStep: Sendable, Equatable {
    public var catchUp: Double
    public var dt: Double

    public var total: Double { catchUp + dt }

    public init(catchUp: Double, dt: Double) {
        self.catchUp = catchUp
        self.dt = dt
    }

    public static func split(gap: Double, running: Bool) -> FrameClockStep {
        let clamped = max(0.0, min(gap, FrameClock.maxGap))
        // A fresh animation must not outrun the wall clock at >120 Hz.
        let step = min(clamped, FrameClock.resumeStep)
        return FrameClockStep(catchUp: running ? clamped - step : 0, dt: step)
    }
}

/// Cadence-preserving frame clock separating running motion catch-up from fresh motion startup
/// (`rune::frame::clock::FrameClock`).
public final class FrameClock {
    public static let resumeStep: Double = 1.0 / 120.0
    public static let maxGap: Double = 0.25

    private enum Phase {
        case idle(last: Double)
        case stepped(last: Double, starts: [TrackId])
        case presented(last: Double)
    }

    private var phase: Phase
    public private(set) var lastStep: FrameClockStep = FrameClockStep(catchUp: 0.0, dt: 0.0)

    public init(start: Double = 0.0) {
        self.phase = .idle(last: start)
    }

    public var lastTarget: Double {
        switch phase {
        case .idle(let last), .stepped(let last, _), .presented(let last):
            return last
        }
    }

    /// Clamps the clock ahead to at least `at` when a display-link target runs ahead.
    /// Advancing without drawing abandons that step's pending presentation.
    /// A late receipt must not delay tracks started before the hold.
    public func hold(at target: Double) {
        phase = .idle(last: max(lastTarget, target))
    }

    /// Computes the `(catchUp, dt)` step for a frame at `at` given whether motion is `running`.
    public func frameStep(at target: Double, running: Bool) -> FrameClockStep {
        let prev = lastTarget
        let gap = max(0.0, target - prev)
        let step = FrameClockStep.split(gap: gap, running: running)
        lastStep = step
        let nextTarget = max(prev, target)
        phase = .stepped(last: nextTarget, starts: [])
        return step
    }

    internal func recordStepStarts(_ starts: [TrackId]) {
        if case .stepped(let last, _) = phase {
            // The store publishes an immutable COW buffer. Share it until
            // presentation consumes this step or a newer one supersedes it.
            phase = .stepped(last: last, starts: starts)
        }
    }

    internal func takePresentedDelay(done: Double) -> (late: Double, starts: [TrackId]) {
        switch phase {
        case .stepped(let last, let starts):
            let late = min(Self.maxGap, max(0.0, done - last))
            phase = .presented(last: last)
            return (late, starts)
        case .idle(let last), .presented(let last):
            phase = .presented(last: last)
            return (0.0, [])
        }
    }

    /// Notes when the last stepped frame actually finished presenting (`done`), delaying overrun on
    /// newly started animations while keeping already-running animations on wall time.
    @discardableResult
    public func presented(done: Double) -> Double {
        takePresentedDelay(done: done).late
    }
}

// MARK: - Opt-in Headless Frame Phase Profiling (`crates/rune/src/frame/profile.rs`)

/// Number of timed frame phases (`rune::frame::profile::PHASES`).
public let FRAME_PHASES: Int = 6

/// Named frame phase slots in `takeFramePhases()`.
public enum FramePhase: Int, CaseIterable, Sendable {
    case view = 0
    case commit = 1
    case layout = 2
    case text = 3
    case paint = 4
    case apply = 5
}

private enum FramePhaseStorage {
    private static let key = "rune.frameProfile.phases"

    private final class Totals: NSObject {
        var values = [Double](repeating: 0, count: 2 * FRAME_PHASES)
        var rawCPU = [UInt64](repeating: 0, count: FRAME_PHASES)
        var allocations = [(requests: UInt64, bytes: UInt64)](repeating: (0, 0), count: FRAME_PHASES)
    }

    private static var current: Totals {
        let locals = RuneExecutionContext.locals
        if let totals = locals[key] as? Totals { return totals }
        let totals = Totals()
        locals[key] = totals
        return totals
    }

    static func record(_ phase: FramePhase, wallMs: Double, cpuMs: Double) {
        let totals = current
        totals.values[phase.rawValue] += wallMs
        totals.values[phase.rawValue + FRAME_PHASES] += cpuMs
        reportWall(phase, wallMs)
    }

    static func measure(
        _ phase: FramePhase, wallMs: Double,
        cpu: (ThreadCpuMark?, ThreadCpuMark?), traffic: (ThreadTraffic?, ThreadTraffic?)
    ) {
        let totals = current
        let i = phase.rawValue
        totals.values[i] += wallMs
        if let first = cpu.0, let last = cpu.1 {
            let (sum, overflow) = totals.rawCPU[i].addingReportingOverflow(first.rawDelta(to: last))
            totals.rawCPU[i] = overflow ? .max : sum
        }
        if let last = traffic.1 {
            let first = traffic.0 ?? ThreadTraffic()
            totals.allocations[i].requests &+= last.requests &- min(first.requests, last.requests)
            totals.allocations[i].bytes &+= last.bytes &- min(first.bytes, last.bytes)
        }
        reportWall(phase, wallMs)
    }

    static func reportWall(_ phase: FramePhase, _ wallMs: Double) {
        if CommitBudget.isOn {
            CommitBudget.add(phase, ms: wallMs)
        }
        InteractionTracker.recordActiveThreadPhase(phase.rawValue, ms: wallMs, when: InteractionGate.isOn)
    }

    static func take() -> [Double] {
        let totals = current
        var values = totals.values
        totals.values = [Double](repeating: 0, count: 2 * FRAME_PHASES)
        for i in 0..<FRAME_PHASES where totals.rawCPU[i] > 0 {
            values[FRAME_PHASES + i] += (ThreadCpuMark.rawCPUTime(totals.rawCPU[i]) ?? 0) / 1e6
            totals.rawCPU[i] = 0
        }
        return values
    }

    static func takeAllocations() -> [(requests: UInt64, bytes: UInt64)] {
        let totals = current
        defer { totals.allocations = .init(repeating: (0, 0), count: FRAME_PHASES) }
        return totals.allocations
    }
}

/// Reads the thread clock without waiting for a Windows cycle calibration.
public func threadCpuMark() -> ThreadCpuMark? {
    #if os(Windows)
    var cycles: UInt64 = 0
    guard rune_win_thread_cpu_mark(&cycles) != 0 else { return nil }
    return ThreadCpuMark(cycles: cycles)
    #elseif canImport(Darwin)
    return ThreadCpuMark(nanoseconds: clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID))
    #elseif os(Linux) || os(Android)
    var ts = timespec()
    guard clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts) == 0 else { return nil }
    return ThreadCpuMark(nanoseconds: UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec))
    #else
    return nil
    #endif
}

/// Current thread CPU time, or nil until a conversion is available.
public func threadCpuNs() -> Double? {
    threadCpuMark().flatMap { ThreadCpuMark.rawCPUTime($0.rawUnits) }
}

/// Converts elapsed work on this thread after the second sample.
public func threadCpuSince(_ mark: ThreadCpuMark) -> Double? {
    guard let end = threadCpuMark() else { return nil }
    #if os(Windows)
    if !mark.usesCycles {
        return ThreadCpuMark.rawCPUTime(end.rawUnits).map { max(0, $0 - Double(mark.nanoseconds)) }
    }
    #endif
    return ThreadCpuMark.rawCPUTime(mark.rawDelta(to: end))
}

/// CPU time consumed by the calling thread in milliseconds (`rune::thread_cpu_ms`).
/// Windows estimates elapsed CPU time from thread cycles calibrated against the performance counter.
public func threadCpuMs() -> Double {
    #if canImport(Darwin)
    return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000.0
    #elseif os(Linux) || os(Android)
    var ts = timespec()
    guard clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts) == 0 else { return 0.0 }
    return Double(ts.tv_sec) * 1000.0 + Double(ts.tv_nsec) / 1_000_000.0
    #elseif os(Windows)
    return max(0, rune_win_thread_cpu_ms())
    #else
    return 0.0
    #endif
}

/// Returns and clears the current thread's `[wall(6), cpu(6)]` phase timings (`rune::take_frame_phases`).
/// The first read also arms automatic frame measurements on this thread, unless explicitly disabled.
/// Call this before the measured frames, or use `FrameProfiling.withRecording` to include the first one.
public func takeFramePhases() -> [Double] {
    FrameProfiling.armOnFirstRead()
    return FramePhaseStorage.take()
}

/// Allocation requests and requested bytes by phase on this thread.
/// Commit and layout include their nested scopes. Allocation counters are
/// zero when the process has not installed a counting allocator.
public func takeFrameAllocations() -> [(requests: UInt64, bytes: UInt64)] {
    FrameProfiling.armOnFirstRead()
    return FramePhaseStorage.takeAllocations()
}

/// Accumulates wall + CPU duration into a `FramePhase` slot on the current thread.
public func recordFramePhase(_ phase: FramePhase, wallMs: Double, cpuMs: Double = 0.0) {
    FramePhaseStorage.record(phase, wallMs: wallMs, cpuMs: cpuMs)
}

/// Measures wall + thread CPU time of `body` and accumulates it into `phase`.
@inline(__always)
public func measureFramePhase<T>(_ phase: FramePhase, _ body: () throws -> T) rethrows -> T {
    try measureFramePhase(phase, counting: .shared, body)
}

@inline(__always)
internal func measureFramePhase<T>(
    _ phase: FramePhase, counting allocator: ProcessCountingAllocator, _ body: () throws -> T
) rethrows -> T {
    let wallStart = RuneExecutionContext.uptimeNanoseconds
    let cpuStart = threadCpuMark()
    let traffic = allocator.threadTraffic()
    defer {
        let last = allocator.threadTraffic()
        let wallEnd = RuneExecutionContext.uptimeNanoseconds
        let wallMs = Double(wallEnd &- wallStart) / 1_000_000.0
        FramePhaseStorage.measure(phase, wallMs: wallMs, cpu: (cpuStart, threadCpuMark()), traffic: (traffic, last))
    }
    return try body()
}

/// Automatic runtime phases skip clocks and bookkeeping until a profiling consumer requests them.
@inline(__always)
func measureRuntimePhase<T>(_ phase: FramePhase, _ body: () throws -> T) rethrows -> T {
    let stageActive = FrameStageEmitter.isActive
    if stageActive {
        FrameStageEmitter.emitPhase(phase, .begin)
    }
    defer {
        if stageActive {
            FrameStageEmitter.emitPhase(phase, .end)
        }
    }
    return try measureRuntimePhaseCost(phase, body)
}

/// Some caches charge all access to their profile bucket, but only enter the
/// observable stage when the lookup requires the work that stage describes.
@inline(__always)
func measureRuntimePhaseCost<T>(_ phase: FramePhase, _ body: () throws -> T) rethrows -> T {
    switch FrameProfiling.automaticMode {
    case .off:
        return try body()
    case .full:
        return try measureFramePhase(phase, body)
    case .wallOnly:
        let start = RuneExecutionContext.uptimeNanoseconds
        defer {
            FramePhaseStorage.reportWall(phase, Double(RuneExecutionContext.uptimeNanoseconds &- start) / 1_000_000)
        }
        return try body()
    }
}

// MARK: - Frame Presentation Correlation (`frame/presented.rs`, #2073 / #2578)

/// Maximum in-flight drawable-to-frame correlations kept per window (`presented::MAX_PENDING`).
public let FRAME_PRESENT_MAX_PENDING: Int = 64

/// Source of drawable presentation completions (`frame::presented::PresentSource`).
public protocol PresentSource: AnyObject, Sendable {
    /// Drains completed `(drawableSeq, presentedAt)` pairs into `out` and updates watch state.
    func pollAndWatch(out: inout [(UInt64, Double?)], watch: Bool)
    /// Updates whether future completions should wake the UI thread.
    func setWatch(_ watch: Bool)
}

/// A window's `App.onFramePresented` hook and bounded drawable-to-frame FIFO queue (`frame::presented::FramePresentReports`).
public final class FramePresentReports {
    private enum WatchState {
        case idle
        case watching
    }

    private enum EntryStatus: Equatable {
        case waiting
        case ready(Double?)
    }

    private struct PendingEntry {
        var drawableSeq: UInt64
        var frameSeq: UInt64
        var status: EntryStatus
    }

    private var hook: ((FramePresented) -> Void)?
    public let windowKey: String?
    private var source: (any PresentSource)?
    private var pending: [PendingEntry] = []
    private var scratch: [(UInt64, Double?)] = []
    private var ready: [FramePresented] = []
    private var watch: WatchState = .idle

    public init(onFramePresented: ((FramePresented) -> Void)? = nil, windowKey: String? = nil) {
        self.hook = onFramePresented
        self.windowKey = windowKey
    }

    /// Whether a presentation callback is registered.
    public var wanted: Bool { hook != nil }

    /// Whether any submitted frames are still waiting for presentation feedback.
    public var hasPending: Bool { hook != nil && !pending.isEmpty }

    /// Current number of pending drawable correlations.
    public var pendingCount: Int { hook != nil ? pending.count : 0 }

    /// Whether the attached `PresentSource` watch is currently armed.
    public var isWatching: Bool { hook != nil && watch == .watching }

    /// Connects the platform completion source (e.g. Metal `MTLDrawable.addPresentedHandler`).
    public func setSource(_ source: any PresentSource) {
        guard hook != nil else { return }
        self.source = source
    }

    /// Records a `Drawn` frame's `(drawableSeq, frameSeq)` for an attached `PresentSource` and drains ready completions.
    public func pushAndDrain(drawableSeq: UInt64, frameSeq: UInt64) {
        pushAndDrain(drawableSeq: drawableSeq, frameSeq: frameSeq, onCompletion: { _, _ in })
    }

    public func pushAndDrain(drawableSeq: UInt64, frameSeq: UInt64,
                             onCompletion: (UInt64, Double?) -> Void) {
        guard hook != nil, source != nil else { return }
        if pending.count >= FRAME_PRESENT_MAX_PENDING {
            pending.removeFirst()
        }
        pending.append(PendingEntry(drawableSeq: drawableSeq, frameSeq: frameSeq, status: .waiting))
        drain(onCompletion: onCompletion)
    }

    /// Records a `Drawn` frame's `(drawableSeq, frameSeq)` for a UI-thread tracker (Windows DXGI / Wayland).
    public func pushPending(drawableSeq: UInt64, frameSeq: UInt64) {
        guard hook != nil else { return }
        if pending.count >= FRAME_PRESENT_MAX_PENDING {
            pending.removeFirst()
        }
        pending.append(PendingEntry(drawableSeq: drawableSeq, frameSeq: frameSeq, status: .waiting))
    }

    /// Returns every currently waiting `drawableSeq` in submission order.
    public func waitingDrawables() -> [UInt64] {
        guard hook != nil else { return [] }
        return pending.compactMap { entry in
            entry.status == .waiting ? entry.drawableSeq : nil
        }
    }

    /// Applies completions from a UI-thread presentation tracker and delivers contiguous ready frames in submission order.
    public func applyCompletions<S: Sequence>(_ completions: S) where S.Element == (UInt64, Double?) {
        guard hook != nil, !pending.isEmpty else { return }
        for (drawableSeq, presentedAt) in completions {
            if let idx = pending.firstIndex(where: { $0.drawableSeq == drawableSeq && $0.status == .waiting }) {
                pending[idx].status = .ready(presentedAt)
            }
        }
        deliverReady()
    }

    /// Drops unlanded entries without faking callbacks (e.g. DXGI unsupported or occluded window).
    public func dropPending() {
        guard hook != nil else { return }
        pending.removeAll(keepingCapacity: true)
    }

    /// Drains ready completions from the attached `PresentSource` in submission order and clears the watch when idle.
    public func drain() {
        drain(onCompletion: { _, _ in })
    }

    public func drain(onCompletion: (UInt64, Double?) -> Void) {
        guard hook != nil, !pending.isEmpty, let source else { return }
        if watch == .idle {
            watch = .watching
        }
        scratch.removeAll(keepingCapacity: true)
        source.pollAndWatch(out: &scratch, watch: true)
        for (drawableSeq, presentedAt) in scratch {
            onCompletion(drawableSeq, presentedAt)
            if let idx = pending.firstIndex(where: { $0.drawableSeq == drawableSeq && $0.status == .waiting }) {
                pending[idx].status = .ready(presentedAt)
            }
        }
        scratch.removeAll(keepingCapacity: true)
        deliverReady(clearWatchOnEmpty: source)
    }

    /// Delivers already-landed completions, drops orphaned in-flight entries, and disarms the watch.
    public func reset() {
        drain()
        guard hook != nil else { return }
        if !pending.isEmpty {
            pending.removeAll(keepingCapacity: true)
            if watch == .watching {
                watch = .idle
                source?.setWatch(false)
            }
        }
    }

    private func deliverReady(clearWatchOnEmpty sourceToClear: (any PresentSource)? = nil) {
        guard let hook else { return }
        ready.removeAll(keepingCapacity: true)
        while let first = pending.first, case .ready(let presentedAt) = first.status {
            pending.removeFirst()
            ready.append(FramePresented(seq: first.frameSeq, window: windowKey, presentedAt: presentedAt))
        }
        if pending.isEmpty, let sourceToClear, watch == .watching {
            watch = .idle
            sourceToClear.setWatch(false)
        }
        let batch = ready
        ready.removeAll(keepingCapacity: true)
        for frame in batch {
            if let at = frame.presentedAt {
                let delta = at - RuneExecutionContext.hostUptime
                LaunchMarks.onDisplay { Date(timeIntervalSinceNow: delta) }
            }
            hook(frame)
        }
    }
}

// MARK: - Frame Stage & Window Input Observability (`frame/stage.rs`, #2567)

/// Per-window observability hooks configured on `App` / `WindowSpec` (`frame::stage::WindowObservability`).
public struct WindowObservability {
    public var onFrameStage: ((FrameStageEvent) -> Void)?
    public var onFrameStageGate: FrameGate?
    public var onFrameObservation: ((FrameObservation) -> Void)?
    public var onFrameObservationGate: FrameGate?
    public var onWindowKey: ((WindowKeyEvent) -> Void)?
    public var onWindowFocus: ((WindowFocusEvent) -> Void)?

    public init(
        onFrameStage: ((FrameStageEvent) -> Void)? = nil,
        onFrameStageGate: FrameGate? = nil,
        onFrameObservation: ((FrameObservation) -> Void)? = nil,
        onFrameObservationGate: FrameGate? = nil,
        onWindowKey: ((WindowKeyEvent) -> Void)? = nil,
        onWindowFocus: ((WindowFocusEvent) -> Void)? = nil
    ) {
        self.onFrameStage = onFrameStage
        self.onFrameStageGate = onFrameStageGate
        self.onFrameObservation = onFrameObservation
        self.onFrameObservationGate = onFrameObservationGate
        self.onWindowKey = onWindowKey
        self.onWindowFocus = onWindowFocus
    }

    public mutating func take() -> WindowObservability {
        let out = self
        self = WindowObservability()
        return out
    }
}

/// Shared between a window's stage scope and its finished frame reports.
/// Temporarily lending the callback prevents a nested draw from calling
/// an observer recursively while it is handling an earlier event.
public final class ObservationSlot {
    public let gate: FrameGate
    fileprivate var hook: ((FrameObservation) -> Void)?

    public init(gate: FrameGate, hook: @escaping (FrameObservation) -> Void) {
        self.gate = gate
        self.hook = hook
    }

    public func deliverFastPaths(_ paths: FrameFastPaths) { deliver(.fastPaths(paths)) }
    public func deliverEncoded(_ frame: FrameEncoded) { deliver(.encoded(frame)) }
    // The renderer polls timestamps while the encode stage is still active.
    // Only these asynchronous reports can borrow a numbered sink. Summaries
    // still wait until its stage scope ends.
    public func deliverGpuTime(_ completed: CompletedGpuTime) { deliver(.gpuTime(completed), activeFrame: true) }
    public func deliverGpuMeta(_ meta: GpuMeta) { deliver(.gpuMeta(meta), activeFrame: true) }

    private func deliver(_ event: FrameObservation, activeFrame: Bool = false) {
        if let hook {
            self.hook = nil
            defer { self.hook = hook }
            hook(event)
        } else if let outer = StageThreadLocal.takeSink() {
            defer { StageThreadLocal.restoreSink(outer) }
            if outer.owner.observationSlot === self && (activeFrame || outer.seq == nil) {
                outer.observer?(event)
            }
        }
    }
}

private final class ActiveStageSink {
    let owner: HostObservability
    let seq: UInt64?
    var stage: ((FrameStageEvent) -> Void)?
    var observer: ((FrameObservation) -> Void)?
    var interrupted = false
    var measuringTextFill = false
    var timer: ((FrameStageEvent) -> Void)?

    init(owner: HostObservability, seq: UInt64?) {
        self.owner = owner
        self.seq = seq
    }

    func interrupt() {
        guard seq != nil, !interrupted else { return }
        interrupted = true
        observer?(.interrupted)
    }
}

private enum StageThreadLocal {
    private static let sinkKey = "rune.frameStage.sink"

    #if os(WASI)
    nonisolated(unsafe) private static var activeFlag = false
    nonisolated(unsafe) private static var activeSink: ActiveStageSink?
    #else
    private final class Box: NSObject {
        var active: Bool = false
        var sink: ActiveStageSink?
    }

    private static var box: Box? {
        RuneExecutionContext.locals[sinkKey] as? Box
    }

    private static func ensureBox() -> Box {
        let locals = RuneExecutionContext.locals
        if let existing = locals[sinkKey] as? Box { return existing }
        let created = Box()
        locals[sinkKey] = created
        return created
    }
    #endif

    @inline(__always)
    static var isActive: Bool {
        #if os(WASI)
        return activeFlag
        #else
        return box?.active ?? false
        #endif
    }

    @inline(__always)
    static var current: ActiveStageSink? {
        #if os(WASI)
        return activeSink
        #else
        return box?.sink
        #endif
    }

    static func replaceSink(_ next: ActiveStageSink?) -> ActiveStageSink? {
        #if os(WASI)
        let prev = activeSink
        activeSink = next
        activeFlag = (next != nil)
        return prev
        #else
        let b = ensureBox()
        let prev = b.sink
        b.sink = next
        b.active = (next != nil)
        return prev
        #endif
    }

    static func takeSink() -> ActiveStageSink? {
        #if os(WASI)
        let prev = activeSink
        activeSink = nil
        activeFlag = false
        return prev
        #else
        guard let b = box else { return nil }
        let prev = b.sink
        b.sink = nil
        b.active = false
        return prev
        #endif
    }

    static func restoreSink(_ sink: ActiveStageSink) {
        #if os(WASI)
        activeSink = sink
        activeFlag = true
        #else
        let b = ensureBox()
        b.sink = sink
        b.active = true
        #endif
    }
}

/// RAII guard restoring the thread-local stage hook and returning the window's hook (`frame::stage::StageScopeGuard`).
public final class StageScopeGuard {
    private var active: Bool
    private var previous: ActiveStageSink?
    private let returnStage: Bool
    private let returnObserver: Bool
    private var suspended: ActiveStageSink?

    fileprivate init(active: Bool = false, previous: ActiveStageSink? = nil,
                     returnStage: Bool = false, returnObserver: Bool = false) {
        self.active = active
        self.previous = previous
        self.returnStage = returnStage
        self.returnObserver = returnObserver
    }

    /// A macOS host may finish updating before the drawable deadline.
    /// Unrelated UI work while it waits must not inherit its frame number.
    fileprivate func suspend() {
        guard active, suspended == nil, previous == nil else { return }
        suspended = StageThreadLocal.takeSink()
    }

    fileprivate func resume() {
        guard let suspended else { return }
        self.suspended = nil
        previous = StageThreadLocal.takeSink()
        previous?.interrupt()
        StageThreadLocal.restoreSink(suspended)
    }

    public func end() {
        guard active else { return }
        resume()
        active = false
        let prev = previous
        previous = nil
        if let current = StageThreadLocal.replaceSink(prev) {
            if let stage = current.stage {
                if returnStage { prev?.stage = stage }
                else { current.owner.stageHook = stage }
            }
            if let observer = current.observer {
                if returnObserver { prev?.observer = observer }
                else { current.owner.observationSlot?.hook = observer }
            }
        }
    }

    deinit { end() }
}

/// Ends the redraw boundary and the scope before delivering summary
/// counters. The caller restores the attempt after the final report.
public final class FrameStageScope {
    private let redraw: StageGuard
    private let scope: StageScopeGuard
    public let savedAttempt: SavedAttempt

    fileprivate init(scope: StageScopeGuard, savedAttempt: SavedAttempt) {
        self.scope = scope
        self.savedAttempt = savedAttempt
        self.redraw = FrameStageEmitter.enter(.redraw)
    }

    func suspend() { scope.suspend() }
    func resume() { scope.resume() }

    public func end() {
        scope.resume()
        redraw.end()
        scope.end()
    }

    deinit { end() }
}

public final class StageGuard {
    private var stage: FrameStage?

    fileprivate init(stage: FrameStage?) {
        self.stage = stage
    }

    /// Explicitly closes this stage early. Idempotent.
    public func end() {
        guard let s = stage else { return }
        stage = nil
        FrameStageEmitter.emitSlow(s, .end, at: nil)
    }

    deinit {
        end()
    }
}

/// Zero-cost thread-local dispatcher for `App.onFrameStage` (`frame::stage`).
public enum FrameStageEmitter {
    /// Suspend attribution to an outer host while a different window
    /// with no local observers handles a nested event.
    public static func maskOuterScope() -> StageScopeGuard {
        guard StageThreadLocal.isActive, let previous = StageThreadLocal.takeSink() else {
            return StageScopeGuard()
        }
        previous.interrupt()
        return StageScopeGuard(active: true, previous: previous)
    }

    /// Whether an `onFrameStage` hook is active on the current thread.
    @inline(__always)
    public static var isActive: Bool {
        StageThreadLocal.isActive
    }

    /// Bulk fill spans a whole budget slice. Shaping a line in that slice
    /// must not emit a nested Text interval for each waiting paragraph.
    @inline(__always)
    static var isTextSampleActive: Bool { StageThreadLocal.current?.measuringTextFill == false }

    @inline(__always)
    static func withTextFillStage<T>(_ body: () -> T) -> T {
        guard let sink = StageThreadLocal.current, !sink.measuringTextFill else { return body() }
        sink.measuringTextFill = true
        emitSlow(.text, .begin, at: nil)
        defer {
            emitSlow(.text, .end, at: nil)
            sink.measuringTextFill = false
        }
        return body()
    }

    /// Emits one stage boundary to the active thread-local hook, if any.
    @inline(__always)
    public static func emit(_ stage: FrameStage, _ boundary: StageBoundary, at: Double? = nil) {
        guard StageThreadLocal.isActive else { return }
        emitSlow(stage, boundary, at: at)
    }

    /// Maps an internal `FramePhase` to `FrameStage` and emits `boundary`.
    @inline(__always)
    public static func emitPhase(_ phase: FramePhase, _ boundary: StageBoundary) {
        guard StageThreadLocal.isActive else { return }
        let stage: FrameStage
        switch phase {
        case .view: stage = .view
        case .commit: stage = .commit
        case .layout: stage = .layout
        case .text: stage = .text
        case .paint: stage = .paint
        case .apply: stage = .apply
        }
        emitSlow(stage, boundary, at: nil)
    }

    /// Enters `stage`, emitting `.begin` now and `.end` when the returned `StageGuard` ends or deinitializes.
    public static func enter(_ stage: FrameStage) -> StageGuard {
        guard StageThreadLocal.isActive else { return StageGuard(stage: nil) }
        emitSlow(stage, .begin, at: nil)
        return StageGuard(stage: stage)
    }

    /// Runs `body` wrapped in `FrameStage` `.begin`/`.end` events when active.
    // Like withStage, but for scopes that must leave several results in the
    // caller or can throw a typed error. Keep the inactive path allocation-free
    // and skip even the work predicate until a stage sink is listening.
    internal struct Interval {
        fileprivate let stage: FrameStage?

        @inline(__always)
        internal func end() {
            if let stage { FrameStageEmitter.emit(stage, .end) }
        }
    }

    @inline(__always)
    internal static func begin(_ stage: FrameStage, when work: @autoclosure () -> Bool = true) -> Interval {
        guard StageThreadLocal.isActive, work() else { return Interval(stage: nil) }
        emitSlow(stage, .begin, at: nil)
        return Interval(stage: stage)
    }

    @inline(__always)
    public static func withStage<T>(_ stage: FrameStage, _ body: () throws -> T) rethrows -> T {
        guard StageThreadLocal.isActive else { return try body() }
        emitSlow(stage, .begin, at: nil)
        defer { emitSlow(stage, .end, at: nil) }
        return try body()
    }

    fileprivate static func emitSlow(_ stage: FrameStage, _ boundary: StageBoundary, at: Double?) {
        guard let sink = StageThreadLocal.takeSink() else { return }
        defer { StageThreadLocal.restoreSink(sink) }
        let event = FrameStageEvent(
            at: at ?? RuneExecutionContext.hostUptime,
            stage: stage,
            boundary: boundary,
            window: sink.owner.windowKey,
            seq: sink.seq
        )
        sink.timer?(event)
        sink.stage?(event)
        sink.observer?(.stage(event))
    }
}

/// Live per-window observability hooks owned by a window host (`frame::stage::HostObservability`).
public final class HostObservability {
    /// Internal headless timing stays active while external observers are gated off.
    var timer: ((FrameStageEvent) -> Void)?
    fileprivate var stageHook: ((FrameStageEvent) -> Void)?
    private let stageGate: FrameGate?
    private var onKey: ((WindowKeyEvent) -> Void)?
    private var onFocus: ((WindowFocusEvent) -> Void)?
    public let windowKey: String?
    public let wantsStages: Bool
    public let observationSlot: ObservationSlot?

    public init(_ obs: WindowObservability = WindowObservability(), windowKey: String? = nil,
                onStagesActive: (() -> Void)? = nil) {
        self.windowKey = windowKey
        self.stageHook = obs.onFrameStage
        self.stageGate = obs.onFrameStageGate
        self.observationSlot = obs.onFrameObservation.map {
            ObservationSlot(gate: obs.onFrameObservationGate ?? FrameGate(true), hook: $0)
        }
        self.onKey = obs.onWindowKey
        self.onFocus = obs.onWindowFocus
        self.wantsStages = obs.onFrameStage != nil || obs.onFrameObservation != nil
        if wantsStages { onStagesActive?() }
    }

    public func enterFrame<State>(_ reports: FrameReports<State>) -> FrameStageScope {
        let state = observationSlot?.gate.state()
        let saved = reports.beginAttempt(state)
        let scope = scopeStages(seq: reports.nextSeq, observe: state?.enabled == true)
        return FrameStageScope(scope: scope, savedAttempt: saved)
    }

    public func scopeStages(seq: UInt64?) -> StageScopeGuard {
        scopeStages(seq: seq, observe: observationSlot?.gate.enabled == true)
    }

    private func scopeStages(seq: UInt64?, observe: Bool) -> StageScopeGuard {
        let stage = wantsStages && stageGate?.enabled != false
        guard timer != nil || stage || observe || StageThreadLocal.isActive else { return StageScopeGuard() }
        let previous = StageThreadLocal.takeSink()
        let same = previous?.owner === self
        if same && (previous?.seq != nil || seq == nil) {
            previous?.interrupt()
            return StageScopeGuard(active: true, previous: previous)
        }
        if !same { previous?.interrupt() }
        let sink = ActiveStageSink(owner: self, seq: seq)
        sink.timer = timer
        // An outer display-link scope may lend both hooks to a redraw
        // of this same window, even if a gate changed after entry.
        let borrowStage = same && stage && previous?.stage != nil
        let borrowObserver = same && observe && previous?.observer != nil
        if borrowStage {
            sink.stage = previous?.stage
            previous?.stage = nil
        } else if stage {
            sink.stage = stageHook
            stageHook = nil
        }
        if borrowObserver {
            sink.observer = previous?.observer
            previous?.observer = nil
        } else if observe {
            sink.observer = observationSlot?.hook
            observationSlot?.hook = nil
        }
        let install = sink.timer != nil || sink.stage != nil || sink.observer != nil
        if install { StageThreadLocal.restoreSink(sink) }
        return StageScopeGuard(active: install || previous != nil, previous: previous,
                               returnStage: borrowStage, returnObserver: borrowObserver)
    }

    public func withScopedStages<T>(seq: UInt64?, _ body: () throws -> T) rethrows -> T {
        let guardScope = scopeStages(seq: seq)
        defer { guardScope.end() }
        return try body()
    }

    /// Reports a native key event received before routing (`HostObservability::report_key`). No-op when unset.
    public func reportKey(
        pressed: Bool,
        isRepeat: Bool = false,
        hasFocus: Bool = true,
        inputTime: Double? = nil,
        at: Double? = nil
    ) {
        guard let onKey else { return }
        onKey(WindowKeyEvent(
            at: at ?? RuneExecutionContext.hostUptime,
            inputTime: inputTime,
            window: windowKey,
            pressed: pressed,
            isRepeat: isRepeat,
            hasFocus: hasFocus
        ))
    }

    /// Reports a native window focus change (`HostObservability::report_focus`). No-op when unset.
    public func reportFocus(_ focused: Bool, at: Double? = nil) {
        guard let onFocus else { return }
        onFocus(WindowFocusEvent(
            at: at ?? RuneExecutionContext.hostUptime,
            window: windowKey,
            focused: focused
        ))
    }
}

// MARK: - ThreadCpuMark Host Clock Extensions (`frame/host_clock.rs`, #1647 / #1651)

extension ThreadCpuMark {
    internal var rawUnits: UInt64 {
        #if os(Windows)
        units
        #else
        nanoseconds
        #endif
    }

    internal func rawDelta(to later: Self) -> UInt64 {
        later.rawUnits >= rawUnits ? later.rawUnits - rawUnits : 0
    }

    internal static func rawCPUTime(_ raw: UInt64) -> Double? {
        #if os(Windows)
        let result = rune_win_raw_cpu_ns(raw)
        return result >= 0 ? result : nil
        #elseif canImport(Darwin) || os(Linux) || os(Android)
        return Double(raw)
        #else
        return nil
        #endif
    }

    /// Reads the calling thread's monotonic CPU clock in nanoseconds (`host_clock::thread_cpu`).
    public static func now() -> ThreadCpuMark {
        #if canImport(Darwin)
        return ThreadCpuMark(nanoseconds: clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID))
        #elseif os(Linux) || os(Android)
        var ts = timespec()
        guard clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts) == 0 else { return ThreadCpuMark(nanoseconds: 0) }
        let secNs = UInt64(max(0, ts.tv_sec)) &* 1_000_000_000
        let nsec = UInt64(max(0, ts.tv_nsec))
        return ThreadCpuMark(nanoseconds: secNs &+ nsec)
        #elseif os(Windows)
        let ms = max(0.0, rune_win_thread_cpu_ms())
        return ThreadCpuMark(nanoseconds: UInt64((ms * 1_000_000.0).rounded()))
        #else
        return ThreadCpuMark(nanoseconds: 0)
        #endif
    }

    /// Monotonic host wall-clock timestamp in nanoseconds (`host_clock::now_ns`).
    public static func hostNowNanoseconds() -> UInt64 {
        RuneExecutionContext.uptimeNanoseconds
    }

    /// Saturating nanoseconds elapsed between `earlier` and `self`.
    public func elapsedNanoseconds(since earlier: ThreadCpuMark) -> UInt64 {
        #if os(Windows)
        if earlier.usesCycles && usesCycles {
            return UInt64((Self.rawCPUTime(earlier.rawDelta(to: self)) ?? 0).rounded())
        }
        #endif
        let start = earlier.nanoseconds, end = nanoseconds
        return end >= start ? end - start : 0
    }

    /// Saturating milliseconds elapsed between `earlier` and `self`.
    public func elapsedMilliseconds(since earlier: ThreadCpuMark) -> Double {
        Double(elapsedNanoseconds(since: earlier)) / 1_000_000.0
    }
}

// MARK: - Window / Shell / Options Types (window/spec.rs, window/titlebar.rs, lib.rs)

/// Glyph rasterization smoothing preference (`rune::FontSmoothing`).
public enum FontSmoothing: String, Sendable, Equatable, Codable {
    case on
    case off
    case directWrite
    case windfoil
    case windfoilChromium
    case slug
    case hintedGpu
    case hinted
    case windfoilRgb
    case clearType
    case systemDefault

    /// Resolved effective setting (`true` on macOS by default, `false` elsewhere).
    public var isEnabled: Bool {
        switch self {
        case .on, .windfoil: return true
        case .off, .directWrite, .windfoilChromium, .slug, .hintedGpu, .hinted, .windfoilRgb, .clearType: return false
        case .systemDefault:
            #if os(macOS)
            return true
            #else
            return false
            #endif
        }
    }
}

/// Window frame chrome style & geometry (`rune::Chrome`).
public struct Chrome: Sendable, Equatable, Codable {
    public static let trafficLightSize: Float = 14.0
    public static let trafficPitch: Float = 23.0

    public var fullSizeContent: Bool
    public var trafficLightsX: Float?
    public var trafficLightsY: Float?
    public var dragRegions: Bool
    public var borderless: Bool

    public static let standard = Chrome(fullSizeContent: false, trafficLights: nil, dragRegions: false, borderless: false)
    public static let borderless = Chrome(fullSizeContent: false, trafficLights: nil, dragRegions: false, borderless: true)
    public static let titlebarIntegrated = Chrome(fullSizeContent: true, trafficLights: nil, dragRegions: true, borderless: false)
    public static let `default` = Chrome(fullSizeContent: true, trafficLights: nil, dragRegions: false, borderless: false)

    public var trafficLights: (Float, Float)? {
        get {
            guard let x = trafficLightsX, let y = trafficLightsY else { return nil }
            return (x, y)
        }
        set {
            trafficLightsX = newValue?.0
            trafficLightsY = newValue?.1
        }
    }

    public init(
        fullSizeContent: Bool = true,
        trafficLights: (Float, Float)? = nil,
        dragRegions: Bool = false,
        borderless: Bool = false
    ) {
        self.fullSizeContent = fullSizeContent
        self.trafficLightsX = trafficLights?.0
        self.trafficLightsY = trafficLights?.1
        self.dragRegions = dragRegions
        self.borderless = borderless
    }

    /// Headless macOS 26 traffic-light rects `[x, y, w, h]` in points.
    public func trafficLightRects() -> [[Float]]? {
        if !fullSizeContent && trafficLights == nil {
            return nil
        }
        let (x, y) = trafficLights ?? (7.0, 6.0)
        return (0..<3).map { i in
            [x + Float(i) * Self.trafficPitch, y, Self.trafficLightSize, Self.trafficLightSize]
        }
    }

    /// Trailing edge of the zoom button in headless runs.
    public func titlebarInset() -> Float {
        guard let rects = trafficLightRects(), rects.count >= 3 else { return 0.0 }
        return rects[2][0] + rects[2][2]
    }

    /// Whether drag regions govern dragging on macOS (`window::uses_drag_regions`).
    public static func usesDragRegions(chrome: Chrome, borderless: Bool, isPanel: Bool) -> Bool {
        chrome.dragRegions && (borderless || chrome.fullSizeContent) && !isPanel
    }
}

/// Integrated custom titlebar geometry (`rune::Titlebar`).
public struct Titlebar: Sendable, Equatable, Codable {
    public static let captionButtonWidth: Float = 46.0

    public var height: Float
    public var insetLeading: Float
    public var insetTrailing: Float
    public var showsTitle: Bool
    // Nil encodes the original titlebar defaults, including in pre-controls Codable payloads.
    private var controls: Bool?
    private var ownFrame: Bool?
    public var hasControls: Bool { controls ?? true }
    public var hasOwnFrame: Bool { ownFrame ?? false }
    public var trafficLightsX: Float?
    public var trafficLightsY: Float?

    public var trafficLightsOrigin: (Float, Float)? {
        get {
            guard let x = trafficLightsX, let y = trafficLightsY else { return nil }
            return (x, y)
        }
        set {
            trafficLightsX = newValue?.0
            trafficLightsY = newValue?.1
        }
    }

    public init(
        height: Float = 38.0,
        insetLeading: Float = 72.0,
        insetTrailing: Float = 0.0,
        showsTitle: Bool = false
    ) {
        self.height = max(0.0, height)
        self.insetLeading = max(0.0, insetLeading)
        self.insetTrailing = max(0.0, insetTrailing)
        self.showsTitle = showsTitle
        self.trafficLightsX = nil
        self.trafficLightsY = nil
    }

    public init(height: Float, trafficLights: (Float, Float)?) {
        self.height = max(0.0, height)
        self.insetLeading = 72.0
        self.insetTrailing = 0.0
        self.showsTitle = false
        self.trafficLightsX = trafficLights?.0
        self.trafficLightsY = trafficLights?.1
    }

    public func trafficLights(_ x: Float, _ y: Float) -> Titlebar {
        var copy = self
        copy.trafficLightsOrigin = (x, y)
        return copy
    }

    /// Hide platform controls while retaining an integrated draggable titlebar band.
    public func controls(_ shown: Bool) -> Self {
        var copy = self
        copy.controls = shown ? nil : false
        return copy
    }

    /// Choose the window's client-drawn frame at creation time. View overrides cannot switch owners.
    public func ownFrame(_ owned: Bool) -> Self {
        var copy = self
        copy.ownFrame = owned ? true : nil
        return copy
    }

    /// macOS chrome derived from this titlebar over base `chrome`.
    public func macChrome(_ chrome: Chrome) -> Chrome {
        guard hasControls else { return .titlebarIntegrated }
        let y = max(0.0, (height - Chrome.trafficLightSize) / 2.0).rounded()
        let lights = trafficLightsOrigin ?? chrome.trafficLights ?? (16.0, y)
        return Chrome(fullSizeContent: true, trafficLights: lights, dragRegions: true)
    }
}

/// Window chrome insets reported in `Cx` (`rune::ChromeInsets`).
public struct ChromeInsets: Sendable, Equatable, Codable {
    public var leading: Float
    public var trailing: Float
    /// Height of the app's integrated titlebar band, in points.
    public var height: Float
    /// Space reserved above content by the system, e.g. a full-screen macOS menu bar.
    public var top: Float

    public init(leading: Float = 0, trailing: Float = 0, height: Float, top: Float = 0) {
        self.leading = max(0, leading)
        self.trailing = max(0, trailing)
        self.height = max(0, height)
        self.top = top.isFinite ? max(0, top) : 0
    }

    /// In Swift Rune releases predating separate system insets, `top:` named the titlebar height.
    public init(leading: Float = 0, trailing: Float = 0, top: Float = 0) {
        self.init(leading: leading, trailing: trailing, height: top)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let top = try c.decodeIfPresent(Float.self, forKey: .top) ?? 0
        let height = try c.decodeIfPresent(Float.self, forKey: .height)
        self.init(leading: try c.decode(Float.self, forKey: .leading),
                  trailing: try c.decode(Float.self, forKey: .trailing),
                  height: height ?? top, top: height == nil ? 0 : top)
    }

    public func withTop(_ points: Float) -> Self {
        var copy = self
        copy.top = points.isFinite ? max(0, points) : 0
        return copy
    }

    public static let zero = ChromeInsets()

    public func zoomed(_ k: Float) -> ChromeInsets {
        ChromeInsets(leading: leading / k, trailing: trailing / k, height: height / k, top: top / k)
    }

    public func bits() -> [UInt32] {
        [leading.bitPattern, trailing.bitPattern, height.bitPattern, top.bitPattern]
    }
}

/// Preferred target display (`rune::window::Display` & `rune::overlay::Display`).
public enum DisplayTarget: Sendable, Equatable, Codable {
    case primary
    case index(Int)
    case named(String)
    case underPointer
    case id(RuneDisplayId)
    case native(NativeDisplayId)
}

/// Runtime launch options (`rune::RunOptions`).
public struct RunOptions: Sendable, Equatable {
    public var display: DisplayTarget?
    public var arguments: [String]?
    /// macOS: no Dock icon/default menu and no activation at launch. Ignored elsewhere.
    public var accessory: Bool

    public init(display: DisplayTarget? = nil, arguments: [String]? = nil, accessory: Bool = false) {
        self.display = display
        self.arguments = arguments
        self.accessory = accessory
    }
}

/// Initial window presentation mode (`rune::windows::OpenAs`).
public struct OpenAs: Sendable, Equatable, Codable {
    public var isMaximized: Bool
    public var isFullScreen: Bool

    public static let normal = OpenAs(isMaximized: false, isFullScreen: false)
    public static let maximized = OpenAs(isMaximized: true, isFullScreen: false)
    public static func fullScreen(maximized: Bool = false) -> OpenAs {
        OpenAs(isMaximized: maximized, isFullScreen: true)
    }

    public var maximizes: Bool { isMaximized }
    public var fullScreens: Bool { isFullScreen }

    public init(isMaximized: Bool = false, isFullScreen: Bool = false) {
        self.isMaximized = isMaximized
        self.isFullScreen = isFullScreen
    }

    public func maximized(_ on: Bool) -> OpenAs {
        OpenAs(isMaximized: on, isFullScreen: isFullScreen)
    }

    public func fullScreen(_ on: Bool) -> OpenAs {
        OpenAs(isMaximized: isMaximized, isFullScreen: on)
    }
}

/// Cross-platform window configuration (`rune::WindowOptions`).
public struct WindowOptions: Sendable, Equatable {
    public static let defaultMinSize = Vec2(420, 400)
    public static let `default` = WindowOptions()

    public var minSize: Vec2?
    public var maxSize: Vec2?
    public var resizable: Bool
    public var closable: Bool
    public var minimizable: Bool
    public var transparent: Bool
    public var hasShadow: Bool
    public var alwaysOnTop: Bool
    public var borderless: Bool
    public var clickThrough: Bool
    /// Reject synthetic live-inspector input and accessibility actions for this window.
    public var inspectDenyInput: Bool
    public var visible: Bool
    public var position: (Int32, Int32)?
    public var physicalSize: (UInt32, UInt32)?
    public var aspectRatio: (Float, Float)?
    private var requestedResizeAnchor: ResizeAnchor?
    public var resizeAnchor: ResizeAnchor {
        get { requestedResizeAnchor ?? .default }
        set { requestedResizeAnchor = newValue }
    }
    public var colorScheme: ColorScheme
    public var windowBackdrop: WindowBackdrop

    public init(
        minSize: Vec2? = nil,
        maxSize: Vec2? = nil,
        resizable: Bool = true,
        closable: Bool = true,
        minimizable: Bool = true,
        transparent: Bool = false,
        hasShadow: Bool = true,
        alwaysOnTop: Bool = false,
        borderless: Bool = false,
        clickThrough: Bool = false,
        inspectDenyInput: Bool = false,
        visible: Bool = true,
        position: (Int32, Int32)? = nil,
        physicalSize: (UInt32, UInt32)? = nil,
        aspectRatio: (Float, Float)? = nil,
        resizeAnchor: ResizeAnchor? = nil,
        colorScheme: ColorScheme = .system,
        windowBackdrop: WindowBackdrop = .none
    ) {
        self.minSize = minSize
        self.maxSize = maxSize
        self.resizable = resizable
        self.closable = closable
        self.minimizable = minimizable
        self.transparent = transparent
        self.hasShadow = hasShadow
        self.alwaysOnTop = alwaysOnTop
        self.borderless = borderless
        self.clickThrough = clickThrough
        self.inspectDenyInput = inspectDenyInput
        self.visible = visible
        self.position = position
        self.physicalSize = physicalSize
        self.aspectRatio = aspectRatio
        self.requestedResizeAnchor = resizeAnchor
        self.colorScheme = colorScheme
        self.windowBackdrop = windowBackdrop
    }

    /// Preserve builder sizing constraints when replacing unrelated options.
    /// An explicit Swift override, including .topLeft, still takes precedence.
    func inheritingWindowConstraints(from previous: Self) -> Self {
        var next = self
        next.aspectRatio = sanitizeAspectRatio(aspectRatio ?? previous.aspectRatio)
        if next.requestedResizeAnchor == nil {
            next.requestedResizeAnchor = previous.requestedResizeAnchor
        }
        return next
    }

    public static func == (lhs: WindowOptions, rhs: WindowOptions) -> Bool {
        lhs.minSize == rhs.minSize &&
            lhs.maxSize == rhs.maxSize &&
            lhs.resizable == rhs.resizable &&
            lhs.closable == rhs.closable &&
            lhs.minimizable == rhs.minimizable &&
            lhs.transparent == rhs.transparent &&
            lhs.hasShadow == rhs.hasShadow &&
            lhs.alwaysOnTop == rhs.alwaysOnTop &&
            lhs.borderless == rhs.borderless &&
            lhs.clickThrough == rhs.clickThrough &&
            lhs.inspectDenyInput == rhs.inspectDenyInput &&
            lhs.visible == rhs.visible &&
            lhs.position?.0 == rhs.position?.0 &&
            lhs.position?.1 == rhs.position?.1 &&
            lhs.physicalSize?.0 == rhs.physicalSize?.0 &&
            lhs.physicalSize?.1 == rhs.physicalSize?.1 &&
            lhs.aspectRatio?.0 == rhs.aspectRatio?.0 &&
            lhs.aspectRatio?.1 == rhs.aspectRatio?.1 &&
            lhs.resizeAnchor == rhs.resizeAnchor &&
            lhs.colorScheme == rhs.colorScheme &&
            lhs.windowBackdrop == rhs.windowBackdrop
    }

    /// A hidden, retained launcher (`WindowOptions::launcher_panel`).
    public static func launcherPanel() -> ConfiguredWindowOptions {
        var native = MacWindowOptions().nonactivatingPanel(true)
        native.launcher = true
        let opts = WindowOptions(
            minSize: Vec2(0.0, 0.0),
            resizable: false,
            transparent: true,
            borderless: true,
            visible: false
        )
        return opts.macos(native)
    }

    /// Attach AppKit-specific window properties.
    public func macos(_ native: MacWindowOptions) -> ConfiguredWindowOptions {
        ConfiguredWindowOptions(options: self, native: native)
    }

    public func macos(_ amend: (MacWindowOptions) -> MacWindowOptions) -> ConfiguredWindowOptions {
        macos(amend(MacWindowOptions()))
    }

    public func windows(_ amend: (WindowsWindowOptions) -> WindowsWindowOptions) -> ConfiguredWindowOptions {
        windows(amend(.default))
    }

    /// Attach Windows-specific window properties (`WindowOptions::windows`).
    public func windows(_ windows: WindowsWindowOptions) -> ConfiguredWindowOptions {
        ConfiguredWindowOptions(options: self, native: MacWindowOptions(), windows: windows)
    }

    /// One transparent, borderless, topmost, click-through overlay covering `display`.
    public static func overlay(display: DisplayInfo) -> WindowOptions {
        WindowOptions(
            minSize: Vec2(0.0, 0.0),
            maxSize: nil,
            resizable: true,
            transparent: true,
            alwaysOnTop: true,
            borderless: true,
            clickThrough: true,
            visible: true,
            position: display.position,
            physicalSize: display.size
        )
    }

    /// The window's minimum and maximum content sizes, with `appMin` as fallback minimum.
    public func sizeLimits(appMin: (Float, Float)?) -> ((Float, Float), (Float, Float)?) {
        let minVec = minSize ?? appMin.map { Vec2($0.0, $0.1) } ?? Self.defaultMinSize
        var minVal = (minVec.x, minVec.y)
        let maxTuple = maxSize.map { ($0.x, $0.y) }
        if let maxVal = maxTuple {
            minVal = (min(minVal.0, maxVal.0), min(minVal.1, maxVal.1))
        }
        return (minVal, maxTuple)
    }

    /// The minimum a window that fits its content height opens with: content sets height.
    public func fitMinSize(appMin: (Float, Float)?) -> (Float, Float)? {
        if appMin == nil && minSize == nil {
            return (Self.defaultMinSize.x, 0.0)
        }
        return appMin
    }

    /// Computes resolved window attributes (`WindowOptions::attributes`).
    public func attributes(
        title: String,
        size: (Float, Float),
        appMin: (Float, Float)?,
        visible: Bool
    ) -> WindowAttributesSnapshot {
        let (minLim, maxTuple) = sizeLimits(appMin: appMin)
        return WindowAttributesSnapshot(
            title: title,
            innerSize: size,
            minInnerSize: minLim,
            maxInnerSize: maxTuple,
            position: position,
            physicalSize: physicalSize,
            resizable: resizable,
            maximizeButtonEnabled: resizable,
            transparent: transparent,
            decorations: !borderless,
            visible: visible,
            alwaysOnTop: alwaysOnTop
        )
    }
}

/// macOS-specific window styling options (`rune::MacWindowOptions`).
public struct MacWindowOptions: Sendable, Equatable, Codable {
    public var fullSizeContentView: Bool
    public var titlebarAppearsTransparent: Bool
    public var hidesTitle: Bool
    // Optional so older property lists without this field decode with the original behavior.
    private var showsFullSizeContentTitle: Bool?
    /// Retain the native title and proxy icon in a full-size-content window.
    public var showTitle: Bool {
        get { showsFullSizeContentTitle ?? false }
        set {
            showsFullSizeContentTitle = newValue ? true : nil
            if newValue { hidesTitle = false }
        }
    }
    public var movableByWindowBackground: Bool
    public var floatingLevel: Bool
    public var shadow: Bool?
    public var level: Int?
    public var collectionBehavior: UInt?
    public var excludeFromCapture: Bool?
    public var nonactivatingPanel: Bool
    public var launcher: Bool
    public var cornerRadius: Float?
    public var isCornerCurveCircular: Bool
    public var colorSpace: MacColorSpace
    public var acceptsFirstMouse: Bool?
    public var representedFile: String?
    public var titleFromFile: Bool?
    public var documentEdited: Bool?
    public var restorableState: [UInt8]? = nil
    public private(set) var tabbingIdentifier: String?
    public private(set) var tabbingMode: MacTabbingMode?

    public init(
        fullSizeContentView: Bool = false,
        titlebarAppearsTransparent: Bool = false,
        hidesTitle: Bool = false,
        movableByWindowBackground: Bool = false,
        floatingLevel: Bool = false,
        shadow: Bool? = nil,
        level: Int? = nil,
        collectionBehavior: UInt? = nil,
        excludeFromCapture: Bool? = nil,
        nonactivatingPanel: Bool = false,
        launcher: Bool = false,
        cornerRadius: Float? = nil,
        isCornerCurveCircular: Bool = false,
        colorSpace: MacColorSpace = .srgb,
        acceptsFirstMouse: Bool? = nil,
        representedFile: String? = nil,
        titleFromFile: Bool? = nil,
        documentEdited: Bool? = nil,
        tabbingIdentifier: String? = nil,
        tabbingMode: MacTabbingMode? = nil,
        showTitle: Bool = false
    ) {
        self.fullSizeContentView = fullSizeContentView
        self.titlebarAppearsTransparent = titlebarAppearsTransparent
        self.hidesTitle = hidesTitle && !showTitle
        self.showsFullSizeContentTitle = showTitle ? true : nil
        self.movableByWindowBackground = movableByWindowBackground
        self.floatingLevel = floatingLevel
        self.shadow = shadow
        self.level = level
        self.collectionBehavior = collectionBehavior
        self.excludeFromCapture = excludeFromCapture
        self.nonactivatingPanel = nonactivatingPanel
        self.launcher = launcher
        self.cornerRadius = cornerRadius
        self.isCornerCurveCircular = isCornerCurveCircular
        self.colorSpace = colorSpace
        self.acceptsFirstMouse = acceptsFirstMouse
        self.representedFile = normalizeRepresentedFile(representedFile)
        self.titleFromFile = titleFromFile
        self.documentEdited = documentEdited
        self.tabbingIdentifier = Self.normalizeTabbingIdentifier(tabbingIdentifier)
        self.tabbingMode = tabbingMode
    }

    static func normalizeTabbingIdentifier(_ value: String?) -> String? {
        guard let id = value?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return nil }
        return id
    }

    /// Configures the AppKit tab group identifier independently of the tabbing policy.
    public func tabbingIdentifier(_ identifier: String) -> Self {
        var copy = self
        copy.tabbingIdentifier = Self.normalizeTabbingIdentifier(identifier)
        return copy
    }

    public func tabbingMode(_ mode: MacTabbingMode) -> Self {
        var copy = self
        copy.tabbingMode = mode
        return copy
    }

    var hasTabbingConfig: Bool { tabbingIdentifier != nil || tabbingMode != nil }

    public func nonactivatingPanel(_ enabled: Bool) -> MacWindowOptions {
        var copy = self
        copy.nonactivatingPanel = enabled
        if !enabled {
            copy.launcher = false
        }
        return copy
    }

    public func shadow(_ enabled: Bool) -> MacWindowOptions {
        var copy = self
        copy.shadow = enabled
        return copy
    }

    public func level(_ level: Int) -> MacWindowOptions {
        var copy = self
        copy.level = level
        return copy
    }

    public func collectionBehavior(_ bits: UInt) -> MacWindowOptions {
        var copy = self
        copy.collectionBehavior = bits
        return copy
    }

    public func excludeFromCapture(_ exclude: Bool) -> MacWindowOptions {
        var copy = self
        copy.excludeFromCapture = exclude
        return copy
    }

    public func cornerRadius(_ radius: Float) -> MacWindowOptions {
        var copy = self
        copy.cornerRadius = max(0.0, radius)
        return copy
    }

    public func cornerCurveCircular() -> MacWindowOptions {
        var copy = self
        copy.isCornerCurveCircular = true
        return copy
    }

    public func colorSpace(_ space: MacColorSpace) -> MacWindowOptions {
        var copy = self; copy.colorSpace = space; return copy
    }

    public func acceptsFirstMouse(_ enabled: Bool) -> MacWindowOptions {
        var copy = self; copy.acceptsFirstMouse = enabled; return copy
    }

    public func representedFile(_ path: String?) -> MacWindowOptions {
        var copy = self; copy.representedFile = normalizeRepresentedFile(path); return copy
    }

    public func titleFromFile(_ enabled: Bool) -> MacWindowOptions {
        var copy = self; copy.titleFromFile = enabled; return copy
    }

    public func documentEdited(_ edited: Bool) -> MacWindowOptions {
        var copy = self; copy.documentEdited = edited; return copy
    }
}

/// Combined window + macOS + Windows options (`rune::ConfiguredWindowOptions`).
public struct ConfiguredWindowOptions: Sendable, Equatable {
    public var options: WindowOptions
    public var native: MacWindowOptions
    public var windows: WindowsWindowOptions
    /// Linux transient parent + modal hints (`ConfiguredWindowOptions::transient`, upstream 5c98fb07e).
    public var transient: TransientSpec = TransientSpec()
    /// An omitted override preserves an explicit resize policy on the app or window.
    public var resizeEdgesOverride: ResizeEdges?

    public init(
        options: WindowOptions = WindowOptions(),
        native: MacWindowOptions = MacWindowOptions(),
        windows: WindowsWindowOptions = .default
    ) {
        self.options = options
        self.native = native
        self.windows = windows
    }

    public func macos(_ amend: (MacWindowOptions) -> MacWindowOptions) -> ConfiguredWindowOptions {
        var copy = self; copy.native = amend(native); return copy
    }

    public func windows(_ amend: (WindowsWindowOptions) -> WindowsWindowOptions) -> ConfiguredWindowOptions {
        var copy = self; copy.windows = amend(windows); return copy
    }
}

/// Request to position/size/activate a window via `AppHandle.place` (`rune::PlaceRequest`).
public struct PlaceRequest: Sendable, Equatable {
    public var position: Vec2?
    public var size: Vec2?
    public var display: DisplayTarget? {
        didSet {
            if display != oldValue { pointerSample = WindowPlacementSample.capture(display) }
        }
    }
    internal var pointerSample: WindowPlacementSample?
    public var placement: OverlayPlacement?
    public var activate: Bool

    public init(
        position: Vec2? = nil,
        size: Vec2? = nil,
        display: DisplayTarget? = nil,
        placement: OverlayPlacement? = nil,
        activate: Bool = true
    ) {
        self.position = position
        self.size = size
        self.display = display
        self.pointerSample = WindowPlacementSample.capture(display)
        self.placement = placement
        self.activate = activate
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        // Equality describes the requested placement, independent of the
        // native desktop at the instant each request was made.
        lhs.position == rhs.position && lhs.size == rhs.size && lhs.display == rhs.display &&
            lhs.placement == rhs.placement && lhs.activate == rhs.activate
    }
}

/// Input method event delivered to `App.onIme` (`rune::Ime`).
public enum Ime: Sendable, Equatable {
    case enabled
    case disabled
    case preedit(ImePreedit)
    case commit(String)
    case cancel
    case deleteSurrounding(beforeUTF8: Int, afterUTF8: Int)
    /// The UTF-8 byte range of committed text the input method wants to reconvert.
    case select(Range<Int>)
}

/// Handle to a native window delivered to `onWindow` / `onReady` or queued pre-bind (`rune::WindowHandle`).
public final class WindowHandle: @unchecked Sendable {
    private enum Route {
        case unbound(queued: [(request: WindowHandleRequest, token: String?)])
        case bound(slot: Int, dispatch: @Sendable (Int, WindowHandleRequest, String?) -> Void)
    }

    public let key: String

    private let lock = NSLock()
    let minimizedState = WindowMinimizedState()
    private var route: Route
    private var visibleFlag: Bool
    private var titleStorage: String
    private var positionStorage: Vec2?
    private var readyFlag = false
    private var closedFlag = false
    private var systemChromeBits: UInt16 = 0
    private var opacityBits: UInt32 = 0
    private var failureReason: String?
    private var retryWake: (@Sendable () -> Void)?

    func waitForCreationRetry(_ wake: @escaping @Sendable () -> Void) {
        lock.withLock { if !closedFlag { retryWake = wake } }
    }

    func takeCreationRetry() -> Bool {
        lock.withLock {
            guard case .unbound(let requests) = route, !closedFlag else { return false }
            let remaining = requests.filter {
                switch $0.request {
                case .open, .show, .focus: false
                default: true
                }
            }
            guard remaining.count != requests.count else { return false }
            route = .unbound(queued: remaining)
            return true
        }
    }
    private var numberStorage: UInt32 = 0
    private var statsStorage = WindowSurfaceStats()
    private var liveMeter: SurfaceMeter?
    private var placementProvider: (() -> WindowPlacement?)?
    private var outerSizeProvider: (@Sendable () -> (Float, Float)?)?
    private var gpuPublication: GpuPublication?
    private var gpuPublicationDetail: ResidencyDetail = .owners

    /// Allocate the publication only for hosts that sample GPU residency.
    private final class GpuPublication {
        var sample: ResidencySample?
        var usage: GpuResourceUsage?
    }
    private var clickThroughApplier: ((Bool) -> Result<Void, Error>)?
    private var concealmentHandler: ((WindowConcealment.Command) -> Bool)?
    private var nativeHandleProvider: (@Sendable () -> NativeWindowBorrow?)?
    private let placeImpl: (@Sendable (PlaceRequest) -> Void)?

    /// Creates an unbound handle for a named window (`WindowHandle::new(key)`).
    public init(key: String) {
        self.key = key
        self.route = .unbound(queued: [])
        self.titleStorage = key
        self.visibleFlag = true
        self.positionStorage = nil
        self.placeImpl = nil
    }

    /// Creates a closure-backed handle delivered to `App.onWindow` / `App.onReady`.
    public init(
        title: String = "Rune",
        windowKey: String? = nil,
        isVisible: Bool = true,
        position: Vec2? = nil,
        onClose: @escaping @Sendable () -> Void = {},
        onMinimize: @escaping @Sendable () -> Void = {},
        onFocus: @escaping @Sendable () -> Void = {},
        onShow: @escaping @Sendable () -> Void = {},
        onHide: @escaping @Sendable () -> Void = {},
        onSetTitle: @escaping @Sendable (String) -> Void = { _ in },
        onSetPosition: @escaping @Sendable (Vec2) -> Void = { _ in },
        onFrame: @escaping @Sendable (WindowFrameRequest) -> Void = { _ in },
        onOuterFrame: @escaping @Sendable ((Double, Double), (Float, Float)) -> Void = { _, _ in },
        onZoom: @escaping @Sendable () -> Void = {},
        onOpacity: @escaping @Sendable (WindowOpacityRequest) -> Void = { _ in },
        onBindOpacity: @escaping @Sendable (Binding<Float>) -> Void = { _ in },
        onTransparent: @escaping @Sendable (Bool) -> Void = { _ in },
        onClickThrough: @escaping @Sendable (Bool) -> Void = { _ in },
        onAttention: @escaping @Sendable (Attention?) -> Void = { _ in },
        onTaskbar: @escaping @Sendable (TaskbarState) -> Void = { _ in },
        onPlace: @escaping @Sendable (PlaceRequest) -> Void = { _ in }
    ) {
        self.key = windowKey ?? title
        self.titleStorage = title
        self.visibleFlag = isVisible
        self.positionStorage = position
        self.placeImpl = onPlace
        self.route = .bound(slot: 0) { _, request, _ in
            switch request {
            case .close:
                onClose()
            case .focus:
                onFocus()
            case .minimize:
                onMinimize()
            case .open, .show:
                onShow()
            case .hide:
                onHide()
            case .setTitle(let newTitle):
                onSetTitle(newTitle)
            case .setPosition(let x, let y):
                onSetPosition(Vec2(Float(x), Float(y)))
            case .resize(let width, let height, let animate):
                onFrame(WindowFrameRequest(size: (width, height), animate: animate))
            case .setFrame(let request):
                onFrame(request)
            case let .setOuterFrame(x, y, width, height):
                onOuterFrame((x, y), (width, height))
            case .zoom:
                onZoom()
            case .opacity(let value):
                onOpacity(value)
            case .bindOpacity(let value):
                onBindOpacity(value)
            case .setTransparent(let on):
                onTransparent(on)
            case .setClickThrough(let on):
                onClickThrough(on)
            case .setTaskbar(let state):
                onTaskbar(state)
            case .flash(let on):
                onAttention(on ? .informational : nil)
            case .requestAttention(let attention):
                onAttention(attention)
            case .center:
                onFrame(WindowFrameRequest(center: true))
            default:
                break
            }
        }
    }

    /// Routes queued and future requests to a live host slot.
    public func bind(
        slot: Int,
        dispatch: @escaping @Sendable (Int, WindowHandleRequest) -> Void,
        placementProvider: (() -> WindowPlacement?)? = nil,
        clickThroughApplier: ((Bool) -> Result<Void, Error>)? = nil
    ) {
        _ = bindNative(slot: slot, extractStartupToken: false, dispatch: { slot, request, _ in
            dispatch(slot, request)
        }, placementProvider: placementProvider, clickThroughApplier: clickThroughApplier)
    }

    /// Keep an activation token on its own open event, including across
    /// pre-bind queuing. Ordinary and headless hosts continue to see .open.
    func bindNative(
        slot: Int,
        extractStartupToken: Bool,
        dispatch: @escaping @Sendable (Int, WindowHandleRequest, String?) -> Void,
        placementProvider: (() -> WindowPlacement?)? = nil,
        clickThroughApplier: ((Bool) -> Result<Void, Error>)? = nil
    ) -> String? {
        lock.lock()
        guard !closedFlag else { lock.unlock(); return nil }
        let pending: [(request: WindowHandleRequest, token: String?)]
        if case .unbound(let queued) = route {
            pending = queued
        } else {
            pending = []
        }
        retryWake = nil
        route = .bound(slot: slot, dispatch: dispatch)
        self.placementProvider = placementProvider
        self.clickThroughApplier = clickThroughApplier
        lock.unlock()

        var token: String?
        for item in pending {
            if extractStartupToken, let explicit = item.token {
                token = explicit
            } else {
                dispatch(slot, item.request, item.token)
            }
        }
        return token
    }

    /// Marks native teardown without discarding future queued requests (`WindowHandle::unbind`).
    public func unbind() {
        lock.lock()
        readyFlag = false
        if let liveMeter { statsStorage = liveMeter.currentStats() }
        liveMeter = nil
        numberStorage = 0
        placementProvider = nil
        outerSizeProvider = nil
        gpuPublication = nil
        clickThroughApplier = nil
        concealmentHandler = nil
        nativeHandleProvider = nil
        route = .unbound(queued: [])
        lock.unlock()
        minimizedState.clear()
    }

    public func setReady(_ ready: Bool) {
        lock.withLock { readyFlag = ready && !closedFlag }
    }

    /// True after permanent teardown or rejection. A hidden, reopenable
    /// window and a handle still waiting for its first open remain live.
    public var isClosed: Bool { lock.withLock { closedFlag } }

    /// The reason the window failed to open. Cleared by a successful retry.
    public func failure() -> String? { lock.withLock { failureReason } }

    func setFailure(_ reason: String?) {
        lock.withLock { if !closedFlag { failureReason = reason } }
    }

    /// Keep native geometry alive through onWindowReleased. Drop queued
    /// requests and the dispatch closure outside both routing locks.
    @discardableResult
    func markClosed(_ reason: String? = nil) -> Bool {
        lock.lock()
        guard !closedFlag else { lock.unlock(); return false }
        if failureReason == nil { failureReason = reason }
        closedFlag = true
        readyFlag = false
        visibleFlag = false
        let dropped = (route, retryWake)
        retryWake = nil
        route = .unbound(queued: [])
        lock.unlock()
        unbindExtended()
        minimizedState.clear()
        withExtendedLifetime(dropped) {}
        return true
    }

    public var isReady: Bool {
        lock.lock()
        defer { lock.unlock() }
        return readyFlag
    }

    public func setWindowNumber(_ number: UInt32) {
        lock.lock()
        numberStorage = number
        lock.unlock()
    }

    public var windowNumber: UInt32? {
        lock.lock()
        defer { lock.unlock() }
        return numberStorage != 0 ? numberStorage : nil
    }

    func attachSurfaceMeter(_ meter: SurfaceMeter) {
        lock.withLock { liveMeter = meter }
    }

    func attachPlacementProvider(_ provider: @escaping () -> WindowPlacement?) {
        lock.withLock { placementProvider = provider }
    }

    func attachConcealment(_ handler: @escaping (WindowConcealment.Command) -> Bool) {
        lock.withLock { if !closedFlag { concealmentHandler = handler } }
    }

    func attachNativeHandles(_ provider: @escaping @Sendable () -> NativeWindowBorrow?) {
        lock.withLock { if !closedFlag { nativeHandleProvider = provider } }
    }

    func borrowNativeWindow() -> NativeWindowBorrow? {
        // markClosed retires the request queue. Only unbind ends the
        // read-only borrow, after onWindowReleased has had a chance to run.
        let read = lock.withLock { nativeHandleProvider }
        return read?()
    }

    /// Conceal or reveal a shown window without changing keyboard focus or
    /// releasing a drag. Available for live macOS and Windows windows.
    @discardableResult
    public func setConcealed(_ concealed: Bool) -> Bool {
        let apply = lock.withLock { closedFlag ? nil : concealmentHandler }
        return apply?(.set(concealed)) ?? false
    }

    /// False when no supported native window is bound or after it closes.
    public var isConcealed: Bool {
        let apply = lock.withLock { closedFlag ? nil : concealmentHandler }
        return apply?(.query) ?? false
    }

    public func updateSurfaceStats(_ stats: WindowSurfaceStats) {
        lock.lock()
        liveMeter = nil
        statsStorage = stats
        lock.unlock()
    }

    public var surfaceStats: WindowSurfaceStats {
        lock.lock()
        defer { lock.unlock() }
        return (liveMeter?.currentStats() ?? statsStorage).aged(at: ProcessInfo.processInfo.systemUptime)
    }

    /// A headless run takes pending unbound requests each turn (`WindowHandle::take_headless`).
    public func takeHeadless() -> [(slot: Int, request: WindowHandleRequest)] {
        lock.lock()
        defer { lock.unlock() }
        guard case .unbound(let queued) = route else {
            return []
        }
        route = .unbound(queued: [])
        return queued.map { (slot: 0, request: $0.request) }
    }

    public var headlessPending: Bool {
        lock.lock()
        guard !closedFlag, case .unbound(let queued) = route else {
            lock.unlock()
            return false
        }
        let pending = !queued.isEmpty
        lock.unlock()
        return pending || WindowHandleExtensionStore.shared.hasPendingHeadless(for: self)
    }

    public var title: String {
        lock.lock()
        defer { lock.unlock() }
        return titleStorage
    }

    public var isVisible: Bool {
        lock.lock()
        defer { lock.unlock() }
        return visibleFlag
    }

    public var position: Vec2? {
        lock.lock()
        defer { lock.unlock() }
        return positionStorage
    }

    private func send(_ request: WindowHandleRequest, token: String? = nil) {
        lock.lock()
        guard !closedFlag else { lock.unlock(); return }
        let activeDispatch: ((Int, WindowHandleRequest, String?) -> Void)?
        let activeSlot: Int
        switch route {
        case .bound(let slot, let dispatch):
            activeDispatch = dispatch
            activeSlot = slot
        case .unbound(var queued):
            queued.append((request, token))
            route = .unbound(queued: queued)
            activeDispatch = nil
            activeSlot = 0
        }
        lock.unlock()

        if let activeDispatch { activeDispatch(activeSlot, request, token) }
        else { lock.withLock { retryWake }?() }
    }

    public func focus() { send(.focus) }
    public func open() { send(.open) }
    func open(activationToken: String?) { send(.open, token: activationToken) }

    public func close() {
        updateVisibility(false)
        send(.close)
    }

    public func minimize() { send(.minimize) }

    /// Changes whether the native surface preserves the view's transparent pixels.
    public func setTransparent(_ on: Bool) { send(.setTransparent(on)) }

    /// Changes the alpha of the entire window. An immediate request detaches
    /// the previous live source and updates this handle before returning.
    public func setOpacity(_ value: Float, spring: Spring? = nil) {
        let request = WindowOpacityRequest(value, spring: spring)
        if request.spring == nil { setOpacityState(request.target) }
        send(.opacity(request))
    }

    /// Follows a scalar independently of view commits. Replaced by the next
    /// binding or explicit window-opacity request.
    public func bindOpacity(_ value: Binding<Float>) {
        if let initial = value.peekF32() { setOpacityState(initial) }
        send(.bindOpacity(value))
    }

    public func bindOpacity(_ value: Live<Float>) { bindOpacity(value.binding) }
    public func bindOpacity(_ value: Tween<Float>) { bindOpacity(value.binding) }

    /// Reads the last requested settings, even before the next host turn.
    public func systemChrome() -> SystemChrome {
        lock.withLock { .fromPackedU16(systemChromeBits) }
    }

    /// The top bit marks initialization. An explicit all-default request
    /// therefore survives a late seed from the app builder.
    internal func seedSystemChrome(_ chrome: SystemChrome) {
        lock.withLock {
            if !closedFlag && systemChromeBits == 0 {
                systemChromeBits = 0x8000 | chrome.toPackedU16()
            }
        }
    }

    @discardableResult
    internal func setSystemChromeState(_ chrome: SystemChrome) -> Bool {
        lock.withLock {
            guard !closedFlag else { return false }
            systemChromeBits = 0x8000 | chrome.toPackedU16()
            return true
        }
    }

    public func setSystemChrome(_ chrome: SystemChrome) {
        guard setSystemChromeState(chrome) else { return }
        WindowHandleExtensionStore.shared.send(.setSystemChrome(chrome), for: self)
    }

    /// Most recent applied whole-window alpha, initially 1.
    public func opacity() -> Float { lock.withLock { WindowOpacity.decode(opacityBits) } }

    func setOpacityState(_ value: Float) {
        lock.withLock { if !closedFlag { opacityBits = WindowOpacity.encode(value) } }
    }

    public func show() { setVisible(true) }
    public func hide() { setVisible(false) }

    public func setVisible(_ visible: Bool) {
        updateVisibility(visible)
        send(visible ? .show : .hide)
    }

    internal func updateVisibility(_ visible: Bool, minimized: Bool = false) {
        lock.lock()
        guard !closedFlag else { lock.unlock(); return }
        minimizedState.setShown(visible || minimized)
        visibleFlag = visible
        lock.unlock()
    }

    public func setPosition(_ point: Vec2) {
        lock.lock()
        guard !closedFlag else { lock.unlock(); return }
        positionStorage = point
        lock.unlock()
        send(.setPosition(x: Int32(point.x.rounded()), y: Int32(point.y.rounded())))
    }

    public func setPosition(_ position: (Int32, Int32)) {
        lock.lock()
        guard !closedFlag else { lock.unlock(); return }
        positionStorage = Vec2(Float(position.0), Float(position.1))
        lock.unlock()
        send(.setPosition(x: position.0, y: position.1))
    }

    public func setAlwaysOnTop(_ on: Bool) { send(.setAlwaysOnTop(on)) }
    public func resize(_ size: (Float, Float)) { send(.resize(width: size.0, height: size.1, animate: true)) }
    public func resizeInstant(_ size: (Float, Float)) { send(.resize(width: size.0, height: size.1, animate: false)) }

    /// Set a logical content frame. Supplying no spring requests an immediate jump.
    public func setFrame(_ frame: [Float], spring: Spring? = nil) {
        guard let frame = WindowFrame.sanitizeFrame(frame) else { return }
        let motion = spring.flatMap(WindowFrame.sanitizeSpring)
        send(.setFrame(WindowFrameRequest(
            origin: (frame[0], frame[1]), size: (frame[2], frame[3]), animate: motion != nil, spring: motion
        )))
    }

    public func setFrame(_ frame: WindowFrameRect, spring: Spring? = nil) {
        setFrame([frame.0, frame.1, frame.2, frame.3], spring: spring)
    }

    /// Current outer size including window borders and title bar, in points.
    public func outerSize() -> (Float, Float)? {
        let provider = lock.withLock { outerSizeProvider }
        return provider?()
    }

    func attachOuterSizeProvider(_ provider: @escaping @Sendable () -> (Float, Float)?) {
        lock.withLock { outerSizeProvider = provider }
    }

    /// Moves and resizes the outer frame in one request. Wayland applies
    /// the requested size and leaves positioning to the compositor.
    public func setOuterFrame(position: (Double, Double), size: (Float, Float)) {
        guard position.0.isFinite, position.1.isFinite,
              size.0.isFinite, size.1.isFinite, size.0 > 0, size.1 > 0 else { return }
        send(.setOuterFrame(x: position.0, y: position.1, width: size.0, height: size.1))
    }

    public func setOuterFrame(_ position: (Double, Double), _ size: (Float, Float)) {
        setOuterFrame(position: position, size: size)
    }

    public func zoom() { send(.zoom) }

    /// Owner totals and optional per-pool detail from the same renderer walk.
    public func residencySample() -> ResidencySample? {
        lock.withLock { gpuPublication?.sample }
    }

    public func residency() -> WindowResidency? { residencySample()?.residency }

    public func residencyDetail() -> ResidencyDetail { lock.withLock { gpuPublicationDetail } }

    public func setResidencyDetail(_ detail: ResidencyDetail) {
        lock.withLock {
            gpuPublicationDetail = detail
            if detail == .owners, let previous = gpuPublication?.sample, previous.layerPools != nil {
                gpuPublication?.sample = ResidencySample(residency: previous.residency)
            }
        }
    }

    public func gpuResourceUsage() -> GpuResourceUsage? { lock.withLock { gpuPublication?.usage } }

    func setGpuResourceUsage(_ usage: GpuResourceUsage?) {
        lock.withLock {
            if gpuPublication == nil, usage != nil { gpuPublication = GpuPublication() }
            gpuPublication?.usage = usage
        }
    }

    func syncGpuSnapshots(_ sample: ResidencySample?, usage: GpuResourceUsage?) {
        lock.withLock {
            if sample == nil, usage == nil { gpuPublication = nil; return }
            let slot = gpuPublication ?? GpuPublication()
            slot.sample = sample
            slot.usage = usage
            gpuPublication = slot
        }
    }
    public func center() { send(.center) }

    public func setTitle(_ newTitle: String) {
        lock.lock()
        guard !closedFlag else { lock.unlock(); return }
        titleStorage = newTitle
        lock.unlock()
        send(.setTitle(newTitle))
    }

    public func setTaskbar(_ state: TaskbarState) { send(.setTaskbar(state)) }
    public func flash(_ on: Bool) { requestAttention(on ? .informational : nil) }

    /// Signals attention without changing activation or visibility. Pass nil to cancel.
    public func requestAttention(_ attention: Attention?) {
        #if !os(WASI)
        send(.requestAttention(attention))
        #endif
    }

    /// When enabled, pointer input passes through the window's content to the window below.
    /// A bound Windows or Linux handle applies the change on its event thread before returning.
    /// On native Wayland, decorations can have independent input surfaces. Use a borderless
    /// window when the entire overlay should pass through pointer input.
    public func setClickThrough(_ clickThrough: Bool) throws {
        lock.lock()
        guard !closedFlag else { lock.unlock(); throw WindowHandleError.closed }
        let applier = clickThroughApplier
        lock.unlock()
        if let applier {
            try applier(clickThrough).get()
        } else {
            send(.setClickThrough(clickThrough))
        }
    }

    /// The live window frame and client area in physical pixels. Returns nil while unbound
    /// or on native Wayland, where the compositor does not expose a global window position.
    public func placement() -> WindowPlacement? {
        lock.lock()
        let provider = placementProvider
        lock.unlock()
        return provider?()
    }

    public func place(_ request: PlaceRequest) {
        lock.lock()
        guard !closedFlag else { lock.unlock(); return }
        if let pos = request.position {
            positionStorage = pos
        }
        visibleFlag = true
        lock.unlock()
        if let placeImpl {
            placeImpl(request)
        } else {
            if let position = request.position { setPosition(position) }
            if let size = request.size { resizeInstant((size.x, size.y)) }
        }
        if let display = request.display, let placement = request.placement {
            WindowHandleExtensionStore.shared.send(.placeDisplay(display, placement), for: self, place: request)
        }
        if placeImpl == nil {
            if request.activate { open() } else { show() }
        }
    }
}

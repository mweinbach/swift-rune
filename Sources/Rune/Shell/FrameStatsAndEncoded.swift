import Foundation
import RuneMotion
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
        urgentAdmitted: Bool = false
    ) {
        self.at = at
        self.presentReturned = presentReturned
        self.outcome = outcome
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

    public init(
        onFrameEncoded: ((FrameEncoded) -> Void)? = nil,
        onFrameDrawn: ((inout State, FrameEncoded, inout Tx) -> Void)? = nil,
        onInspectDrawn: ((Runtime<State>) -> Void)? = nil,
        drawnInterval: Double = 0.1,
        windowKey: String? = nil,
        trackSequence: Bool = false
    ) {
        self.onFrameEncoded = onFrameEncoded
        self.onFrameDrawn = onFrameDrawn
        self.onInspectDrawn = onInspectDrawn
        self.drawnInterval = max(0.0, drawnInterval)
        self.windowKey = windowKey
        self.trackSequence = trackSequence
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
    public var wanted: Bool { onFrameEncoded != nil }

    /// The sequence number the next reported frame will carry when sequence tracking is active (`FrameReports::next_seq`).
    public var nextSeq: UInt64? {
        (onFrameEncoded != nil || trackSequence) ? reportCount : nil
    }

    /// Captures a timestamp only when an `onFrameEncoded` hook is present (`FrameReports::stamp`).
    public func stamp() -> Double? {
        onFrameEncoded != nil ? RuneExecutionContext.hostUptime : nil
    }

    /// Sets the display refresh carried on subsequent reports until changed (`FrameReports::set_refresh`).
    public func setRefresh(_ hz: Double?) {
        guard onFrameEncoded != nil || trackSequence else { return }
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
        guard onFrameEncoded != nil || trackSequence else { return nil }
        let seq = reportCount
        if onFrameEncoded != nil {
            guard let at else { return nil }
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
            reportCount &+= 1
        }
        return seq
    }

    /// Records an `.unchanged` frame (`FrameReports::unchanged`).
    public func unchanged(presentsAt: Double? = nil) {
        guard onFrameEncoded != nil || trackSequence else { return }
        if onFrameEncoded != nil {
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
            reportCount &+= 1
        }
    }

    /// Records a `.skipped` frame (`FrameReports::skipped`).
    public func skipped() {
        guard onFrameEncoded != nil || trackSequence else { return }
        if onFrameEncoded != nil {
            record(
                FrameEncoded(
                    outcome: .skipped,
                    at: RuneExecutionContext.hostUptime,
                    window: windowKey,
                    seq: reportCount,
                    refreshHz: refreshHz
                )
            )
        } else {
            reportCount &+= 1
        }
    }

    /// Invokes `App::on_frame_drawn` unthrottled runtime inspector after a `Drawn` frame (`FrameReports::inspect`).
    public func inspect(_ runtime: Runtime<State>) {
        onInspectDrawn?(runtime)
    }

    /// Emits `onFrameEncoded` immediately (when set) and queues a drawn report if `outcome == .drawn`.
    public func record(_ encoded: FrameEncoded) {
        var entry = encoded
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

    public init(
        redraws: UInt64 = 0,
        unpaced: UInt64 = 0,
        presents: UInt64 = 0,
        skipped: UInt64 = 0,
        occluded: UInt64 = 0,
        timeouts: UInt64 = 0,
        outdated: UInt64 = 0,
        turns: UInt64 = 0,
        wakes: UInt64 = 0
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
            wakes: lhs.wakes &- rhs.wakes
        )
    }

    public var failedCount: UInt64 {
        occluded &+ timeouts &+ outdated
    }

    public func scaledPerSecond(elapsed: Double) -> SurfaceCounts {
        guard elapsed > 0 else { return SurfaceCounts() }
        func scale(_ v: UInt64) -> UInt64 {
            UInt64((Double(v) / elapsed).rounded())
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
            wakes: scale(wakes)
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
            "totals \(totals.presents) presents, \(totals.failedCount) failed, \(totals.skipped) skipped; pacing: \(pacing.label)"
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
    private let name: String
    private let useWallClock: Bool
    private var totals = SurfaceCounts()
    private var base = SurfaceCounts()
    private var rates = SurfaceCounts()
    private var started: Double
    private var pacing: Pacing = .idle
    private var waited: Bool = false
    private var spin: SpinState = .calm
    private var spinWarning: String?
    private var lastPublishedAt: Double? = nil

    public init(name: String, now: Double? = nil) {
        self.name = name
        self.useWallClock = (now == nil)
        self.started = now ?? ProcessInfo.processInfo.systemUptime
    }

    public func currentStats() -> SurfaceStats {
        lock.lock()
        defer { lock.unlock() }
        return SurfaceStats(
            name: name,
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
        lock.lock()
        defer { lock.unlock() }
        totals.redraws += 1
        if !paced && !waited {
            totals.unpaced += 1
        }
        waited = false
        return autoTickLocked(now: now)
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
        lock.lock()
        defer { lock.unlock() }
        totals.presents += 1
        return autoTickLocked(now: now)
    }

    @discardableResult
    public func skipped(now: Double? = nil) -> String? {
        lock.lock()
        defer { lock.unlock() }
        totals.skipped += 1
        return autoTickLocked(now: now)
    }

    @discardableResult
    public func failed(_ missed: SurfaceMissed, now: Double? = nil) -> String? {
        lock.lock()
        defer { lock.unlock() }
        switch missed {
        case .occluded: totals.occluded += 1
        case .timeout: totals.timeouts += 1
        case .outdated, .unconfigured: totals.outdated += 1
        }
        return autoTickLocked(now: now)
    }

    @discardableResult
    public func turn(woke: Bool, waited: Bool, now: Double? = nil) -> String? {
        lock.lock()
        defer { lock.unlock() }
        totals.turns += 1
        if woke { totals.wakes += 1 }
        self.waited = self.waited || waited
        return autoTickLocked(now: now)
    }

    public func setPacing(_ pacing: Pacing) {
        lock.lock()
        defer { lock.unlock() }
        self.pacing = pacing
    }

    @discardableResult
    public func tick(now: Double = ProcessInfo.processInfo.systemUptime) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return rollIfNeededLocked(now: now)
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
                let stats = SurfaceStats(name: name, totals: totals, rates: rates, pacing: pacing, spinWarning: nil)
                let msg = "rune: surface has spun for \(next) s, a bug in Rune: \(stats.summary())"
                spinWarning = msg
                RuneStandardIO.error(msg + "\n")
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
        if !running {
            return FrameClockStep(catchUp: 0.0, dt: FrameClock.resumeStep)
        }
        let step = min(clamped, FrameClock.resumeStep)
        return FrameClockStep(catchUp: max(0.0, clamped - step), dt: step)
    }
}

/// Cadence-preserving frame clock separating running motion catch-up from fresh motion startup
/// (`rune::frame::clock::FrameClock`).
public final class FrameClock {
    public static let resumeStep: Double = 1.0 / 120.0
    public static let maxGap: Double = 0.25

    private enum Phase {
        case idle(last: Double)
        case stepped(last: Double, startedAt: Double, hadRunning: Bool, starts: [TrackId])
        case presented(last: Double)
    }

    private var phase: Phase
    public private(set) var lastStep: FrameClockStep = FrameClockStep(catchUp: 0.0, dt: 0.0)

    public init(start: Double = 0.0) {
        self.phase = .idle(last: start)
    }

    public var lastTarget: Double {
        switch phase {
        case .idle(let last), .stepped(let last, _, _, _), .presented(let last):
            return last
        }
    }

    /// Clamps the clock ahead to at least `at` when a display-link target runs ahead.
    public func hold(at target: Double) {
        switch phase {
        case .idle(let last):
            phase = .idle(last: max(last, target))
        case .stepped(let last, let startedAt, let hadRunning, let starts):
            phase = .stepped(last: max(last, target), startedAt: startedAt, hadRunning: hadRunning, starts: starts)
        case .presented(let last):
            phase = .presented(last: max(last, target))
        }
    }

    /// Computes the `(catchUp, dt)` step for a frame at `at` given whether motion is `running`.
    public func frameStep(at target: Double, running: Bool) -> FrameClockStep {
        let prev = lastTarget
        let gap = max(0.0, target - prev)
        let step = FrameClockStep.split(gap: gap, running: running)
        lastStep = step
        let nextTarget = max(prev, target)
        phase = .stepped(last: nextTarget, startedAt: nextTarget, hadRunning: running, starts: [])
        return step
    }

    internal func recordStepStarts(_ starts: [TrackId]) {
        if case .stepped(let last, let startedAt, let hadRunning, _) = phase {
            phase = .stepped(last: last, startedAt: startedAt, hadRunning: hadRunning, starts: starts)
        }
    }

    internal func takePresentedDelay(done: Double) -> (late: Double, starts: [TrackId]) {
        switch phase {
        case .stepped(let last, _, _, let starts):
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

    static func reportWall(_ phase: FramePhase, _ wallMs: Double) {
        if CommitBudget.isOn {
            CommitBudget.add(phase, ms: wallMs)
        }
        InteractionTracker.recordActiveThreadPhase(phase.rawValue, ms: wallMs, when: InteractionGate.isOn)
    }

    static func take() -> [Double] {
        let totals = current
        let values = totals.values
        totals.values = [Double](repeating: 0, count: 2 * FRAME_PHASES)
        return values
    }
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

/// Accumulates wall + CPU duration into a `FramePhase` slot on the current thread.
public func recordFramePhase(_ phase: FramePhase, wallMs: Double, cpuMs: Double = 0.0) {
    FramePhaseStorage.record(phase, wallMs: wallMs, cpuMs: cpuMs)
}

/// Measures wall + thread CPU time of `body` and accumulates it into `phase`.
@inline(__always)
public func measureFramePhase<T>(_ phase: FramePhase, _ body: () throws -> T) rethrows -> T {
    let cpuStart = threadCpuMs()
    let wallStart = RuneExecutionContext.uptimeNanoseconds
    defer {
        let wallEnd = RuneExecutionContext.uptimeNanoseconds
        let wallMs = Double(wallEnd &- wallStart) / 1_000_000.0
        let cpuMs = max(0.0, threadCpuMs() - cpuStart)
        FramePhaseStorage.record(phase, wallMs: wallMs, cpuMs: cpuMs)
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
        guard hook != nil, source != nil else { return }
        if pending.count >= FRAME_PRESENT_MAX_PENDING {
            pending.removeFirst()
        }
        pending.append(PendingEntry(drawableSeq: drawableSeq, frameSeq: frameSeq, status: .waiting))
        drain()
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
        guard hook != nil, !pending.isEmpty, let source else { return }
        if watch == .idle {
            watch = .watching
        }
        scratch.removeAll(keepingCapacity: true)
        source.pollAndWatch(out: &scratch, watch: true)
        for (drawableSeq, presentedAt) in scratch {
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
    public var onWindowKey: ((WindowKeyEvent) -> Void)?
    public var onWindowFocus: ((WindowFocusEvent) -> Void)?

    public init(
        onFrameStage: ((FrameStageEvent) -> Void)? = nil,
        onWindowKey: ((WindowKeyEvent) -> Void)? = nil,
        onWindowFocus: ((WindowFocusEvent) -> Void)? = nil
    ) {
        self.onFrameStage = onFrameStage
        self.onWindowKey = onWindowKey
        self.onWindowFocus = onWindowFocus
    }

    public mutating func take() -> WindowObservability {
        let out = self
        self.onFrameStage = nil
        self.onWindowKey = nil
        self.onWindowFocus = nil
        return out
    }
}

private final class StageHookSlot {
    var hook: ((FrameStageEvent) -> Void)?
    let window: String?

    init(hook: @escaping (FrameStageEvent) -> Void, window: String?) {
        self.hook = hook
        self.window = window
    }
}

private final class ActiveStageSink {
    var hook: (FrameStageEvent) -> Void
    let window: String?
    let seq: UInt64?

    init(hook: @escaping (FrameStageEvent) -> Void, window: String?, seq: UInt64?) {
        self.hook = hook
        self.window = window
        self.seq = seq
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
    private var slot: StageHookSlot?
    private var previous: ActiveStageSink?

    fileprivate init(slot: StageHookSlot?, previous: ActiveStageSink?) {
        self.slot = slot
        self.previous = previous
    }

    /// Ends the active stage scope early. Idempotent.
    public func end() {
        guard let slot else { return }
        self.slot = nil
        let prev = self.previous
        self.previous = nil
        let current = StageThreadLocal.replaceSink(prev)
        if let current {
            slot.hook = current.hook
        }
    }

    deinit {
        end()
    }
}

/// RAII stage boundary guard (`frame::stage::StageGuard`). Emits `.begin` on creation and `.end` on `end()` or `deinit`.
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
    /// Whether an `onFrameStage` hook is active on the current thread.
    @inline(__always)
    public static var isActive: Bool {
        StageThreadLocal.isActive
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
            window: sink.window,
            seq: sink.seq
        )
        sink.hook(event)
    }
}

/// Live per-window observability hooks owned by a window host (`frame::stage::HostObservability`).
public final class HostObservability {
    private let stages: StageHookSlot?
    private var onKey: ((WindowKeyEvent) -> Void)?
    private var onFocus: ((WindowFocusEvent) -> Void)?
    public let windowKey: String?

    public init(_ obs: WindowObservability = WindowObservability(), windowKey: String? = nil) {
        self.windowKey = windowKey
        self.stages = obs.onFrameStage.map { StageHookSlot(hook: $0, window: windowKey) }
        self.onKey = obs.onWindowKey
        self.onFocus = obs.onWindowFocus
    }

    /// Whether an `onFrameStage` hook is registered (so `FrameReports` must track `seq`).
    public var wantsStages: Bool { stages != nil }

    /// Activates this window's `onFrameStage` hook on the current thread for the returned guard's lifetime.
    public func scopeStages(seq: UInt64?) -> StageScopeGuard {
        guard let slot = stages, let hook = slot.hook else {
            return StageScopeGuard(slot: nil, previous: nil)
        }
        slot.hook = nil
        let prev = StageThreadLocal.replaceSink(ActiveStageSink(hook: hook, window: slot.window, seq: seq))
        return StageScopeGuard(slot: slot, previous: prev)
    }

    /// Runs `body` with this window's `onFrameStage` hook active and tagged with `seq`.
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
        nanoseconds >= earlier.nanoseconds ? nanoseconds - earlier.nanoseconds : 0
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

/// GPU backend selection (`rune::GpuBackend`).
public enum GpuBackend: String, Sendable, Equatable, Codable {
    case auto
    case metal
    case vulkan
    case dx12
    case gl
    case webGpu
    case software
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
        Titlebar(height: height, trafficLights: (x, y))
    }

    /// macOS chrome derived from this titlebar over base `chrome`.
    public func macChrome(_ chrome: Chrome) -> Chrome {
        let y = max(0.0, (height - Chrome.trafficLightSize) / 2.0).rounded()
        let lights = trafficLightsOrigin ?? chrome.trafficLights ?? (16.0, y)
        return Chrome(fullSizeContent: true, trafficLights: lights, dragRegions: true)
    }
}

/// Window chrome insets reported in `Cx` (`rune::ChromeInsets`).
public struct ChromeInsets: Sendable, Equatable, Codable {
    public var leading: Float
    public var trailing: Float
    public var top: Float

    public var height: Float {
        get { top }
        set { top = max(0.0, newValue) }
    }

    public init(leading: Float = 0.0, trailing: Float = 0.0, top: Float = 0.0) {
        self.leading = max(0.0, leading)
        self.trailing = max(0.0, trailing)
        self.top = max(0.0, top)
    }

    public init(leading: Float = 0.0, trailing: Float = 0.0, height: Float) {
        self.leading = max(0.0, leading)
        self.trailing = max(0.0, trailing)
        self.top = max(0.0, height)
    }

    public static let zero = ChromeInsets()

    public func zoomed(_ k: Float) -> ChromeInsets {
        ChromeInsets(leading: leading / k, trailing: trailing / k, height: top / k)
    }

    public func bits() -> [UInt32] {
        [leading.bitPattern, trailing.bitPattern, top.bitPattern]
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
    public var visible: Bool
    public var position: (Int32, Int32)?
    public var physicalSize: (UInt32, UInt32)?
    public var aspectRatio: (Float, Float)?
    public var resizeAnchor: ResizeAnchor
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
        visible: Bool = true,
        position: (Int32, Int32)? = nil,
        physicalSize: (UInt32, UInt32)? = nil,
        aspectRatio: (Float, Float)? = nil,
        resizeAnchor: ResizeAnchor = .topLeft,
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
        self.visible = visible
        self.position = position
        self.physicalSize = physicalSize
        self.aspectRatio = aspectRatio
        self.resizeAnchor = resizeAnchor
        self.colorScheme = colorScheme
        self.windowBackdrop = windowBackdrop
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
        documentEdited: Bool? = nil
    ) {
        self.fullSizeContentView = fullSizeContentView
        self.titlebarAppearsTransparent = titlebarAppearsTransparent
        self.hidesTitle = hidesTitle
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
        self.representedFile = representedFile
        self.titleFromFile = titleFromFile
        self.documentEdited = documentEdited
    }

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
        var copy = self; copy.representedFile = path; return copy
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
    public var display: DisplayTarget?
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
        self.placement = placement
        self.activate = activate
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
        case unbound(queued: [WindowHandleRequest])
        case bound(slot: Int, dispatch: @Sendable (Int, WindowHandleRequest) -> Void)
    }

    public let key: String

    private let lock = NSLock()
    private var route: Route
    private var visibleFlag: Bool
    private var titleStorage: String
    private var positionStorage: Vec2?
    private var readyFlag = false
    private var numberStorage: UInt32 = 0
    private var statsStorage = WindowSurfaceStats()
    private var liveMeter: SurfaceMeter?
    private var placementProvider: (() -> WindowPlacement?)?
    private var clickThroughApplier: ((Bool) -> Result<Void, Error>)?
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
        onPlace: @escaping @Sendable (PlaceRequest) -> Void = { _ in }
    ) {
        self.key = title
        self.titleStorage = title
        self.visibleFlag = isVisible
        self.positionStorage = position
        self.placeImpl = onPlace
        self.route = .bound(slot: 0) { _, request in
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
        lock.lock()
        let pending: [WindowHandleRequest]
        if case .unbound(let queued) = route {
            pending = queued
        } else {
            pending = []
        }
        route = .bound(slot: slot, dispatch: dispatch)
        self.placementProvider = placementProvider
        self.clickThroughApplier = clickThroughApplier
        lock.unlock()

        for req in pending {
            dispatch(slot, req)
        }
    }

    /// Marks native teardown without discarding future queued requests (`WindowHandle::unbind`).
    public func unbind() {
        lock.lock()
        readyFlag = false
        if let liveMeter { statsStorage = liveMeter.currentStats() }
        liveMeter = nil
        numberStorage = 0
        placementProvider = nil
        clickThroughApplier = nil
        route = .unbound(queued: [])
        lock.unlock()
    }

    public func setReady(_ ready: Bool) {
        lock.lock()
        readyFlag = ready
        lock.unlock()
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
        return queued.map { (slot: 0, request: $0) }
    }

    public var headlessPending: Bool {
        lock.lock()
        defer { lock.unlock() }
        guard case .unbound(let queued) = route else {
            return false
        }
        return !queued.isEmpty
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

    private func send(_ request: WindowHandleRequest) {
        lock.lock()
        let activeDispatch: ((Int, WindowHandleRequest) -> Void)?
        let activeSlot: Int
        switch route {
        case .bound(let slot, let dispatch):
            activeDispatch = dispatch
            activeSlot = slot
        case .unbound(var queued):
            queued.append(request)
            route = .unbound(queued: queued)
            activeDispatch = nil
            activeSlot = 0
        }
        lock.unlock()

        activeDispatch?(activeSlot, request)
    }

    public func focus() { send(.focus) }
    public func open() { send(.open) }

    public func close() {
        updateVisibility(false)
        send(.close)
    }

    public func minimize() { send(.minimize) }

    public func show() { setVisible(true) }
    public func hide() { setVisible(false) }

    public func setVisible(_ visible: Bool) {
        updateVisibility(visible)
        send(visible ? .show : .hide)
    }

    internal func updateVisibility(_ visible: Bool) {
        lock.lock()
        visibleFlag = visible
        lock.unlock()
    }

    public func setPosition(_ point: Vec2) {
        lock.lock()
        positionStorage = point
        lock.unlock()
        send(.setPosition(x: Int32(point.x.rounded()), y: Int32(point.y.rounded())))
    }

    public func setPosition(_ position: (Int32, Int32)) {
        lock.lock()
        positionStorage = Vec2(Float(position.0), Float(position.1))
        lock.unlock()
        send(.setPosition(x: position.0, y: position.1))
    }

    public func setAlwaysOnTop(_ on: Bool) { send(.setAlwaysOnTop(on)) }
    public func resize(_ size: (Float, Float)) { send(.resize(width: size.0, height: size.1, animate: true)) }
    public func resizeInstant(_ size: (Float, Float)) { send(.resize(width: size.0, height: size.1, animate: false)) }
    public func center() { send(.center) }

    public func setTitle(_ newTitle: String) {
        lock.lock()
        titleStorage = newTitle
        lock.unlock()
        send(.setTitle(newTitle))
    }

    public func setTaskbar(_ state: TaskbarState) { send(.setTaskbar(state)) }
    public func flash(_ on: Bool) { send(.flash(on)) }

    /// When enabled, pointer input passes through the window's content to the window below.
    /// A bound Windows or Linux handle applies the change on its event thread before returning.
    /// On native Wayland, decorations can have independent input surfaces. Use a borderless
    /// window when the entire overlay should pass through pointer input.
    public func setClickThrough(_ clickThrough: Bool) throws {
        lock.lock()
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
            if request.activate { open() } else { show() }
        }
    }
}

import Foundation
import RunePerf

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif os(Windows)
import CRuneWin32
#endif

// MARK: - Commit Budget (tooling/perf_warn/budget.rs)

/// Opt-in commit duration budget logger (`RUNE_COMMIT_BUDGET_MS=N`).
public enum CommitBudget {
    public static func configuredBudgetMs() -> Double? {
        guard let raw = ProcessInfo.processInfo.environment["RUNE_COMMIT_BUDGET_MS"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              let ms = Double(raw), ms > 0 else {
            return nil
        }
        return ms
    }

    /// Formats one over-budget commit line (`perf_warn/budget.rs::report`).
    public static func report(
        totalMs: Double,
        budgetMs: Double,
        phases: [Double],
        why: UInt16,
        leftOut: UInt32
    ) -> String {
        let view = phases.count > 0 ? phases[0] : 0
        let layout = phases.count > 2 ? phases[2] : 0
        let text = phases.count > 3 ? phases[3] : 0
        let apply = phases.count > 5 ? phases[5] : 0
        let parts: [(String, Double)] = [
            ("the view", view),
            ("layout", max(0, layout - text)),
            ("text", text),
            ("apply", apply),
        ]
        // Iterator::max_by selects the last phase when two costs tie.
        let top = parts.reversed().max(by: { $0.1 < $1.1 }).flatMap { $0.1 > 0 ? $0 : nil }
        let whyNames = CommitWhy.names(why)

        var line = String(format: "rune: commit took %.1f ms, over RUNE_COMMIT_BUDGET_MS=", totalMs)
            + rustDisplay(budgetMs)
            + String(format: ": view %.1f, layout %.1f (text %.1f), apply %.1f ms", view, layout, text, apply)
        if let top {
            let pct = totalMs > 0 ? (100.0 * top.1 / totalMs) : 0
            line += String(format: "; most in %@ (%.0f%%)", top.0, pct)
        }
        for (index, name) in whyNames.enumerated() {
            line += index == 0 ? "; committed for " : ", "
            line += name
        }
        if leftOut > 0 {
            line += " (\(leftOut) more over budget since the last line)"
        }
        return line
    }
}

// MARK: - Commit Meter (tooling/perf_warn/commits.rs)

/// Detects scroll-frame over-committing, instant-scroll misuse, and hover-on-many-rows state churn.
public final class CommitMeter {
    public static let commitsThreshold: UInt32 = 6
    public static let shareDivisor: UInt32 = 4
    public static let instantFramesThreshold: UInt32 = 8
    public static let hoverRowsThreshold: Int = 8

    public enum Cause: Equatable, Sendable {
        case poll
        case handler(String)
        case read
    }

    private struct Source {
        let site: String
        let cause: Cause
        let subject: String?
        let fileLine: String?
    }

    private var sources: [Source] = []
    private var frames: UInt32 = 0
    private var counts: [String: UInt32] = [:]
    private var instantStreak: UInt32 = 0
    public private(set) var viewCommits: UInt64 = 0
    private var hoverRows: [String: [String]] = [:]

    public init() {}

    /// Records that a committing measure pass actually ran the app's view (as opposed to a
    /// pure relayout or view-skipping virtual-row remount, `commits.rs::view_commit`).
    @inline(__always)
    public func viewCommit() {
        if viewCommits < .max { viewCommits += 1 }
    }

    public func poll() {
        sources.append(Source(site: "poll", cause: .poll, subject: nil, fileLine: nil))
    }

    public func handler(name: String, path: String? = nil, at siteKey: String? = nil) {
        let site: String
        if let siteKey {
            site = "\(name) \(siteKey)"
        } else if let path {
            site = PerfWarn.handlerSite(name: name, path: path)
        } else {
            site = name
        }
        if let siteKey, let path, (name == "on_hover" || name == "on_hover_change") {
            recordHoverRow(name: name, at: siteKey, path: path)
        }
        sources.append(Source(site: site, cause: .handler(name), subject: path, fileLine: siteKey))
    }

    public func read(key: String, at siteKey: String? = nil) {
        sources.append(Source(site: "read \(key)", cause: .read, subject: key, fileLine: siteKey))
    }

    private func recordHoverRow(name: String, at siteKey: String, path: String) {
        if let rows = hoverRows[siteKey], rows.count >= Self.hoverRowsThreshold || rows.contains(path) { return }
        hoverRows[siteKey, default: []].append(path)
        guard let rows = hoverRows[siteKey], rows.count == Self.hoverRowsThreshold,
              let example = rows.first else { return }
        PerfWarn.warnOnce(site: "hover rows \(siteKey)") {
            "`\(name)` set at \(siteKey) committed the view for \(Self.hoverRowsThreshold) elements (as \"\(example)\"): each one the pointer crosses runs the whole view; \(Self.handlerFix(name))"
        }
    }

    public func frameEnds(scrolling: Bool, committed: Bool, instantKey: String? = nil) {
        defer { sources.removeAll(keepingCapacity: true) }

        if let key = instantKey, committed {
            if instantStreak < .max { instantStreak += 1 }
            if instantStreak == Self.instantFramesThreshold {
                PerfWarn.warnOnce(site: "instant scroll \(key)") {
                    "an instant scroll (`Tx::scroll_to_instant`, `scroll_to_y`, `scroll_key_to`) moved \"\(key)\" on \(Self.instantFramesThreshold) frames in a row, each with a commit: an app stepping its own glide this way runs the view every frame; glide with `Tx::scroll_to_with(key, x, y, spring)`, which runs on Rune's clock with no commits"
                }
            }
        } else {
            instantStreak = 0
        }

        if !scrolling {
            frames = 0
            counts.removeAll(keepingCapacity: true)
            return
        }
        if frames < .max { frames += 1 }
        guard committed else { return }

        var seen = Set<String>()
        for s in sources {
            guard seen.insert(s.site).inserted else { continue }
            if counts[s.site, default: 0] < .max { counts[s.site, default: 0] += 1 }
            guard let nextCount = counts[s.site] else { continue }
            if nextCount >= Self.commitsThreshold && UInt64(nextCount) * UInt64(Self.shareDivisor) >= UInt64(frames) {
                let capturedFrames = frames
                PerfWarn.warnOnce(site: "scroll commit \(s.site)") {
                    Self.scrollCommitMessage(source: s, count: nextCount, frames: capturedFrames)
                }
            }
        }
    }

    private static func scrollCommitMessage(source s: Source, count: UInt32, frames: UInt32) -> String {
        let atSuffix = s.fileLine.map { " (set at \($0))" } ?? ""
        let subject = s.subject ?? ""
        let who: String
        let fix: String
        switch s.cause {
        case .poll:
            who = "`poll` returned true and"
            fix = "return true only when visible state changed; to act on where a scroll stops, wait until it has been still a moment (`Tx::wake_after`), and follow it frame by frame with `El::on_scroll_offset` and live values"
        case .read:
            let atPart = s.fileLine.map { " at \($0)" } ?? ""
            let stripped = LayoutReadConstants.stripWindowPrefix(subject)
            let isAnchor = !stripped.scrolled && subject.hasPrefix(LayoutReadConstants.anchorPrefix)
            let anchorKey = isAnchor ? String(subject.dropFirst(LayoutReadConstants.anchorPrefix.count)) : nil
            func splitScoped(_ raw: String) -> (scope: String?, key: String) {
                if let sep = raw.firstIndex(of: "\u{0}") {
                    return (String(raw[..<sep]), String(raw[raw.index(after: sep)...]))
                }
                return (nil, raw)
            }
            if stripped.scrolled {
                let (scope, target) = splitScoped(stripped.key)
                if let scope {
                    who = "the view's `Cx::window_layout_in` read of \"\(target)\" in \"\(scope)\"\(atPart) moved and"
                } else {
                    who = "the view's `Cx::window_layout` read of \"\(target)\"\(atPart) moved and"
                }
                fix = "read `Cx::layout_size` or `Cx::layout` (unscrolled) unless the view needs where the element is in the window, and then only through `window_layout_with` and what it computes"
            } else if let anchorKey {
                who = "the view's `Cx::anchor_placement` read of \"\(anchorKey)\"\(atPart) moved and"
                fix = "read only what the view needs (`Cx::layout_size`, `Cx::layout_with`), or follow it with `El::on_layout_tx` and a live value"
            } else {
                let (scope, target) = splitScoped(subject)
                if let scope {
                    who = "the view's scoped layout read of \"\(target)\" in \"\(scope)\"\(atPart) moved and"
                } else {
                    who = "the view's layout read of \"\(target)\"\(atPart) moved and"
                }
                fix = "read only what the view needs (`Cx::layout_size`, `Cx::layout_with`), or follow it with `El::on_layout_tx` and a live value"
            }
        case .handler(let name):
            who = "`\(name)` on \"\(subject)\"\(atSuffix)"
            fix = handlerFix(name)
        }
        return "\(who) committed the view on \(count) of \(frames) frames of a scroll: \(fix)"
    }

    private static func handlerFix(_ name: String) -> String {
        switch name {
        case "on_hover", "on_hover_change":
            return "paint hover with `El::hover`, `hover_group` and `group_*` styles (`hover_alone` for a target inside a lit row) instead of state, or say `Tx::live_only` when the handler only sets live values"
        case "on_layout_tx", "on_drawn_layout_tx", "on_pointer_move_local", "on_wheel":
            return "when the handler only moves live values or bookkeeping, say `Tx::live_only` (`on_layout` and `on_drawn_layout` take one in their `_tx` forms)"
        case "on_visible_rows", "on_fully_visible_rows", "on_visible_rows_detail":
            return "return true only when the visible range changed what the view shows"
        default:
            return "say `Tx::live_only` when the handler changes nothing the view reads"
        }
    }
}

// MARK: - Idle Meter (tooling/perf_warn/idle.rs)

/// Detects idle redraw streaks and `poll` returning `true` without changing rendered pixels/instances.
public final class IdleMeter {
    public static let pollFramesThreshold: UInt32 = 30
    public static let idleFramesThreshold: UInt32 = 120
    public static let idleSecondsThreshold: Double = 2.0

    public struct DrawnSnapshot: Sendable {
        public var instances: [UInt8]
        public var surfaceKey: UInt64
        public var opaque: Bool

        public init(instances: [UInt8], surfaceKey: UInt64, opaque: Bool = false) {
            self.instances = instances
            self.surfaceKey = surfaceKey
            self.opaque = opaque
        }
    }

    internal enum WokeReason: Equatable {
        case live(polled: Bool)
        case timer
        case timerLive
        case timerPoll

        var label: String {
            switch self {
            case .timerPoll: return "a `wake_after` loop whose `poll` returns true"
            case .timer: return "a `wake_after` loop"
            case .timerLive: return "a `wake_after` loop and a live value"
            case .live: return "a live value"
            }
        }
    }

    internal enum StreakState: Equatable {
        case watching
        case counting(from: Double, frames: UInt32, woke: WokeReason)
    }

    internal struct IdleReading {
        var clock: Double
        var quiet: Bool
        var animating: Bool
        var same: Bool?
        var timer: Bool
        var live: Bool
        var polled: Bool
    }

    private struct Start {
        let quiet: Bool
        let timer: Bool
        let live: Bool
    }

    private var currentStart: Start?
    private var polledFlag = false
    private var lastQuiet: (instances: [UInt8], key: UInt64)?
    private var pollStreak: UInt32 = 0
    private var idleStreak: StreakState = .watching

    public init() {}

    @discardableResult
    public func polled(_ changed: Bool) -> Bool {
        if changed { polledFlag = true }
        return changed
    }

    public func begins(quiet: Bool, timer: Bool, live: Bool) {
        currentStart = Start(quiet: quiet, timer: timer, live: live)
    }

    public func ends(clock: Double, animating: Bool, drawn: DrawnSnapshot, windowName: String? = nil) {
        observeFrame(clock: clock, animating: animating, drawn: drawn, windowName: windowName)
    }

    func observeFrame(clock: Double, animating: Bool, drawn snapshot: @autoclosure () -> DrawnSnapshot, windowName: String?) {
        guard let start = currentStart else { return }
        currentStart = nil
        let wasPolled = polledFlag
        polledFlag = false

        let drawn = start.quiet ? snapshot() : nil
        let quiet = drawn.map { !$0.opaque } ?? false
        var sameDraw: Bool?
        if quiet, let drawn {
            sameDraw = lastQuiet.map { $0.key == drawn.surfaceKey && $0.instances == drawn.instances }
            lastQuiet = (drawn.instances, drawn.surfaceKey)
        } else {
            lastQuiet = nil
        }
        let same = sameDraw.map { $0 && !animating }
        let siteSuffix = windowName.map { " \"\($0)\"" } ?? ""

        if wasPolled && same == true {
            pollStreak += 1
        } else {
            pollStreak = 0
        }
        if pollStreak == Self.pollFramesThreshold {
            PerfWarn.warnOnce(site: "idle-poll\(siteSuffix)") {
                let win = siteSuffix.isEmpty ? "" : " of window\(siteSuffix)"
                return "`poll`\(win) returned true but nothing changed (\(Self.pollFramesThreshold) frames in a row); return true only when visible state changed"
            }
        }

        if let (woke, secs) = stepIdle(
            clock: clock,
            quiet: quiet,
            animating: animating,
            same: same,
            timer: start.timer,
            live: start.live,
            polled: wasPolled
        ) {
            PerfWarn.warnOnce(site: "idle-draw\(siteSuffix)") {
                String(
                    format: "idle window%@ still drawing: check `wake_after` loops (%u frames in %.1f s with no input, motion or visible change, woken by %@)",
                    siteSuffix, Self.idleFramesThreshold, secs, woke.label
                )
            }
        }
    }

    private func stepIdle(
        clock: Double,
        quiet: Bool,
        animating: Bool,
        same: Bool?,
        timer: Bool,
        live: Bool,
        polled: Bool
    ) -> (WokeReason, Double)? {
        Self.stepIdleReading(
            &idleStreak,
            reading: IdleReading(
                clock: clock,
                quiet: quiet,
                animating: animating,
                same: same,
                timer: timer,
                live: live,
                polled: polled
            )
        )
    }

    internal static func stepIdleReading(_ streak: inout StreakState, reading r: IdleReading) -> (WokeReason, Double)? {
        if !r.quiet || r.animating || r.same == false {
            streak = .watching
            return nil
        }
        guard r.same != nil, (r.timer || r.live) else { return nil }

        let from: Double
        let prevFrames: UInt32
        let prevWoke: WokeReason?
        if case let .counting(f, cnt, w) = streak, !(r.clock - f > Self.idleSecondsThreshold) {
            from = f
            prevFrames = cnt
            prevWoke = w
        } else {
            from = r.clock
            prevFrames = 0
            prevWoke = nil
        }

        let hadTimer: Bool
        let hadLive: Bool
        let hadPolled: Bool
        switch prevWoke {
        case .timer:
            (hadTimer, hadLive, hadPolled) = (true, false, false)
        case .timerLive:
            (hadTimer, hadLive, hadPolled) = (true, true, false)
        case .timerPoll:
            (hadTimer, hadLive, hadPolled) = (true, false, true)
        case .live(let p):
            (hadTimer, hadLive, hadPolled) = (false, true, p)
        case nil:
            (hadTimer, hadLive, hadPolled) = (false, false, false)
        }

        let isTimer = r.timer || hadTimer
        let isLive = r.live || hadLive
        let isPolled = r.polled || hadPolled
        let nextWoke: WokeReason
        switch (isTimer, isLive, isPolled) {
        case (true, _, true): nextWoke = .timerPoll
        case (true, false, false): nextWoke = .timer
        case (true, true, false): nextWoke = .timerLive
        case (false, _, _): nextWoke = .live(polled: isPolled)
        }

        let nextFrames = prevFrames + 1
        streak = .counting(from: from, frames: nextFrames, woke: nextWoke)
        if nextFrames == Self.idleFramesThreshold {
            return (nextWoke, r.clock - from)
        }
        return nil
    }
}

// MARK: - RunQ & Stall Check (tooling/perf_warn/runq.rs)

public enum PerfRunQ {
    public static let stallMs: Double = 8.0
    public static let stallCPURatio: Double = 4.0

    private static let probeLock = NSLock()
    nonisolated(unsafe) private static var probeCallCount: Int = 0
    nonisolated(unsafe) private static var loadCache: (atNs: UInt64, busy: Bool)? = nil

    public static func takeProbeCalls() -> Int {
        probeLock.lock()
        let count = probeCallCount
        probeCallCount = 0
        probeLock.unlock()
        return count
    }

    /// Returns true if the 1-minute system load average meets or exceeds logical core count.
    /// Consulted only on the cold slow-callback path (`runq.rs::overloaded`, commit `223cf604c`).
    public static func overloaded() -> Bool {
        probeLock.lock()
        probeCallCount += 1
        let nowNs = RuneExecutionContext.uptimeNanoseconds
        if let cached = loadCache, nowNs >= cached.atNs, (nowNs - cached.atNs) < 5_000_000_000 {
            let busy = cached.busy
            probeLock.unlock()
            return busy
        }
        probeLock.unlock()

        #if (os(macOS) && canImport(Darwin)) || (os(Linux) && canImport(Glibc) && !os(Android))
        var load: Double = 0
        let got = getloadavg(&load, 1)
        let cores = max(1, ProcessInfo.processInfo.processorCount)
        let busy = got == 1 && load >= Double(cores)
        probeLock.lock()
        loadCache = (nowNs, busy)
        probeLock.unlock()
        return busy
        #else
        return false
        #endif
    }

    /// Returns per-thread run-queue wait time (ms) where the OS exposes it; `nil` on Darwin.
    public static func waitMs() -> Double? {
        #if os(Linux)
        if let raw = try? String(contentsOfFile: "/proc/thread-self/schedstat", encoding: .utf8) {
            let parts = raw.split(whereSeparator: \.isWhitespace)
            if parts.count >= 2, let waitNs = UInt64(parts[1]) {
                return Double(waitNs) / 1_000_000.0
            }
        }
        #endif
        return nil
    }

    /// Computes blocked wall ms if the callback blocked rather than computed or waited in the run queue.
    public static func majorPageFaults() -> UInt64? {
        ProcessTimingProbes.majorPageFaults()
    }

    public static func majorPageFaultsDelta(before: UInt64?, after: UInt64?) -> UInt64 {
        guard let before, let after, after >= before else { return 0 }
        return after - before
    }

    public static func blockedMs(wallMs: Double, cpuMs: Double, waitMs: Double?, loaded: Bool,
                                 majorFaults: UInt64 = 0) -> Double? {
        guard majorFaults == 0, wallMs.isFinite, wallMs > stallMs, cpuMs.isFinite,
              waitMs?.isFinite ?? !loaded else { return nil }
        let clampedWait = max(0.0, min(wallMs, waitMs ?? 0.0))
        let blocked = wallMs - clampedWait
        return (blocked > stallMs && blocked > stallCPURatio * cpuMs) ? blocked : nil
    }
}

// MARK: - Launch Report (tooling/perf_warn/launch.rs)

public enum PerfLaunch {
    public static let appThresholdMs: Double = 100.0

    public static func report(setupMs: Double, initMs: Double, viewMs: Double, totalMs: Double) -> String? {
        guard setupMs + initMs + viewMs > appThresholdMs else { return nil }
        let runeMs = max(0.0, totalMs - setupMs - initMs - viewMs)
        let parts: [(Double, String)] = [
            (setupMs, "setup in `main` before `run`"),
            (initMs, "`init`"),
            (viewMs, "the first `view`"),
        ]
        let slowest = parts.reversed().max(by: { $0.0 < $1.0 })?.1 ?? ""
        return String(
            format: "first frame took %.0f ms (setup %.0f ms, init %.0f ms, first view %.0f ms, window and GPU %.0f ms); the slowest is %@: start slow work from `on_ready`",
            totalMs, setupMs, initMs, viewMs, runeMs, slowest
        )
    }

    /// How long this process has been running according to the OS (`perf_warn::launch::process_age`).
    public static func processAge() -> TimeInterval? {
        #if os(Linux) || os(Windows)
        return systemProcessAge() // d47072718 (Linux sub-ms), Windows GetProcessTimes: ProcessAge.swift
        #elseif os(macOS)
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        let rc = mib.withUnsafeMutableBufferPointer { buf in
            sysctl(buf.baseAddress, u_int(buf.count), &info, &size, nil, 0)
        }
        guard rc == 0 else { return nil }
        let startTv = info.kp_proc.p_starttime
        var nowTv = timeval()
        guard gettimeofday(&nowTv, nil) == 0 else { return nil }
        let elapsed = Double(nowTv.tv_sec - startTv.tv_sec) + Double(nowTv.tv_usec - startTv.tv_usec) / 1_000_000.0
        return max(0.0, elapsed)
        #elseif os(WASI)
        // In a browser, the page's age since its navigation started (upstream edb36c63f).
        return RunePageClock.pageAge()
        #else
        return nil
        #endif
    }
}

// MARK: - PerfWarn Top-Level & Per-Window Watch (tooling/perf_warn.rs)

public enum PerfWarn {
    public static let overbuildRows: Int = 200
    public static let overbuildRatio: Int = 4

    internal final class WarningLog: @unchecked Sendable {
        fileprivate let lock = NSLock()
        fileprivate var warnedSites: Set<String> = []
        fileprivate var lines: [String] = []
        fileprivate var enabledOverride: Bool?
    }

    /// Deterministic fake clock sample for `Stall` tests (`perf_warn.rs::FakeStallClock`, commit `46fe77da1`).
    public struct FakeStallSample: Sendable, Equatable {
        public var wallMs: Double
        public var cpuMs: Double?
        public var waitMs: Double?
        public var majorFaults: UInt64?

        public init(wallMs: Double = 0.0, cpuMs: Double? = 0.0, waitMs: Double? = 0.0,
                    majorFaults: UInt64? = 0) {
            self.wallMs = wallMs
            self.cpuMs = cpuMs
            self.waitMs = waitMs
            self.majorFaults = majorFaults
        }
    }

    public final class FakeStallClockBox: @unchecked Sendable {
        private let lock = NSLock()
        private var sample: FakeStallSample

        public init(initial: FakeStallSample = FakeStallSample()) {
            self.sample = initial
        }

        public func current() -> FakeStallSample {
            lock.withLock { sample }
        }

        public func advance(wallMs: Double, cpuMs: Double, waitMs: Double? = 0.0, majorFaults: UInt64? = 0) {
            lock.withLock {
                sample.wallMs += wallMs
                sample.cpuMs = sample.cpuMs.map { $0 + cpuMs }
                if let a = sample.waitMs, let b = waitMs {
                    sample.waitMs = a + b
                } else {
                    sample.waitMs = nil
                }
                if let a = sample.majorFaults, let b = majorFaults {
                    let sum = a.addingReportingOverflow(b)
                    sample.majorFaults = sum.overflow ? .max : sum.partialValue
                } else {
                    sample.majorFaults = nil
                }
            }
        }

        public func advanceWithoutCpu(wallMs: Double) {
            lock.withLock {
                sample.wallMs += wallMs
                sample.cpuMs = nil
            }
        }
    }

    @TaskLocal public static var fakeStallClock: FakeStallClockBox? = nil

    private static let processLog = WarningLog()
    @TaskLocal internal static var testLog: WarningLog?
    private static var log: WarningLog { testLog ?? processLog }

    /// Evaluates whether a `RUNE_PERF_WARN` env string enables warnings (`perf_warn.rs::enabled_for`).
    public static func enabledFor(_ envValue: String?) -> Bool {
        envValue != "0"
    }

    internal static var testEnabledOverride: Bool? {
        get {
            let log = self.log
            return log.lock.withLock { log.enabledOverride }
        }
        set {
            let log = self.log
            log.lock.withLock { log.enabledOverride = newValue }
        }
    }

    public static var isEnabled: Bool {
        if let override = testEnabledOverride {
            return override
        }
        return testLog != nil || configuredWarnings
    }

    private static let configuredWarnings: Bool = {
        let setting = ProcessInfo.processInfo.environment["RUNE_PERF_WARN"]
        #if DEBUG
        return enabledFor(setting)
        #else
        return setting == "1"
        #endif
    }()

    /// Initializes the cached `RUNE_PERF_WARN` flag up front so the first timed callback does not
    /// heap-allocate while reading the environment variable (`perf_warn::warm`, `#1283`).
    @inline(__always)
    internal static func warm() {
        _ = configuredWarnings
    }

    /// Returns the calling thread's user + system CPU time in milliseconds, when available.
    public static func threadCpuMs() -> Double? {
        Rune.threadCpuNs().map { $0 / 1e6 }
    }

    /// Captures a raw per-thread CPU mark in nanoseconds (`frame::profile::thread_cpu_mark`).
    public static func currentThreadCpuMark() -> ThreadCpuMark? {
        Rune.threadCpuMark()
    }

    /// Returns elapsed thread CPU nanoseconds since `mark`, or `nil` when unavailable.
    public static func threadCpuSince(_ mark: ThreadCpuMark) -> Double? {
        Rune.threadCpuSince(mark)
    }

    /// Times one app callback on the main thread and emits a single warning per site if blocked
    /// on wall time rather than computing (`perf_warn::Stall`, commits `ef558f4da`, `223cf604c`, `46fe77da1`).
    public struct Stall {
        private enum Stamp {
            case real(wallStartNs: UInt64, cpuMark: ThreadCpuMark, faults: UInt64?)
            case fake(FakeStallSample)
        }

        private let stamp: Stamp?

        private init(stamp: Stamp?) {
            self.stamp = stamp
        }

        public static func start() -> Stall {
            guard PerfWarn.isEnabled else {
                return Stall(stamp: nil)
            }
            if let clock = PerfWarn.fakeStallClock {
                return Stall(stamp: .fake(clock.current()))
            }
            // Count faults incurred while reading either clock in this window.
            let faults = PerfRunQ.majorPageFaults()
            guard let mark = PerfWarn.currentThreadCpuMark() else {
                return Stall(stamp: nil)
            }
            return Stall(stamp: .real(wallStartNs: RuneExecutionContext.uptimeNanoseconds, cpuMark: mark, faults: faults))
        }

        public func end(overloaded: Bool? = nil, _ what: () -> (site: String, name: String)) {
            guard let stamp else { return }
            switch stamp {
            case let .real(wallStartNs, cpuMark, faults):
                let nowNs = RuneExecutionContext.uptimeNanoseconds
                let wallMs = Double(nowNs >= wallStartNs ? nowNs - wallStartNs : 0) / 1_000_000.0
                guard wallMs > PerfRunQ.stallMs else { return }
                let cpuMs = PerfWarn.threadCpuSince(cpuMark).map { $0 / 1_000_000.0 }
                let endFaults = faults.flatMap { _ in PerfRunQ.majorPageFaults() }
                Self.endSlowMeasured(
                    wallMs: wallMs,
                    cpuMs: cpuMs,
                    waitedMs: nil,
                    loaded: overloaded ?? PerfRunQ.overloaded(),
                    majorFaults: PerfRunQ.majorPageFaultsDelta(before: faults, after: endFaults),
                    what: what
                )
            case let .fake(before):
                guard let after = PerfWarn.fakeStallClock?.current() else { return }
                let wallMs = after.wallMs - before.wallMs
                guard wallMs > PerfRunQ.stallMs else { return }
                let cpuMs: Double? = if let a = before.cpuMs, let b = after.cpuMs { max(0.0, b - a) } else { nil }
                let waitedMs: Double? = if let a = before.waitMs, let b = after.waitMs { max(0.0, b - a) } else { nil }
                Self.endSlowMeasured(
                    wallMs: wallMs,
                    cpuMs: cpuMs,
                    waitedMs: waitedMs,
                    loaded: overloaded ?? false,
                    majorFaults: PerfRunQ.majorPageFaultsDelta(before: before.majorFaults, after: after.majorFaults),
                    what: what
                )
            }
        }

        private static func endSlowMeasured(
            wallMs: Double,
            cpuMs: Double?,
            waitedMs: Double?,
            loaded: Bool,
            majorFaults: UInt64,
            what: () -> (site: String, name: String)
        ) {
            // Without a thread CPU reading, computing cannot be distinguished from blocking: stay quiet.
            guard let cpuMs else { return }
            guard let blocked = PerfRunQ.blockedMs(wallMs: wallMs, cpuMs: cpuMs, waitMs: waitedMs,
                                                 loaded: loaded, majorFaults: majorFaults) else {
                return
            }
            let (site, name) = what()
            PerfWarn.warnOnce(site: "stall \(site)") {
                let queuedPart = (waitedMs.flatMap { $0 >= 1.0 ? $0 : nil }).map { String(format: ", waited %.0f ms for a core", $0) } ?? ""
                return String(
                    format: "%@ blocked %.0f ms (CPU %.0f ms%@) on the main thread: move IO off it with `rune::Latest` or a thread",
                    name, blocked, cpuMs, queuedPart
                )
            }
        }

        public static func timed<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
            let stall = Stall.start()
            defer {
                stall.end {
                    let displayName = name.contains(" ") ? name : "`\(name)`"
                    return (site: name, name: displayName)
                }
            }
            return try body()
        }
    }

    public static func warnOnce(site: String, message: () -> String) {
        guard isEnabled else { return }
        let log = self.log
        let isNew = log.lock.withLock { log.warnedSites.insert(site).inserted }
        guard isNew else { return }
        let text = "rune: \(message()). (debug builds only; RUNE_PERF_WARN=0 silences)"
        log.lock.withLock { log.lines.append(text) }
        #if !os(WASI)
        if testLog == nil { FileHandle.standardError.write(Data((text + "\n").utf8)) }
        #endif
    }

    internal static func liveTextIgnored(site: String?, reason: String) {
        guard isEnabled else { return }
        let at = site.map { " at \($0)" } ?? ""
        warnOnce(site: "live text\(at) \(reason)") {
            "Rune ignored .liveText(...)\(at) because \(reason). Bind a plain text(...) element with wrapping, truncation or maxLines, or rebuild rich text in the view when the value changes"
        }
    }

    /// Drains warnings emitted since the last call (and optionally resets deduplication for tests).
    public static func takeTestLog(resetSites: Bool = false) -> [String] {
        let log = self.log
        return log.lock.withLock {
            let out = log.lines
            log.lines.removeAll()
            if resetSites { log.warnedSites.removeAll() }
            return out
        }
    }

    public static func resetForTesting() {
        let log = self.log
        log.lock.withLock {
            log.warnedSites.removeAll()
            log.lines.removeAll()
            log.enabledOverride = nil
        }
    }

    public static func overbuilt(path: String, site: String? = nil, built: Int, mounted: Int) {
        guard built > overbuildRows, built > overbuildRatio * mounted else { return }
        let sitePart = site.map { " (.virtualize at \($0))" } ?? ""
        warnOnce(site: "overbuild \(path)") {
            "virtualized list \"\(path)\"\(sitePart) built \(built) rows to mount \(mounted): build only the mounted rows with `.virtual_rows(count, estimated_row_height, key, build)`"
        }
    }

    /// Warns once when a `virtual_rows` list sets `.revealSelected(true)` without `.virtualSelectedRow(...)`.
    public static func revealSelectedOnVirtualRows(path: String, site: String? = nil) {
        let sitePart = site.map { " (.virtual_rows at \($0))" } ?? ""
        warnOnce(site: "reveal_selected_virtual_rows \(path)") {
            "virtual_rows list \"\(path)\"\(sitePart) has `.reveal_selected(true)`, which only inspects eager child rows of `El::virtualize` and does nothing here: name the selected row with `.virtual_selected_row(..)`, or call `Tx::scroll_into_view` or `Tx::scroll_into_view_in` from the handler that moves selection"
        }
    }

    /// Warns once when a `virtual_rows_append_only` list changes an existing row's key without bumping version.
    public static func virtualRowsAppendBroken(path: String, site: String? = nil, index: Int, expected: String, actual: String) {
        let sitePart = site.map { " (.virtual_rows_append_only at \($0))" } ?? ""
        warnOnce(site: "append-only \(path)") {
            "append-only virtual list \"\(path)\"\(sitePart) changed row \(index) from \"\(expected)\" to \"\(actual)\": bump `.virtual_rows_version(..)` on non-append changes, or remove `.virtual_rows_append_only()`"
        }
    }

    public static func memoKeyReplaced(id: String, existing: String, site: String) {
        guard existing != id else { return }
        warnOnce(site: "memo key \(site)") {
            "`memo(\"\(id)\", ..)` at \(site) replaced its root's key \"\(existing)\" with \"\(id)\": look it up by \"\(id)\", or key the memo with the id you want"
        }
    }

    /// Warns once per site when a memo or region cache identity `id` is reused in the same view build.
    public static func memoIdReused(id: String, site: String) {
        warnOnce(site: "memo id \(site)") {
            "memo id \"\(id)\" at \(site) was already used in this build, so this call built uncached: give each memo in the same scope a distinct id"
        }
    }

    /// Warns once when a turn hits its follow-up poll round cap (`MAX_POLL_ROUNDS`) with work still queued.
    public static func pollRoundCap(rounds: Int) {
        warnOnce(site: "poll_round_cap") {
            "turn hit MAX_POLL_ROUNDS (\(rounds)) with queued work still waiting; deferring continuation to the next wake"
        }
    }

    public static func handlerSite(name: String, path: String) -> String {
        var site = String()
        site.reserveCapacity(name.utf8.count + 1 + path.utf8.count)
        site.append(name)
        site.append(" ")
        // Upstream groups numbered rows by removing ASCII digits, including
        // digits joined to a combining accent. Preserve all other scalars.
        let scalars = path.unicodeScalars
        var start = scalars.startIndex
        for i in scalars.indices where (48...57).contains(scalars[i].value) {
            if start < i { site.unicodeScalars.append(contentsOf: scalars[start..<i]) }
            start = scalars.index(after: i)
        }
        if start < scalars.endIndex { site.unicodeScalars.append(contentsOf: scalars[start...]) }
        return site
    }

    /// Per-window performance watch (`perf_warn::Watch`).
    public final class Watch {
        public var cause: UInt16 = 0
        public let meter = CommitMeter()
        public let idle = IdleMeter()
        public let interaction = InteractionTracker()

        public init() {}
    }
}

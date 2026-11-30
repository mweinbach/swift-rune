import Foundation
import Rune

/// Per-VM execution watchdog enforcing a thread CPU-time budget (with a 20x wall-clock backstop
/// and wall-clock fallback when no thread CPU clock is available) plus optional instruction limits
/// (`crates/rune-luau/src/watchdog.rs`).
public final class LuauWatchdog: @unchecked Sendable {
    /// The wall-clock bound on one entry, in budgets (`watchdog::WALL_BACKSTOP`).
    internal static let wallBackstop: Int64 = 20
    /// Ceiling in seconds for safe `ContinuousClock.Instant` addition (~30,000 years).
    private static let maxWallSeconds: Int64 = 1_000_000_000_000

    private struct Deadline {
        /// The thread's CPU clock when the entry was armed; `nil` without one.
        let mark: ThreadCpuMark?
        /// The budget in nanoseconds of CPU time.
        let limitNs: Double
        /// The budget in wall time: the deadline while there's no CPU reading.
        let budget: ContinuousClock.Instant?
        /// The wall-clock bound with a CPU clock: `wallBackstop` budgets.
        let backstop: ContinuousClock.Instant?
        /// When the entry was armed: what a backstop stop reports.
        let armed: ContinuousClock.Instant
        /// Whether the backstop stop was already logged (a script catching with `pcall` is stopped again).
        var told: Bool
    }

    private enum Stop: Equatable {
        /// Its CPU budget, or its wall-clock budget without a CPU clock.
        case budget
        /// The wall-clock backstop, with CPU budget left: the thread was starved, not looping.
        case backstop
    }

    private let now: () -> ContinuousClock.Instant
    private let cpuMark: () -> ThreadCpuMark?
    private let cpuSince: (ThreadCpuMark) -> Double?
    private let onBackstop: ((String) -> Void)?

    private var deadline: Deadline?
    private var instructionLimit: Int?
    private var instructionsExecuted: Int = 0
    private var ticks: UInt32 = 0

    public convenience init() {
        self.init(
            now: { .now },
            cpuMark: { PerfWarn.currentThreadCpuMark() },
            cpuSince: { PerfWarn.threadCpuSince($0) },
            onBackstop: nil
        )
    }

    /// Wall-clock-only initializer for deterministic clock-sampling tests.
    internal convenience init(now: @escaping () -> ContinuousClock.Instant) {
        self.init(now: now, cpuMark: { nil }, cpuSince: { _ in nil }, onBackstop: nil)
    }

    internal init(
        now: @escaping () -> ContinuousClock.Instant,
        cpuMark: @escaping () -> ThreadCpuMark?,
        cpuSince: @escaping (ThreadCpuMark) -> Double?,
        onBackstop: ((String) -> Void)? = nil
    ) {
        self.now = now
        self.cpuMark = cpuMark
        self.cpuSince = cpuSince
        self.onBackstop = onBackstop
    }

    public struct Armed {
        fileprivate let armedOuter: Bool
        fileprivate weak var watchdog: LuauWatchdog?

        public func disarm() {
            if armedOuter {
                watchdog?.deadline = nil
                watchdog?.instructionLimit = nil
            }
        }
    }

    /// Arms the watchdog for one VM entry unless an outer entry already armed it.
    public func arm(timeLimit: Duration, instructionLimit: Int? = nil) -> Armed {
        let wasArmed = deadline != nil || self.instructionLimit != nil
        if !wasArmed {
            let clamped = timeLimit < .zero ? .zero : timeLimit
            let at = now()
            let mark = cpuMark()
            let budget = Self.checkedAdd(at, clamped)
            let backstop: ContinuousClock.Instant? = mark.flatMap { _ in
                Self.checkedMul(clamped, by: Self.wallBackstop).flatMap { Self.checkedAdd(at, $0) }
            }
            let limitNs = Self.durationNanoseconds(clamped)
            deadline = Deadline(
                mark: mark,
                limitNs: limitNs,
                budget: budget,
                backstop: backstop,
                armed: at,
                told: false
            )
            self.instructionLimit = instructionLimit
            instructionsExecuted = 0
            ticks = 0
        }
        return Armed(armedOuter: !wasArmed, watchdog: self)
    }

    /// Checks the budget at a VM safepoint (every 256 instructions for clock, every instruction for count).
    @inline(__always)
    internal func tick(location: () -> String = { "?" }) throws {
        if let limit = instructionLimit {
            instructionsExecuted += 1
            if instructionsExecuted > limit {
                throw LuauRuntimeError(value: .string(watchdogMessage), isTimeout: true)
            }
        }
        ticks &+= 1
        if (ticks & 255) == 0, var d = deadline {
            guard let why = stop(d) else { return }
            if why == .backstop && !d.told {
                tellBackstop(at: location(), d: d)
                d.told = true
                deadline = d
            }
            throw LuauRuntimeError(value: .string(watchdogMessage), isTimeout: true)
        }
    }

    private func stop(_ d: Deadline) -> Stop? {
        let current = now()
        func past(_ at: ContinuousClock.Instant?) -> Bool {
            guard let at else { return false }
            return current >= at
        }
        if let mark = d.mark, let used = cpuSince(mark) {
            if used >= d.limitNs {
                return .budget
            }
            return past(d.backstop) ? .backstop : nil
        }
        return past(d.budget) ? .budget : nil
    }

    private func tellBackstop(at location: String, d: Deadline) {
        let elapsed = d.armed.duration(to: now())
        let wallMs = max(0.0, Self.durationNanoseconds(elapsed) / 1e6)
        let cpuMs = d.mark.flatMap(cpuSince).map { $0 / 1e6 } ?? 0.0
        let line = "luau: watchdog backstop stopped \(location) after \(Self.formatMillis3(wallMs)) ms wall with \(Self.formatMillis3(cpuMs)) ms CPU charged (starved, not looping)\n"
        if let onBackstop {
            onBackstop(line)
        } else {
            #if !os(WASI)
            // Never trap on a closed stderr pipe while unwinding a script interrupt.
            try? FileHandle.standardError.write(contentsOf: Data(line.utf8))
            #else
            print(line, terminator: "")
            #endif
        }
    }

    private static func formatMillis3(_ ms: Double) -> String {
        let clamped = ms.isFinite ? max(0.0, ms) : 0.0
        let scaled = Int64((clamped * 1000.0).rounded())
        let whole = scaled / 1000
        let frac = scaled % 1000
        let fracStr = frac < 10 ? "00\(frac)" : (frac < 100 ? "0\(frac)" : "\(frac)")
        return "\(whole).\(fracStr)"
    }

    private static func durationNanoseconds(_ d: Duration) -> Double {
        let (sec, atto) = d.components
        return Double(sec) * 1e9 + Double(atto) * 1e-9
    }

    private static func checkedAdd(_ instant: ContinuousClock.Instant, _ duration: Duration) -> ContinuousClock.Instant? {
        let (sec, _) = duration.components
        guard sec >= 0 && sec <= maxWallSeconds else { return nil }
        return instant + duration
    }

    private static func checkedMul(_ duration: Duration, by factor: Int64) -> Duration? {
        let (sec, atto) = duration.components
        guard sec >= 0 && factor > 0 else { return .zero }
        guard sec <= maxWallSeconds / factor else { return nil }
        // Split attoseconds (0 ..< 1e18) into two 9-digit parts to avoid Int64 overflow without Int128.
        let half: Int64 = 1_000_000_000
        let hi = atto / half
        let lo = atto % half
        let loScaled = lo * factor
        let hiScaled = hi * factor + (loScaled / half)
        let carrySec = hiScaled / half
        let remAtto = (hiScaled % half) * half + (loScaled % half)
        guard sec * factor <= maxWallSeconds - carrySec else { return nil }
        return Duration(secondsComponent: sec * factor + carrySec, attosecondsComponent: remAtto)
    }
}

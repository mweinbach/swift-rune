// crates/rune/src/runtime/motion/timer_wake/wall.rs
import Foundation

/// Keep calendar deadlines separate from logical time. Duration stores the
/// signed offset from 1970 at subsecond precision even on older Apple OSes.
/// A Date is converted at the API boundary, never used for deadline arithmetic.
enum WallTime {
    static let maxDelay: Double = 31_536_000
    // Leave room to add the elapsed time and subtract two distant instants.
    // All Int64 Unix millisecond values fit comfortably inside this bound.
    private static let bound = Duration.seconds(Int64.max / 4)

    static func clamp(_ value: Duration) -> Duration {
        min(bound, max(.zero - bound, value))
    }

    static func seconds(_ value: Double) -> Duration {
        guard value.isFinite else { return .zero }
        guard abs(value) < Double(bound.components.seconds) else {
            return value.sign == .minus ? .zero - bound : bound
        }
        let whole = value.rounded(.towardZero)
        let nanos = ((value - whole) * 1e9).rounded()
        return .seconds(Int64(whole)) + .nanoseconds(Int64(nanos))
    }

    static func sinceEpoch(_ date: Date) -> Duration {
        seconds(date.timeIntervalSince1970)
    }

    static func now() -> Duration {
        #if os(WASI)
        return .nanoseconds(RuneWASIClock.realtime.nanoseconds)
        #else
        return sinceEpoch(RuneTime.systemNow())
        #endif
    }

    static func date(_ instant: Duration) -> Date {
        Date(timeIntervalSince1970: interval(instant))
    }

    static func interval(_ duration: Duration) -> Double {
        let (seconds, fraction) = duration.components
        return Double(seconds) + Double(fraction) / 1e18
    }

    static func unixMS(_ instant: Duration) -> Int64 {
        let (seconds, fraction) = instant.components
        let (whole, overflow) = seconds.multipliedReportingOverflow(by: 1000)
        guard !overflow else { return seconds < 0 ? .min : .max }
        let unit: Int64 = 1_000_000_000_000_000
        let partial = fraction / unit - (fraction % unit < 0 ? 1 : 0)
        let (answer, carry) = whole.addingReportingOverflow(partial)
        return carry ? (fraction < 0 ? .min : .max) : answer
    }

    static func delay(until due: Duration, now: Duration) -> Double {
        min(maxDelay, max(0, interval(due - now)))
    }
}

/// Shared for the duration of a view pass, including nested and lazy views.
/// Reading time alone does not subscribe a view to continuous redraws.
final class ViewWallClock {
    var generation: UInt64 = 0
    var now: Duration = .zero
    var deadline: Duration?
    private(set) var hasRequestedWake = false

    func request(_ at: Duration) {
        hasRequestedWake = true
        deadline = min(deadline ?? at, at)
    }
}

struct WallWakeSchedule {
    struct Entry: Equatable, Comparable {
        var key: WakeKey
        var deadline: Duration
        static func < (lhs: Self, rhs: Self) -> Bool {
            lhs.deadline == rhs.deadline ? lhs.key < rhs.key : lhs.deadline < rhs.deadline
        }
    }

    private var virtualOffset: Duration?
    private(set) var unkeyed: [Duration] = []
    private(set) var keyed: [Entry] = []
    let view = ViewWallClock()

    func now(_ clock: Double) -> Duration {
        guard let virtualOffset else { return WallTime.now() }
        return WallTime.clamp(virtualOffset + WallTime.seconds(clock))
    }

    mutating func set(_ instant: Duration, at clock: Double) {
        virtualOffset = instant - WallTime.seconds(clock)
    }

    mutating func insert(_ deadline: Duration) {
        let index = unkeyed.firstIndex { $0 >= deadline } ?? unkeyed.endIndex
        if index == unkeyed.endIndex || unkeyed[index] != deadline {
            unkeyed.insert(deadline, at: index)
        }
    }

    mutating func set(_ key: WakeKey, deadline: Duration?) {
        if let old = keyed.firstIndex(where: { $0.key == key }) {
            if keyed[old].deadline == deadline { return }
            keyed.remove(at: old)
        }
        guard let deadline else { return }
        let item = Entry(key: key, deadline: deadline)
        let index = keyed.firstIndex { item < $0 } ?? keyed.endIndex
        keyed.insert(item, at: index)
    }

    var isEmpty: Bool { unkeyed.isEmpty && keyed.isEmpty && view.deadline == nil }

    func next(at clock: Double, pending: [KeyedWakeRequest], includingPending: Bool) -> Double? {
        if isEmpty && (!includingPending || pending.isEmpty) { return nil }
        var first = unkeyed.first
        func consider(_ deadline: Duration?) {
            if let deadline { first = min(first ?? deadline, deadline) }
        }
        consider(view.deadline)
        consider(keyed.first { item in
            guard let replacement = pending.first(where: { $0.key == item.key }) else { return true }
            guard let next = replacement.wallDeadline else { return false }
            return next <= item.deadline
        }?.deadline)
        if includingPending {
            for request in pending { consider(request.wallDeadline) }
        }
        guard let first else { return nil }
        let base = clock.isFinite ? max(0, clock) : 0
        let remaining = WallTime.delay(until: first, now: now(clock))
        guard remaining > 0 else { return base }
        let projected = base + remaining
        // Rounding down can leave a virtual timer just short of the exact
        // nanosecond. Advance one representable tick to avoid a busy loop.
        if virtualOffset != nil && remaining < WallTime.maxDelay && now(projected) < first {
            return projected.nextUp
        }
        return projected
    }

    /// Returns true if a deadline owned by the mounted view fired.
    mutating func drain(through clock: Double) -> Bool {
        guard !isEmpty else { return false }
        let current = now(clock)
        let n = unkeyed.prefix { $0 <= current }.count
        if n > 0 { unkeyed.removeFirst(n) }
        let k = keyed.prefix { $0.deadline <= current }.count
        if k > 0 { keyed.removeFirst(k) }
        guard let due = view.deadline, due <= current else { return false }
        view.deadline = nil
        return true
    }

    mutating func clear() {
        unkeyed.removeAll(keepingCapacity: true)
        keyed.removeAll(keepingCapacity: true)
        view.deadline = nil
    }
}

extension Runtime {
    /// Pin this runtime's calendar clock at the current logical time. From
    /// here the clock advances with frame time, including in headless tests.
    public func setWallTime(_ date: Date) {
        wallWakes.set(WallTime.sinceEpoch(date), at: currentTime)
    }

    /// Advance virtual wall time without advancing animations or polling.
    public func advanceWallTime(_ by: Duration) {
        let delta = WallTime.clamp(max(.zero, by))
        let instant = WallTime.clamp(wallWakes.now(currentTime) + delta)
        wallWakes.set(instant, at: currentTime)
    }

    public func wallTime() -> Date { WallTime.date(wallWakes.now(currentTime)) }
}

extension Cx {
    public func clockGeneration() -> UInt64 {
        let value = envState.wallClock?.generation ?? 0
        MemoScope.recordLayoutRead(.clockGeneration(value))
        return value
    }

    public func wallTime() -> Date { WallTime.date(envState.wallClock?.now ?? WallTime.now()) }
    public func unixMS() -> Int64 { WallTime.unixMS(envState.wallClock?.now ?? WallTime.now()) }

    /// Rebuild when the wall clock reaches this date. The request expires
    /// when this view unmounts or stops making it on subsequent builds.
    public func wakeAtWallTime(_ at: Date) { wakeAtInstant(WallTime.sinceEpoch(at)) }
    public func wakeAtUnix(_ epochMS: Int64) { wakeAtInstant(.milliseconds(epochMS)) }

    private func wakeAtInstant(_ deadline: Duration) {
        guard MemoScope.current?.isVerificationDryRun != true else { return }
        envState.wallClock?.request(deadline)
        MemoScope.recordLayoutRead(.wallWake(deadline))
    }
}

extension Tx {
    static let wallWakesKey = "wallWakes"
    var wallWakes: [Duration] {
        get { runtimeActions[Self.wallWakesKey] as? [Duration] ?? [] }
        set { runtimeActions[Self.wallWakesKey] = newValue }
    }

    var wallNow: Duration { wallSample ?? WallTime.now() }
    public func wallTime() -> Date { WallTime.date(wallNow) }
    public func unixMS() -> Int64 { WallTime.unixMS(wallNow) }

    /// Poll once when this wall-clock instant arrives, even if the clock
    /// changes or the machine sleeps while the request is armed.
    public mutating func wakeAtWallTime(_ at: Date) {
        wallWakes.append(WallTime.sinceEpoch(at))
    }

    public mutating func wakeAtUnix(_ epochMS: Int64) {
        wallWakes.append(.milliseconds(epochMS))
    }

    public mutating func wakeAtWallTimeKey(_ key: WakeKey, _ at: Date) {
        keyedWakes.record(.init(key: key, kind: .atWall(at)))
    }

    public mutating func wakeAtUnixKey(_ key: WakeKey, _ epochMS: Int64) {
        keyedWakes.record(.init(key: key, unixMS: epochMS))
    }
}

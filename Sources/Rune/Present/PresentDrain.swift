/// Eight recent per-surface completions or outstanding target times. Two
/// fixed vectors keep GPU callback insertion allocation free.
struct PacingRing: Sendable, Equatable {
    typealias Entry = (seq: UInt64, at: Double, overranCPU: Bool)
    static let capacity = 8
    private var ids = SIMD8<UInt64>()
    private var times = SIMD8<Double>()
    private var overrun: UInt8 = 0
    private var head = 0
    private(set) var count = 0

    mutating func push(_ sequence: UInt64, at: Double, overranCPU: Bool = false) {
        let tail = (head + count) % Self.capacity
        ids[tail] = sequence
        times[tail] = at
        let bit = UInt8(1) << tail
        overrun = overranCPU ? overrun | bit : overrun & ~bit
        if count == Self.capacity { head = (head + 1) % Self.capacity }
        else { count += 1 }
    }

    mutating func pop(through limit: UInt64 = .max) -> Entry? {
        guard count > 0, ids[head] <= limit else { return nil }
        let item = (ids[head], times[head], overrun & (1 << head) != 0)
        head = (head + 1) % Self.capacity
        count -= 1
        return item
    }

    mutating func clear() { self = Self() }
}

public enum TickDecision: Sendable, Equatable {
    case draw, skip
}

public enum DrainPhase: Sendable, Equatable {
    case monitoring(consecutiveLate: UInt8, cooldownLeft: UInt8, nextCooldown: UInt8)
    case pendingSkip(lagBefore: Double, nextCooldown: UInt8)
    case awaitingProbe(afterSeq: UInt64, lagBefore: Double, nextCooldown: UInt8)

    static let initial = DrainPhase.monitoring(consecutiveLate: 0, cooldownLeft: 0,
                                               nextCooldown: PresentDrain.initialCooldown)
}

/// Recovers a drawable queue that stayed one or more refreshes behind after a
/// stall. Durations and timestamps use monotonic seconds. A probe is the first
/// fast frame submitted after an intentional skip or an equivalent idle gap.
public struct PresentDrain: Sendable, Equatable {
    public static let lateConfirmFrames: UInt8 = 2
    public static let initialCooldown: UInt8 = 4
    public static let maxCooldown: UInt8 = 60

    private var inFlight = PacingRing()
    private var lastSubmittedSeq: UInt64 = 0
    public private(set) var phase = DrainPhase.initial

    mutating func restorePhase(_ value: DrainPhase) { phase = value }
    public private(set) var minSeenLag: Double?
    public private(set) var floor: Double = 0

    public init() {}

    /// A stop clears stale targets while retaining the learned display floor.
    public mutating func resetQueue() {
        inFlight.clear()
        phase = .initial
    }

    public mutating func resetForDisplay() {
        resetQueue()
        minSeenLag = nil
        floor = 0
    }

    public mutating func cancelPendingSkip() {
        if case .pendingSkip(_, let next) = phase {
            phase = .monitoring(consecutiveLate: 0, cooldownLeft: 0, nextCooldown: next)
        }
    }

    public mutating func recordSubmitted(_ drawableSeq: UInt64, target: Double, cpuWork: Double,
                                         hwPeriod: Double) {
        guard drawableSeq != 0, hwPeriod > 0, hwPeriod.isFinite, target.isFinite else { return }
        inFlight.push(drawableSeq, at: target, overranCPU: cpuWork >= hwPeriod)
        lastSubmittedSeq = max(lastSubmittedSeq, drawableSeq)
    }

    private mutating func popMatching(_ sequence: UInt64) -> PacingRing.Entry? {
        while let entry = inFlight.pop(through: sequence) {
            if entry.seq == sequence { return entry }
        }
        return nil
    }

    private mutating func abandonProbe(after sequence: UInt64) {
        if case .awaitingProbe(let after, _, let next) = phase, sequence > after {
            phase = .monitoring(consecutiveLate: 0, cooldownLeft: 0, nextCooldown: next)
        }
    }

    public mutating func recordPresented(_ drawableSeq: UInt64, presentedAt: Double?, hwPeriod: Double) {
        guard drawableSeq != 0, hwPeriod > 0, hwPeriod.isFinite, let entry = popMatching(drawableSeq) else { return }
        guard let shown = presentedAt, shown.isFinite else {
            switch phase {
            case .monitoring(_, let left, let next):
                phase = .monitoring(consecutiveLate: 0, cooldownLeft: left, nextCooldown: next)
            case .pendingSkip: cancelPendingSkip()
            case .awaitingProbe: abandonProbe(after: entry.seq)
            }
            return
        }
        // A slow CPU frame is not evidence of queued GPU work. Exclude it
        // even when estimating the best achievable scanout latency.
        guard !entry.overranCPU else {
            abandonProbe(after: entry.seq)
            return
        }
        let lag = max(0, shown - entry.at)
        let improve = hwPeriod * 0.5
        minSeenLag = min(minSeenLag ?? lag, lag)
        floor = min(floor, lag)
        let isLate = lag - floor > hwPeriod * 0.75 + 1e-12
        switch phase {
        case .monitoring(let consecutive, let left, let next):
            if !isLate {
                phase = .initial
            } else if left > 0 {
                phase = .monitoring(consecutiveLate: 0, cooldownLeft: left - 1, nextCooldown: next)
            } else if consecutive + 1 >= Self.lateConfirmFrames {
                phase = .pendingSkip(lagBefore: lag, nextCooldown: next)
            } else {
                phase = .monitoring(consecutiveLate: consecutive + 1, cooldownLeft: 0, nextCooldown: next)
            }
        case .pendingSkip:
            break
        case .awaitingProbe(let after, let before, let next):
            guard entry.seq > after else { return }
            if !isLate {
                phase = .initial
            } else if lag + improve <= before + 1e-12 {
                phase = .pendingSkip(lagBefore: lag, nextCooldown: Self.initialCooldown)
            } else {
                let seenLower = minSeenLag.map { $0 + improve <= lag + 1e-12 } ?? false
                if !seenLower && lag <= hwPeriod * 4 + 1e-12 {
                    floor = lag
                    phase = .initial
                } else {
                    phase = .monitoring(consecutiveLate: 0, cooldownLeft: next,
                                        nextCooldown: min(next * 2, Self.maxCooldown))
                }
            }
        }
    }

    public mutating func onGap() {
        switch phase {
        case .pendingSkip(let lag, let next):
            phase = .awaitingProbe(afterSeq: lastSubmittedSeq, lagBefore: lag, nextCooldown: next)
        case .monitoring(_, let left, let next):
            phase = .monitoring(consecutiveLate: 0, cooldownLeft: left, nextCooldown: next)
        case .awaitingProbe: break
        }
    }

    public mutating func onTickOpportunity(lastTarget: Double?, target: Double, hwPeriod: Double,
                                           wasRested: Bool, urgent: Bool) -> TickDecision {
        guard hwPeriod > 0, hwPeriod.isFinite else { return .draw }
        let gap = wasRested || lastTarget.map { target - $0 + 1e-12 >= hwPeriod * 1.75 } ?? true
        if gap {
            onGap()
        } else if case .pendingSkip = phase, !urgent {
            onGap()
            return .skip
        }
        return .draw
    }
}

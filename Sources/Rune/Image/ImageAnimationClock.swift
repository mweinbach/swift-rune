import Foundation

/// The image clock can stop independently of video, transitions, blink timers and the
/// application clock. Resuming waits for a timed image draw before choosing a new anchor.
internal struct ImageAnimationClock: Sendable {
    static let maxGap = 0.25

    struct Sample: Sendable {
        let effective: Double
        let rawAnchor: Double
        let effectiveAnchor: Double
        let paused: Bool

        func toRaw(_ deadline: Double) -> Double {
            let raw = rawAnchor + (deadline - effectiveAnchor)
            // Preserve a strict next-frame boundary even after a long suspension.
            return raw.isFinite && effectiveAnchor + (raw - rawAnchor) < deadline ? raw.nextUp : raw
        }
    }

    fileprivate final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var epoch: UInt64 = 0
        func set(_ value: UInt64) { lock.withLock { epoch = value } }
        func matches(_ value: UInt64) -> Bool { lock.withLock { value == epoch } }
    }

    struct Stamp: Sendable {
        fileprivate weak var gate: Gate?
        fileprivate let epoch: UInt64
        var isRunning: Bool { epoch & 1 == 0 && gate?.matches(epoch) == true }
    }

    private enum Phase {
        case running(raw: Double, effective: Double, last: Double?)
        case paused(Double)
        case resuming(Double)
    }

    private var phase = Phase.running(raw: 0, effective: 0, last: nil)
    private var epoch: UInt64 = 0
    private var gate: Gate?

    var isPaused: Bool { if case .paused = phase { true } else { false } }
    var isFrozen: Bool { if case .running = phase { false } else { true } }

    mutating func stamp() -> Stamp {
        if gate == nil {
            gate = Gate()
            gate?.set(epoch)
        }
        return Stamp(gate: gate, epoch: epoch)
    }

    private mutating func bumpEpoch() {
        epoch &+= 1
        gate?.set(epoch)
    }

    @discardableResult
    mutating func setPaused(_ paused: Bool) -> Bool {
        switch (phase, paused) {
        case (.running(_, _, let last), true):
            phase = .paused(last ?? 0)
            bumpEpoch()
        case (.resuming(let frozen), true):
            phase = .paused(frozen)
        case (.paused(let frozen), false):
            phase = .resuming(frozen)
        default:
            return false
        }
        return true
    }

    mutating func sample(_ time: Double) -> Sample {
        let now = time.isFinite ? time : 0
        switch phase {
        case .running(let raw, let effective, _):
            let t = effective + (now - raw)
            phase = .running(raw: raw, effective: effective, last: t)
            return Sample(effective: t, rawAnchor: raw, effectiveAnchor: effective, paused: false)
        case .resuming(let frozen):
            phase = .running(raw: now, effective: frozen, last: frozen)
            bumpEpoch()
            return Sample(effective: frozen, rawAnchor: now, effectiveAnchor: frozen, paused: false)
        case .paused(let frozen):
            return Sample(effective: frozen, rawAnchor: now, effectiveAnchor: frozen, paused: true)
        }
    }
}

import Foundation

/// Only the opted-in UI thread is a sampling target. A worker's own frames
/// and other applications are never candidates.
enum InteractionSampler {
    #if os(macOS) && arch(arm64)
    private final class Target: @unchecked Sendable {
        let owner = Thread.current
        let worker: InteractionSamplerWorker
        init?() {
            guard let thread = InteractionThreadSamplerTarget.current() else { return nil }
            worker = InteractionSamplerWorker { thread.sample(still: { true }) }
            worker.start()
        }
    }
    private static let target = Target()

    private static var worker: InteractionSamplerWorker? {
        guard InteractionGate.samplesCurrentThread,
              let target, target.owner === Thread.current else { return nil }
        return target.worker
    }
    #endif

    static func arm() {
        #if os(macOS) && arch(arm64)
        worker?.begin()
        #endif
    }

    static func hurry() {
        #if os(macOS) && arch(arm64)
        worker?.hurry()
        #endif
    }

    static func disarm() -> InteractionStacks? {
        #if os(macOS) && arch(arm64)
        worker?.end()
        #else
        nil
        #endif
    }
}

#if !os(WASI)
/// The condition protects the frame identity from the check through sample
/// publication. The native target is resumed before calling back into Swift.
/// Thus a racing disarm consumes the sample for this frame or cancels the
/// attempt before it starts, and can never attribute it to a later frame.
final class InteractionSamplerWorker: @unchecked Sendable {
    private let condition = NSCondition()
    private let captured = InteractionCaughtSamples()
    private let taken = InteractionWatchdogTakenFlag()
    private let sample: @Sendable () -> InteractionRawStack?
    private var next: UInt64 = 0
    private var frame: InteractionWatchdog.RunningFrame?
    private var stopping = false

    init(sample: @escaping @Sendable () -> InteractionRawStack?) {
        self.sample = sample
    }

    func start() {
        let thread = Thread { [self] in run() }
        thread.name = "rune-watchdog"
        thread.start()
    }

    func begin() {
        condition.lock()
        next &+= 1
        frame = .init(seq: next, startNs: RuneExecutionContext.uptimeNanoseconds,
                      afterUs: InteractionWatchdog.afterMs * 1_000)
        condition.signal()
        condition.unlock()
    }

    func hurry() {
        condition.lock()
        frame?.afterUs = InteractionWatchdog.hurryMs * 1_000
        condition.signal()
        condition.unlock()
    }

    func end() -> InteractionStacks? {
        condition.lock()
        defer { condition.unlock() }
        guard let seq = frame?.seq else { return nil }
        frame = nil
        return InteractionWatchdog.collected(samples: captured, taken: taken) { seq }
    }

    func stop() {
        condition.lock()
        stopping = true
        condition.signal()
        condition.unlock()
    }

    private func run() {
        var state = InteractionWatchdog.WatchState.unarmed
        condition.lock()
        defer { condition.unlock() }
        while !stopping {
            let now = RuneExecutionContext.uptimeNanoseconds
            let effects = InteractionWatchdog.step(&state, event: .look(frame: frame, nowNs: now))
            for effect in effects {
                switch effect {
                case .park:
                    condition.wait()
                case .sleepNs(let ns):
                    _ = condition.wait(until: Date(timeIntervalSinceNow: Double(ns) / 1_000_000_000))
                case .sample(let seq, _, let at):
                    if let raw = sample() {
                        captured.publish(taken: taken, seq: seq, atNs: at, raw: raw)
                    }
                    _ = InteractionWatchdog.step(&state, event: .taken(seq: seq,
                        nowNs: RuneExecutionContext.uptimeNanoseconds))
                }
            }
        }
    }
}
#endif

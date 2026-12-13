import Foundation
import Rune

#if !os(WASI)
/// Keep compiled code through short pauses while allowing the guest's
/// linear memory and stacks to retire much sooner.
internal struct MathIdlePolicy: Sendable, Equatable {
    var instanceIdle: TimeInterval = 2
    var workerIdle: TimeInterval = 30
    var firstWait: TimeInterval { min(instanceIdle, workerIdle) }
}

internal enum MathIdleState: Sendable, Equatable {
    case instanceWarm, moduleWarm, stopped

    enum Event: Sendable {
        case jobHandled, timeout, rest, hibernateCommitted, disconnected
    }

    enum Effect: Sendable, Equatable {
        case releaseInstance, wait(TimeInterval), tryHibernate, dropAndExit
    }

    mutating func step(_ event: Event, policy: MathIdlePolicy) -> [Effect] {
        guard self != .stopped else { return [] }
        switch event {
        case .jobHandled:
            self = .instanceWarm
            return [.wait(policy.firstWait)]
        case .timeout:
            if self == .instanceWarm && policy.instanceIdle < policy.workerIdle {
                self = .moduleWarm
                return [.releaseInstance, .wait(policy.workerIdle - policy.instanceIdle)]
            }
            return [.tryHibernate]
        case .rest:
            return [.tryHibernate]
        case .hibernateCommitted:
            self = .stopped
            return []
        case .disconnected:
            self = .stopped
            return [.dropAndExit]
        }
    }
}

/// Serial guest execution with a bounded queue. Queue inspection and worker
/// replacement share one condition lock so a successful enqueue always has
/// a consumer, including while a previous worker is hibernating.
internal final class MathBackgroundWorker: @unchecked Sendable {
    static let shared = MathBackgroundWorker()

    struct Snapshot: Sendable {
        let generation: UInt64
        let phase: MathIdleState
        let bytes: Int
        let queued: Int
        let restRequested: Bool
    }

    typealias Finished = @Sendable (MathKey, MathRaster.Rasterized?) -> Void

    private let cond = NSCondition()
    private let policy: MathIdlePolicy
    private let finished: Finished
    private var generation: UInt64 = 0
    private var phase = MathIdleState.stopped
    private var sandboxBytes = 0
    private var restRequested = false
    private var queue = MathDeque<MathWaitingJob>(capacity: WasmSandboxLimits.maxQueuedJobs)

    init(policy: MathIdlePolicy = .init(), finished: @escaping Finished = KitMath.finishJob) {
        self.policy = policy
        self.finished = finished
    }

    var snapshot: Snapshot {
        cond.lock()
        defer { cond.unlock() }
        return Snapshot(generation: generation, phase: phase, bytes: sandboxBytes,
                        queued: queue.count, restRequested: restRequested)
    }

    func enqueue(key: MathKey, emPt: Float, ink: Color, scale: Float) -> Bool {
        cond.lock()
        defer { cond.unlock() }
        guard queue.count < WasmSandboxLimits.maxQueuedJobs else { return false }
        queue.pushBack(MathWaitingJob(key: key, emPt: emPt, ink: ink, scale: scale))
        restRequested = false
        if phase == .stopped {
            generation &+= 1
            phase = .instanceWarm
            let id = generation
            let thread = Thread { self.runLoop(id) }
            thread.name = "rune-math"
            thread.qualityOfService = .userInitiated
            thread.start()
        } else {
            cond.signal()
        }
        return true
    }

    /// A saturated work queue must still remember a request to rest. Later
    /// successful work cancels it, while an unsuccessful enqueue leaves it set.
    func requestRest() {
        cond.lock()
        if phase != .stopped {
            restRequested = true
            cond.signal()
        }
        cond.unlock()
    }

    private func runLoop(_ id: UInt64) {
        var sandbox = MathSandbox()
        var due = Date(timeIntervalSinceNow: policy.firstWait)
        cond.lock()
        sandboxBytes = sandbox?.liveBytes ?? 0
        while true {
            let event: MathIdleState.Event
            if let job = queue.popFront() {
                cond.unlock()
                let result = sandbox?.renderOne(job.key.src, bodyPt: job.emPt, ink: job.ink, scale: job.scale)
                cond.lock()
                sandboxBytes = sandbox?.liveBytes ?? 0
                cond.unlock()
                finished(job.key, result)
                cond.lock()
                event = restRequested ? .rest : .jobHandled
            } else if restRequested {
                event = .rest
            } else if due.timeIntervalSinceNow > 0 {
                _ = cond.wait(until: due)
                continue
            } else {
                event = .timeout
            }

            for effect in phase.step(event, policy: policy) {
                switch effect {
                case .wait(let delay):
                    due = Date(timeIntervalSinceNow: delay)
                case .releaseInstance:
                    cond.unlock()
                    sandbox?.releaseInstance()
                    cond.lock()
                    sandboxBytes = sandbox?.liveBytes ?? 0
                case .tryHibernate, .dropAndExit:
                    guard queue.isEmpty else { continue }
                    let fonts = MathRaster.takeFontStore()
                    _ = phase.step(.hibernateCommitted, policy: policy)
                    restRequested = false
                    cond.unlock()
                    sandbox = nil
                    withExtendedLifetime(fonts) {}
                    cond.lock()
                    if generation == id { sandboxBytes = 0 }
                    cond.unlock()
                    return
                }
            }
        }
    }
}
#endif

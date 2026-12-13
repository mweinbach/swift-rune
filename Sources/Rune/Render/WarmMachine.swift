import Foundation

// MARK: - Explicit GPU Warm-Up Ownership State Machine (`crates/rune/src/render/warm_machine.rs`)

public enum WarmMachine {
    /// Maximum time exit waits for in-flight GPU warm-up threads before ending the process (10 s).
    public static let shutdownTimeoutSeconds: Double = 10.0

    public enum ShutdownOutcome: Sendable, Equatable {
        case drained
        case timedOut(remaining: Int)
    }

    public enum State: Sendable, Equatable {
        case notStarted(draining: Int)
        case running(until: Double, workers: Int)
        case parked(until: Double, workers: Int)
        case cancelled(deadline: Double?, workers: Int)
        case done(timedOutWorkers: Int)

        public static let initial: State = .notStarted(draining: 0)

        public var liveWorkers: Int {
            switch self {
            case let .notStarted(draining): return draining
            case let .running(_, workers), let .parked(_, workers), let .cancelled(_, workers): return workers
            case let .done(timedOut): return timedOut
            }
        }

        public var isStopped: Bool {
            switch self {
            case .cancelled, .done: return true
            case .notStarted, .running, .parked: return false
            }
        }
    }

    public enum Event: Sendable, Equatable {
        case start(until: Double)
        case attachWorker
        case park(until: Double)
        case buildFinished(ok: Bool, now: Double)
        case beginWarmFrame
        case finishWarmFrame(ok: Bool, now: Double)
        case take
        case discard(now: Double)
        case cancel
        case shutdown(deadline: Double)
        case workerExited
        case tick(now: Double)
        case reopen
    }

    public enum Effect: Sendable, Equatable {
        case spawnWorker
        case workerAttached
        case storePayload
        case takePayload
        case dropPayload
        case notifyDone
        case notifyWaiters
    }

    /// Aggregated payload & notification outcome produced by `applyEffects` (`warm_machine.rs::Settle`, `#29ffe62bb`),
    /// allowing the caller to drop any evicted/expired payload strictly outside the lock.
    public struct Settle<T> {
        public var stored: Bool = false
        public var taken: T? = nil
        public var dropped: T? = nil
        public var spawn: Bool = false
        public var notifyDone: Bool = false
        public var notifyWaiters: Bool = false

        public init() {}
    }

    /// Applies `effects` to `stored` / `incoming` inside a lock and returns `Settle<T>` so
    /// `settle.dropped` can be dropped after releasing the lock (`WarmSlot::apply_effects`, `#29ffe62bb`).
    public static func applyEffects<T>(
        _ effects: [Effect],
        stored: inout T?,
        incoming: inout T?
    ) -> Settle<T> {
        var settle = Settle<T>()
        for effect in effects {
            switch effect {
            case .storePayload:
                if let val = incoming {
                    incoming = nil
                    settle.dropped = stored
                    stored = val
                    settle.stored = true
                }
            case .takePayload:
                settle.taken = stored
                stored = nil
            case .dropPayload:
                if let inc = incoming {
                    incoming = nil
                    settle.dropped = inc
                } else {
                    settle.dropped = stored
                    stored = nil
                }
            case .spawnWorker:
                settle.spawn = true
            case .notifyWaiters:
                settle.notifyWaiters = true
            case .notifyDone:
                settle.notifyDone = true
            case .workerAttached:
                break
            }
        }
        return settle
    }

    /// Pure state transition matching `warm_machine::step`.
    public static func step(state: inout State, event: Event) -> [Effect] {
        var fx: [Effect] = []
        switch (state, event) {
        case let (.notStarted(draining), .start(until)):
            state = .running(until: until, workers: draining + 1)
            fx.append(.spawnWorker)
        case let (.running(cur, workers), .start(until)):
            state = .running(until: max(cur, until), workers: workers)
        case let (.parked(cur, workers), .start(until)):
            state = .parked(until: max(cur, until), workers: workers)
        case (.cancelled, .start), (.done, .start):
            break

        case let (.notStarted(draining), .attachWorker):
            state = .notStarted(draining: draining + 1)
            fx.append(.workerAttached)
        case let (.running(until, workers), .attachWorker):
            state = .running(until: until, workers: workers + 1)
            fx.append(.workerAttached)
        case let (.parked(until, workers), .attachWorker):
            state = .parked(until: until, workers: workers + 1)
            fx.append(.workerAttached)
        case (.cancelled, .attachWorker), (.done, .attachWorker):
            break

        case let (.notStarted(draining), .park(until)):
            state = .parked(until: until, workers: draining + 1)
            fx.append(contentsOf: [.storePayload, .spawnWorker, .notifyWaiters])
        case (.running, .park), (.parked, .park), (.cancelled, .park), (.done, .park):
            fx.append(.dropPayload)

        case let (.running(until, workers), .buildFinished(ok: true, now: now)) where now < until:
            state = .parked(until: until, workers: workers)
            fx.append(contentsOf: [.storePayload, .notifyWaiters])
        case let (.running(_, workers), .buildFinished):
            state = .notStarted(draining: workers)
            fx.append(contentsOf: [.dropPayload, .notifyWaiters])
        case (_, .buildFinished):
            fx.append(.dropPayload)

        case let (.parked(until, workers), .beginWarmFrame):
            state = .running(until: until, workers: workers)
            fx.append(contentsOf: [.takePayload, .notifyWaiters])
        case (_, .beginWarmFrame):
            break

        case let (.running(until, workers), .finishWarmFrame(ok: true, now: now)) where now < until:
            state = .parked(until: until, workers: workers)
            fx.append(contentsOf: [.storePayload, .notifyWaiters, .notifyDone])
        case let (.running(_, workers), .finishWarmFrame):
            state = .notStarted(draining: workers)
            fx.append(contentsOf: [.dropPayload, .notifyWaiters, .notifyDone])
        case (_, .finishWarmFrame):
            fx.append(.dropPayload)

        case let (.parked(_, workers), .take):
            state = .notStarted(draining: workers)
            fx.append(contentsOf: [.takePayload, .notifyWaiters])
        case (_, .take):
            break

        case let (.parked(_, workers), .discard):
            state = .notStarted(draining: workers)
            fx.append(contentsOf: [.dropPayload, .notifyWaiters])
        case let (.running(_, workers), .discard(now)):
            state = .running(until: now, workers: workers)
            fx.append(.notifyWaiters)
        case (.notStarted, .discard), (.cancelled, .discard), (.done, .discard):
            break

        case (.notStarted(0), .cancel), (.running(_, 0), .cancel):
            state = .done(timedOutWorkers: 0)
            fx.append(.notifyWaiters)
        case let (.notStarted(draining), .cancel):
            state = .cancelled(deadline: nil, workers: draining)
            fx.append(.notifyWaiters)
        case let (.running(_, workers), .cancel):
            state = .cancelled(deadline: nil, workers: workers)
            fx.append(.notifyWaiters)
        case (.parked(_, 0), .cancel):
            state = .done(timedOutWorkers: 0)
            fx.append(contentsOf: [.dropPayload, .notifyWaiters])
        case let (.parked(_, workers), .cancel):
            state = .cancelled(deadline: nil, workers: workers)
            fx.append(contentsOf: [.dropPayload, .notifyWaiters])
        case (.cancelled, .cancel), (.done, .cancel):
            break

        case (.notStarted(0), .shutdown), (.running(_, 0), .shutdown):
            state = .done(timedOutWorkers: 0)
            fx.append(.notifyWaiters)
        case let (.notStarted(draining), .shutdown(deadline)):
            state = .cancelled(deadline: deadline, workers: draining)
            fx.append(.notifyWaiters)
        case let (.running(_, workers), .shutdown(deadline)):
            state = .cancelled(deadline: deadline, workers: workers)
            fx.append(.notifyWaiters)
        case (.parked(_, 0), .shutdown):
            state = .done(timedOutWorkers: 0)
            fx.append(contentsOf: [.dropPayload, .notifyWaiters])
        case let (.parked(_, workers), .shutdown(deadline)):
            state = .cancelled(deadline: deadline, workers: workers)
            fx.append(contentsOf: [.dropPayload, .notifyWaiters])
        case let (.cancelled(cur, workers), .shutdown(deadline)):
            let bound = cur.map { min($0, deadline) } ?? deadline
            state = .cancelled(deadline: bound, workers: workers)
            fx.append(.notifyWaiters)
        case (.done, .shutdown):
            break

        case let (.notStarted(draining), .workerExited):
            state = .notStarted(draining: max(0, draining - 1))
        case let (.running(until, workers), .workerExited):
            state = .running(until: until, workers: max(0, workers - 1))
        case let (.parked(until, workers), .workerExited):
            state = .parked(until: until, workers: max(0, workers - 1))
        case let (.cancelled(deadline, workers), .workerExited):
            let remaining = max(0, workers - 1)
            if remaining == 0 {
                state = .done(timedOutWorkers: 0)
                fx.append(.notifyWaiters)
            } else {
                state = .cancelled(deadline: deadline, workers: remaining)
            }
        case let (.done(timedOut), .workerExited):
            state = .done(timedOutWorkers: max(0, timedOut - 1))

        case let (.parked(until, workers), .tick(now)) where now >= until:
            state = .notStarted(draining: workers)
            fx.append(contentsOf: [.dropPayload, .notifyWaiters])
        case let (.cancelled(.some(deadline), workers), .tick(now)) where now >= deadline:
            state = .done(timedOutWorkers: workers)
            fx.append(.notifyWaiters)
        case (_, .tick):
            break

        case (.done(0), .reopen):
            state = .notStarted(draining: 0)
        case (_, .reopen):
            break
        }
        return fx
    }
}

extension WarmMachine {
    /// A build's linger period starts when the driver finishes, regardless
    /// of the duration of device creation or an offscreen pass. The public
    /// deadline-based transition API remains available to existing hosts.
    struct Lifetime {
        private(set) var state = State.initial
        private(set) var discarded = false
        private(set) var linger: Double = 0

        mutating func start(linger requested: Double, now: Double) -> [Effect] {
            let interval = max(0, requested)
            switch state {
            case .notStarted:
                discarded = false
                linger = interval
            case .running:
                guard !discarded else { return [] }
                linger = max(linger, interval)
            default: break
            }
            return WarmMachine.step(state: &state, event: .start(until: now + interval))
        }

        mutating func beginWarmFrame(linger requested: Double, now: Double) -> [Effect] {
            guard case .parked(let until, _) = state else { return [] }
            linger = max(0, requested, until - now)
            discarded = false
            return WarmMachine.step(state: &state, event: .beginWarmFrame)
        }

        mutating func step(_ event: Event) -> [Effect] {
            switch event {
            case .buildFinished(_, let now), .finishWarmFrame(_, let now):
                if case .running(_, let workers) = state {
                    let until = discarded ? now : max(now.nextUp, now + linger)
                    state = .running(until: until, workers: workers)
                    discarded = false
                }
            case .discard:
                if case .running = state { discarded = true }
            default: break
            }
            return WarmMachine.step(state: &state, event: event)
        }
    }
}

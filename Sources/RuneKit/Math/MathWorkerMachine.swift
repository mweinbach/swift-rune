import Foundation
import Rune

/// Pure state machine for the math web worker lifecycle: starting it, its init deadline,
/// one render in flight with its own deadline, and restarts after crashes with exponential
/// backoff (`crates/rune-kit/src/math/worker_machine.rs`).
internal enum MathWorkerMachine: Sendable {
    /// Renders waiting for the worker; past it a send is refused and waits in the math cache.
    internal static let maxQueued = 64
    /// How long one render may take before the worker is stopped.
    internal static let deadlineMs: Double = 250.0
    /// How long the worker may take to compile the module and say it is ready.
    internal static let initMs: Double = 5000.0
    /// The longest wait before starting a worker again after crashes in a row.
    internal static let maxBackoffMs: Double = 8000.0

    /// The wait before restarting after `failures` crashes since a worker last came up: none after
    /// one, then 250 ms doubling up to `maxBackoffMs`.
    internal static func backoffMs(_ failures: UInt32) -> Double {
        if failures <= 1 {
            return 0.0
        }
        let shift = min(failures - 2, 10)
        return min(250.0 * Double(UInt32(1) << shift), maxBackoffMs)
    }

    internal enum State<J: Sendable & Equatable>: Sendable, Equatable {
        /// No worker and no restart planned.
        case idle
        /// No worker; one starts at `due` if renders are waiting.
        case backoff(attempt: AttemptToken, due: Double)
        /// `worker` was made and sent the module; it has until `due` to say it's ready.
        case starting(worker: AttemptToken, due: Double)
        /// `worker` is up with nothing to render.
        case ready(worker: AttemptToken)
        /// `worker` renders `job` (sent as `attempt`) and has until `due` to answer.
        case busy(worker: AttemptToken, job: J, attempt: AttemptToken, due: Double)
    }

    internal enum Event<J: Sendable & Equatable>: Sendable, Equatable {
        case enqueue(job: J, now: Double)
        /// Making `worker` or sending it the module failed.
        case spawnFailed(worker: AttemptToken, now: Double)
        /// `worker` compiled the module.
        case ready(worker: AttemptToken, now: Double)
        /// `worker` couldn't compile the module.
        case initFailed(worker: AttemptToken, now: Double)
        /// `worker` raised an error (`onerror`).
        case crashed(worker: AttemptToken, now: Double)
        /// Sending render `attempt` to the worker failed.
        case postFailed(attempt: AttemptToken, now: Double)
        /// The worker answered render `attempt` (`nil` when it couldn't render it).
        case answer(attempt: AttemptToken, bytes: [UInt8]?, now: Double)
        /// The timer armed as `attempt` came due.
        case due(attempt: AttemptToken, now: Double)
    }

    internal enum Effect<J: Sendable & Equatable>: Sendable, Equatable {
        /// Make `worker` and send it the module; on failure answer `.spawnFailed`.
        case spawn(worker: AttemptToken)
        /// Stop `worker` and drop its handlers.
        case kill(worker: AttemptToken)
        /// Send `job` to `worker` as render `attempt`; on failure answer `.postFailed`.
        case post(worker: AttemptToken, attempt: AttemptToken, job: J)
        /// Answer `.due` with `attempt` once the clock reaches `due`.
        case timer(attempt: AttemptToken, due: Double)
        /// The render of `job` is over: the worker's bytes, or `nil` when it failed.
        case finish(job: J, bytes: [UInt8]?)
    }

    internal struct Machine<J: Sendable & Equatable>: Sendable {
        internal private(set) var state: State<J> = .idle
        internal private(set) var queue = MathDeque<J>()
        private var seq = Seq()
        /// Crashes since a worker last came up.
        private var failures: UInt32 = 0

        internal init() {}

        internal var full: Bool {
            queue.count >= MathWorkerMachine.maxQueued
        }

        /// The browser pulls a command after a frame or the previous
        /// answer's rasterization has completed. Start the worker's time
        /// allowance when the host actually posts the command.
        mutating func sent(_ token: AttemptToken, now: Double) -> Double? {
            switch state {
            case let .starting(worker, _) where worker == token:
                let due = now + MathWorkerMachine.initMs
                state = .starting(worker: worker, due: due)
                return due
            case let .busy(worker, job, attempt, _) where attempt == token:
                let due = now + MathWorkerMachine.deadlineMs
                state = .busy(worker: worker, job: job, attempt: attempt, due: due)
                return due
            default:
                return nil
            }
        }

        /// Stop a worker when switching asset bundles. Preserve the attempt
        /// sequence so a late answer cannot complete a newly issued request.
        mutating func reset() -> (worker: AttemptToken?, jobs: [J]) {
            let worker: AttemptToken?
            var jobs: [J] = []
            switch state {
            case .idle, .backoff:
                worker = nil
            case .starting(let token, _), .ready(let token):
                worker = token
            case let .busy(token, job, _, _):
                worker = token
                jobs.append(job)
            }
            jobs.append(contentsOf: queue.drainAll())
            failures = 0
            state = .idle
            return (worker, jobs)
        }

        internal mutating func step(_ event: Event<J>) -> Effects<Effect<J>> {
            var fx = Effects<Effect<J>>.none
            let prev = state
            state = .idle

            switch (prev, event) {
            case (let st, .enqueue(let job, let now)):
                queue.pushBack(job)
                state = st
                switch state {
                case .idle:
                    spawn(now: now, fx: &fx)
                case .ready(let worker):
                    dispatch(worker: worker, now: now, fx: &fx)
                default:
                    break
                }

            case (.starting(let worker, _), .ready(let w, let now)) where w == worker:
                failures = 0
                dispatch(worker: worker, now: now, fx: &fx)

            case (.starting(let worker, _), .spawnFailed(let w, let now)) where w == worker,
                 (.starting(let worker, _), .initFailed(let w, let now)) where w == worker,
                 (.starting(let worker, _), .crashed(let w, let now)) where w == worker:
                fx.push(.kill(worker: worker))
                failQueue(fx: &fx)
                restart(now: now, fx: &fx)

            case (.starting(let worker, let due), .due(let attempt, let now)) where attempt == worker:
                if now < due {
                    state = .starting(worker: worker, due: due)
                    fx.push(.timer(attempt: attempt, due: due))
                } else {
                    fx.push(.kill(worker: worker))
                    failQueue(fx: &fx)
                    restart(now: now, fx: &fx)
                }

            case (.ready(let worker), .crashed(let w, let now)) where w == worker:
                fx.push(.kill(worker: worker))
                restart(now: now, fx: &fx)

            case (.busy(let worker, let job, let attempt, _), .answer(let a, let bytes, let now)) where a == attempt:
                fx.push(.finish(job: job, bytes: bytes))
                dispatch(worker: worker, now: now, fx: &fx)

            case (.busy(let worker, let job, let attempt, let due), .due(let a, let now)) where a == attempt:
                if now < due {
                    state = .busy(worker: worker, job: job, attempt: attempt, due: due)
                    fx.push(.timer(attempt: attempt, due: due))
                } else {
                    crashBusy(worker: worker, job: job, now: now, fx: &fx)
                }

            case (.busy(let worker, let job, _, _), .crashed(let w, let now)) where w == worker:
                crashBusy(worker: worker, job: job, now: now, fx: &fx)

            case (.busy(let worker, let job, let attempt, _), .postFailed(let a, let now)) where a == attempt:
                crashBusy(worker: worker, job: job, now: now, fx: &fx)

            case (.backoff(let attempt, let due), .due(let a, let now)) where a == attempt:
                if now < due {
                    state = .backoff(attempt: attempt, due: due)
                    fx.push(.timer(attempt: attempt, due: due))
                } else if !queue.isEmpty {
                    spawn(now: now, fx: &fx)
                }

            default:
                // A worker, render or timer the state no longer holds: stale.
                state = prev
            }

            return fx
        }

        private mutating func spawn(now: Double, fx: inout Effects<Effect<J>>) {
            let worker = seq.nextAttempt()
            let due = now + MathWorkerMachine.initMs
            state = .starting(worker: worker, due: due)
            fx.push(.spawn(worker: worker))
            fx.push(.timer(attempt: worker, due: due))
        }

        /// The next waiting render goes to `worker`, or it waits ready.
        private mutating func dispatch(worker: AttemptToken, now: Double, fx: inout Effects<Effect<J>>) {
            guard let job = queue.popFront() else {
                state = .ready(worker: worker)
                return
            }
            let attempt = seq.nextAttempt()
            let due = now + MathWorkerMachine.deadlineMs
            fx.push(.post(worker: worker, attempt: attempt, job: job))
            fx.push(.timer(attempt: attempt, due: due))
            state = .busy(worker: worker, job: job, attempt: attempt, due: due)
        }

        private mutating func crashBusy(
            worker: AttemptToken,
            job: J,
            now: Double,
            fx: inout Effects<Effect<J>>
        ) {
            fx.push(.kill(worker: worker))
            fx.push(.finish(job: job, bytes: nil))
            restart(now: now, fx: &fx)
        }

        private mutating func failQueue(fx: inout Effects<Effect<J>>) {
            for job in queue.drainAll() {
                fx.push(.finish(job: job, bytes: nil))
            }
        }

        /// After a crash: start again at once the first time, later after a growing wait.
        private mutating func restart(now: Double, fx: inout Effects<Effect<J>>) {
            failures = failures == UInt32.max ? UInt32.max : failures + 1
            let wait = MathWorkerMachine.backoffMs(failures)
            if wait > 0.0 {
                let attempt = seq.nextAttempt()
                let due = now + wait
                state = .backoff(attempt: attempt, due: due)
                fx.push(.timer(attempt: attempt, due: due))
            } else if queue.isEmpty {
                state = .idle
            } else {
                spawn(now: now, fx: &fx)
            }
        }
    }
}

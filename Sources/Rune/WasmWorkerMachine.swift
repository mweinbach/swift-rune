/// Deterministic lifecycle for an isolated guest. An attempt identifies one
/// fetch, worker generation, request or backoff timer, never the host itself.
struct WasmWorkerMachine<Job> {
    typealias Outcome = Result<[UInt8], WasmWorkerError>

    enum State {
        case unloaded, fetching(UInt32), moduleFailed, idle
        case backoff(UInt32, due: Double)
        case starting(UInt32, due: Double)
        case ready(UInt32)
        case busy(UInt32, Job, requestID: UInt32, due: Double)
        case disposed
    }

    enum Event {
        case enqueue(Job, inputLength: Int)
        case moduleFetched(UInt32, ok: Bool)
        case spawnFailed(UInt32), ready(UInt32), initFailed(UInt32), crashed(UInt32)
        case postFailed(UInt32)
        case reply(UInt32, frame: [UInt8], fatal: Bool)
        case due(UInt32)
        case dispose
    }

    enum Effect {
        case fetchModule(UInt32), abortFetch(UInt32)
        case spawn(UInt32), kill(UInt32)
        case post(UInt32, requestID: UInt32, job: Job)
        case timer(UInt32, due: Double)
        case complete(Job, Outcome)
    }

    let config: WasmWorkerConfig
    private(set) var state: State
    private var queue = QueueDeque<Job>()
    private var sequence: UInt32 = 0
    private var failures: UInt32 = 0

    init(config: WasmWorkerConfig, lazy: Bool) {
        self.config = config
        state = lazy ? .unloaded : .idle
    }

    var status: WasmWorkerStatus {
        switch state {
        case .unloaded: .unloaded
        case .fetching: .loading
        case .moduleFailed: .failed
        case .idle: .idle
        case .backoff: .backoff
        case .starting: .starting
        case .ready: .ready
        case .busy: .busy
        case .disposed: .disposed
        }
    }

    var pendingCount: Int { queue.count + (status == .busy ? 1 : 0) }

    func checkAdmit(_ inputLength: Int) throws(WasmWorkerError) {
        if status == .disposed { throw .disposed }
        if status == .failed { throw .fetchFailed }
        if inputLength > config.maxInputBytes {
            throw .inputTooLarge(length: inputLength, max: config.maxInputBytes)
        }
        if queue.count >= config.maxQueued { throw .queueFull(capacity: config.maxQueued) }
    }

    static func backoffMS(failures: UInt32, max: UInt32) -> Double {
        guard failures > 1, max > 0 else { return 0 }
        let multiplier = UInt32(1) << min(failures - 2, 10)
        return min(250 * Double(multiplier), Double(max))
    }

    mutating func step(_ event: Event, now: Double) -> Effects<Effect> {
        var effects = Effects<Effect>()
        switch (state, event) {
        case (.disposed, _):
            break
        case (_, .dispose):
            let old = state
            state = .disposed
            failures = 0
            switch old {
            case .fetching(let attempt):
                effects.push(.abortFetch(attempt))
            case .starting(let worker, _), .ready(let worker):
                effects.push(.kill(worker))
            case .busy(let worker, let job, _, _):
                effects.push(.kill(worker))
                effects.push(.complete(job, .failure(.disposed)))
            default:
                break
            }
            failQueue(.disposed, &effects)
        case (_, .enqueue(let job, let length)):
            do {
                try checkAdmit(length)
            } catch {
                return .one(.complete(job, .failure(error)))
            }
            queue.pushBack(job)
            switch state {
            case .unloaded:
                let attempt = nextID()
                state = .fetching(attempt)
                effects.push(.fetchModule(attempt))
            case .idle:
                spawn(now, &effects)
            case .ready(let worker):
                dispatch(worker, now, &effects)
            default:
                break
            }
        case (.fetching(let attempt), .moduleFetched(let id, let ok)) where id == attempt:
            if !ok {
                state = .moduleFailed
                failQueue(.fetchFailed, &effects)
            } else if queue.isEmpty {
                state = .idle
            } else {
                spawn(now, &effects)
            }
        case (.starting(let worker, _), .ready(let id)) where worker == id:
            failures = 0
            dispatch(worker, now, &effects)
        case (.starting(let worker, _), .spawnFailed(let id)) where worker == id,
             (.starting(let worker, _), .initFailed(let id)) where worker == id:
            failStartup(worker, .initFailed, now, &effects)
        case (.starting(let worker, _), .crashed(let id)) where worker == id:
            failStartup(worker, .workerCrashed, now, &effects)
        case (.starting(let worker, let due), .due(let id)) where worker == id:
            if now < due { effects.push(.timer(id, due: due)) }
            else { failStartup(worker, .initTimedOut, now, &effects) }
        case (.ready(let worker), .crashed(let id)) where worker == id,
             (.ready(let worker), .reply(let id, _, true)) where worker == id:
            effects.push(.kill(worker))
            restart(now, &effects)
        case (.busy(let worker, let job, let request, _), .reply(let id, let frame, let fatal)) where worker == id:
            guard let (result, stop) = Self.readReply(
                frame, request: request, maxOutput: config.maxOutputBytes, fatal: fatal
            ) else { break }
            if stop { effects.push(.kill(worker)) }
            effects.push(.complete(job, result))
            if stop { restart(now, &effects) }
            else { dispatch(worker, now, &effects) }
        case (.busy(let worker, let job, let request, let due), .due(let id)) where request == id:
            if now < due { effects.push(.timer(id, due: due)) }
            else { failJob(worker, job, .requestTimedOut, now, &effects) }
        case (.busy(let worker, let job, _, _), .crashed(let id)) where worker == id:
            failJob(worker, job, .workerCrashed, now, &effects)
        case (.busy(let worker, let job, let request, _), .postFailed(let id)) where request == id:
            failJob(worker, job, .workerCrashed, now, &effects)
        case (.backoff(let attempt, let due), .due(let id)) where attempt == id:
            if now < due { effects.push(.timer(id, due: due)) }
            else if queue.isEmpty { state = .idle }
            else { spawn(now, &effects) }
        default:
            // A late fetch, message or deadline from a retired generation.
            break
        }
        return effects
    }

    /// A stale success cannot satisfy the next request. A fatal message
    /// still means the guest instance has been lost.
    private static func readReply(
        _ bytes: [UInt8], request: UInt32, maxOutput: Int, fatal: Bool
    ) -> (Outcome, Bool)? {
        do {
            let header = try WasmWorkerWire.header(bytes)
            guard header.requestID == request else { return fatal ? (.failure(.workerCrashed), true) : nil }
            let frame = try WasmWorkerWire.decode(bytes, header, request: false, limit: maxOutput)
            return (frame.kind == .replyOK ? .success(frame.payload) : .failure(.guestFailed), fatal)
        } catch .outputTooLarge(let length, let max) {
            return (.failure(.outputTooLarge(length: length, max: max)), fatal)
        } catch {
            return (.failure(.wire(error)), true)
        }
    }

    private mutating func nextID() -> UInt32 {
        sequence &+= 1
        if sequence == 0 { sequence = 1 }
        return sequence
    }

    private mutating func spawn(_ now: Double, _ effects: inout Effects<Effect>) {
        let worker = nextID()
        let due = now + Double(config.initDeadlineMS)
        state = .starting(worker, due: due)
        effects.push(.spawn(worker))
        effects.push(.timer(worker, due: due))
    }

    private mutating func dispatch(_ worker: UInt32, _ now: Double, _ effects: inout Effects<Effect>) {
        guard let job = queue.popFront() else {
            state = .ready(worker)
            return
        }
        let request = nextID()
        let due = now + Double(config.requestDeadlineMS)
        state = .busy(worker, job, requestID: request, due: due)
        effects.push(.post(worker, requestID: request, job: job))
        effects.push(.timer(request, due: due))
    }

    private mutating func failQueue(_ error: WasmWorkerError, _ effects: inout Effects<Effect>) {
        while let job = queue.popFront() { effects.push(.complete(job, .failure(error))) }
    }

    private mutating func failStartup(
        _ worker: UInt32, _ error: WasmWorkerError, _ now: Double, _ effects: inout Effects<Effect>
    ) {
        effects.push(.kill(worker))
        failQueue(error, &effects)
        restart(now, &effects)
    }

    private mutating func failJob(
        _ worker: UInt32, _ job: Job, _ error: WasmWorkerError, _ now: Double, _ effects: inout Effects<Effect>
    ) {
        effects.push(.kill(worker))
        effects.push(.complete(job, .failure(error)))
        restart(now, &effects)
    }

    private mutating func restart(_ now: Double, _ effects: inout Effects<Effect>) {
        if failures < UInt32.max { failures += 1 }
        let wait = Self.backoffMS(failures: failures, max: config.maxBackoffMS)
        if wait > 0 {
            let attempt = nextID()
            state = .backoff(attempt, due: now + wait)
            effects.push(.timer(attempt, due: now + wait))
        } else if queue.isEmpty {
            state = .idle
        } else {
            spawn(now, &effects)
        }
    }
}

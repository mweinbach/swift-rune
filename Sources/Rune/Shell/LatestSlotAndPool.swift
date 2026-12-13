import Foundation

/// Monotonically increasing attempt tag for `LatestSlot` (`rune::machine::Attempt`).
internal struct LatestAttempt: Equatable, Hashable, Sendable {
    let rawValue: UInt64
}

/// Sequence generator issuing unique `LatestAttempt` values (`rune::machine::Seq`).
internal struct LatestSeq: Sendable {
    private var counter: UInt64 = 0

    mutating func next() -> LatestAttempt {
        counter &+= 1
        return LatestAttempt(rawValue: counter)
    }
}

/// State machine tracking debounced, running, and settled requests (`rune::latest::Slot<T>`).
internal struct LatestSlot<T: Sendable>: @unchecked Sendable {
    struct Job: @unchecked Sendable {
        let attempt: LatestAttempt
        let due: Double
        let work: @Sendable () throws -> T?
    }

    enum Request {
        case settled(T?)
        case waiting(Job)
        case running(LatestAttempt)
    }

    var seq = LatestSeq()
    var request: Request = .settled(nil)
    var driven: Bool = false
    /// Equality includes the submitted Swift type. AnyHashable alone would
    /// collapse Int(1), UInt(1), and Double(1) into a single request.
    struct Key: Sendable {
        let type: ObjectIdentifier
        let value: any Sendable

        init<K: Equatable & Sendable>(_ key: K) {
            type = ObjectIdentifier(K.self)
            value = key
        }

        func matches<K: Equatable & Sendable>(_ key: K) -> Bool {
            guard type == ObjectIdentifier(K.self), let stored = value as? K else { return false }
            return stored == key
        }
    }

    var key: Key?
    var waker: (@Sendable () -> Void)?

    init(waker: (@Sendable () -> Void)? = nil) {
        self.waker = waker
    }

    /// Whether `attempt` is the newest request and still running, so its answer may land.
    func runs(_ attempt: LatestAttempt) -> Bool {
        if case .running(let active) = request {
            return active == attempt
        }
        return false
    }

    var isPending: Bool {
        switch request {
        case .waiting, .running: return true
        case .settled: return false
        }
    }

    /// Return only scalar scheduling data. A job copied across cond.wait
    /// could otherwise release superseded user captures under the slot lock.
    var waiting: (due: Double, attempt: LatestAttempt)? {
        guard case .waiting(let job) = request else { return nil }
        return (job.due, job.attempt)
    }

    var settledValue: T?? {
        if case .settled(let value) = request {
            return .some(value)
        }
        return nil
    }

    /// Supersedes every earlier request, waiting until `due` and returning any superseded request
    /// so the caller drops it outside the lock (`2d480018f`).
    @discardableResult
    mutating func wait(due: Double, work: @escaping @Sendable () throws -> T?) -> Request {
        let attempt = seq.next()
        let previous = request
        request = .waiting(Job(attempt: attempt, due: due, work: work))
        return previous
    }

    /// Drops the newest request, running or not, returning any superseded request and key
    /// so the caller drops them outside the lock (`2d480018f`).
    @discardableResult
    mutating func cancel() -> (previous: Request, oldKey: Key?) {
        let previous = request
        let oldKey = key
        request = .settled(nil)
        key = nil
        return (previous, oldKey)
    }

    /// Transitions the waiting request into `.running` and returns its job.
    mutating func start() -> Job? {
        guard case .waiting(let job) = request else {
            return nil
        }
        request = .running(job.attempt)
        return job
    }

    /// Applies `outcome` for `attempt` if still current; returns `waker` only when a non-nil answer
    /// landed, plus any superseded answer to drop once unlocked (`latest.rs::Slot::land`, r573).
    @discardableResult
    mutating func landWithStale(
        _ attempt: LatestAttempt,
        _ outcome: Result<T?, Error>
    ) -> (waker: (@Sendable () -> Void)?, stale: T?) {
        guard runs(attempt) else {
            let stale: T? = (try? outcome.get()) ?? nil
            return (nil, stale)
        }
        let answer: T? = (try? outcome.get()) ?? nil
        let landed = (answer != nil)
        request = .settled(answer)
        return (landed ? waker : nil, nil)
    }

    /// Applies `outcome` for `attempt` if still current; returns `waker` only when a non-nil answer landed.
    @discardableResult
    mutating func land(
        _ attempt: LatestAttempt,
        _ outcome: Result<T?, Error>
    ) -> (@Sendable () -> Void)? {
        landWithStale(attempt, outcome).waker
    }
}

/// Work item driven by `LatestPool` (`rune::latest::pool::Drive`).
internal protocol LatestDrive: AnyObject, Sendable {
    func drive()
    func driveThrowing() throws
}

extension LatestDrive {
    func driveThrowing() throws {
        drive()
    }
}

/// Shared slot-driving wrapper shared between `Latest<T>` and `LatestPool` (`rune::latest::Inner<T>`).
internal final class LatestInner<T: Sendable>: LatestDrive, @unchecked Sendable {
    let cond = NSCondition()
    var slot: LatestSlot<T>
    /// Optional throwing waker test seam (mirrors Rust `catch_unwind` around `wake()` in r573).
    var throwingWaker: (@Sendable () throws -> Void)?

    init(waker: (@Sendable () -> Void)?, throwingWaker: (@Sendable () throws -> Void)? = nil) {
        self.slot = LatestSlot<T>(waker: waker)
        self.throwingWaker = throwingWaker
    }

    func drive() { drive(ifWaitingFor: nil) }

    func drive(ifWaitingFor attempt: LatestAttempt?) {
        cond.lock()
        if let attempt, slot.waiting?.attempt != attempt {
            cond.unlock()
            return
        }
        let started: LatestSlot<T>.Job
        while true {
            guard let job = slot.waiting else {
                slot.driven = false
                cond.unlock()
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            if job.due <= now {
                slot.driven = false
                guard let jobToRun = slot.start() else {
                    cond.unlock()
                    return
                }
                started = jobToRun
                break
            }
            #if os(WASI)
            cond.unlock()
            WASIEventLoop.schedule(after: job.due - now) { self.drive(ifWaitingFor: job.attempt) }
            return
            #else
            _ = cond.wait(until: Date().addingTimeInterval(job.due - now))
            #endif
        }
        cond.unlock()

        let outcome: Result<T?, Error>
        do {
            outcome = .success(try started.work())
        } catch {
            outcome = .failure(error)
        }

        cond.lock()
        let (wake, stale) = slot.landWithStale(started.attempt, outcome)
        let extraWake = (wake != nil) ? throwingWaker : nil
        cond.broadcast()
        cond.unlock()
        // Drop any superseded answer outside the slot lock (`1a3eb449f`).
        withExtendedLifetime((stale, outcome, started)) {}
        wake?()
        if let extraWake {
            try? extraWake()
        }
    }
}

/// Bounded worker thread pool for `Latest<T>` requests (`rune::latest::pool::Pool`).
internal final class LatestPool: @unchecked Sendable {
    static let maxDefaultThreads = 4
    static let defaultIdleExit: TimeInterval = 10.0

    static let shared = LatestPool(
        maxThreads: maxDefaultThreads,
        idleExit: defaultIdleExit
    )

    private let cond = NSCondition()
    private var queue = QueueDeque<any LatestDrive>()
    private var liveThreads: Int = 0
    private var idleThreads: Int = 0
    private var startedThreads: Int = 0
    private let maxThreads: Int
    private let idleExit: TimeInterval
    private var refuseWorkerSpawns: Bool = false

    init(maxThreads: Int, idleExit: TimeInterval) {
        self.maxThreads = max(1, maxThreads)
        self.idleExit = max(0.001, idleExit)
    }

    /// Test seam simulating worker thread spawn refusal (`2d480018f`).
    func setRefuseWorkers(_ refuse: Bool) {
        cond.lock()
        refuseWorkerSpawns = refuse
        cond.unlock()
    }

    /// Submits `task`; returns `true` when queued on an active or newly started worker, or `false`
    /// when no live worker exists, a new worker could not be started, and the task was rolled back
    /// (`latest/pool.rs::Pool::submit`, `1a3eb449f`).
    @discardableResult
    func submit(_ task: any LatestDrive) -> Bool {
        #if os(WASI)
        WASIEventLoop.schedule { try? task.driveThrowing() }
        return true
        #else
        cond.lock()
        queue.pushBack(task)
        cond.signal()
        if queue.count <= idleThreads || liveThreads >= maxThreads {
            cond.unlock()
            return true
        }
        if refuseWorkerSpawns {
            if liveThreads > 0 {
                // At least one live worker will drain the queued task once it finishes.
                cond.unlock()
                return true
            }
            // No worker is alive to drain the queue: take the task back if not already popped.
            var removed = false
            var remaining = QueueDeque<any LatestDrive>()
            while let queued = queue.popFront() {
                if !removed && queued === task {
                    removed = true
                } else {
                    remaining.pushBack(queued)
                }
            }
            queue = remaining
            cond.unlock()
            return !removed
        }
        liveThreads += 1
        startedThreads += 1
        cond.unlock()

        let thread = Thread { [self] in
            self.work()
        }
        thread.name = "rune-latest"
        thread.start()
        return true
        #endif
    }

    private func work() {
        var guardActive = true
        defer {
            if guardActive {
                cond.lock()
                let respawn: Bool
                if queue.isEmpty || idleThreads >= queue.count {
                    liveThreads -= 1
                    if !queue.isEmpty {
                        cond.signal()
                    }
                    respawn = false
                } else {
                    startedThreads += 1
                    respawn = true
                }
                let refused = refuseWorkerSpawns
                cond.unlock()

                if respawn {
                    if refused {
                        cond.lock()
                        liveThreads -= 1
                        startedThreads -= 1
                        cond.unlock()
                    } else {
                        let thread = Thread { [self] in
                            self.work()
                        }
                        thread.name = "rune-latest"
                        thread.start()
                    }
                }
            }
        }
        cond.lock()
        while true {
            if let task = queue.popFront() {
                cond.unlock()
                do {
                    try task.driveThrowing()
                } catch {
                    // Simulate unwind: leave `guardActive = true` so defer decrements/respawns.
                    return
                }
                cond.lock()
                continue
            }
            idleThreads += 1
            let deadline = Date().addingTimeInterval(idleExit)
            let signaled = cond.wait(until: deadline)
            idleThreads -= 1
            if (!signaled || Date() >= deadline) && queue.isEmpty {
                liveThreads -= 1
                guardActive = false
                cond.unlock()
                return
            }
        }
    }

    /// Returns `(liveThreads, startedThreads)` for pool tests.
    func threads() -> (live: Int, started: Int) {
        cond.lock()
        defer { cond.unlock() }
        return (liveThreads, startedThreads)
    }
}

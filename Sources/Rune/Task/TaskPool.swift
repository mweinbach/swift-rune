// Native task workers. Two threads stay warm after a burst by default.
// Idle workers retire after a minute unless the application explicitly
// sets a floor. Extra workers finish ten seconds after their last job.
// Timer waits use a separate lazy thread without a worker stack.

import Foundation

/// Per-thread idle-tidy schedule (`task::Tidy` after a063e1d42): an explicit two-state machine so a
/// thread never arms a timer before work or without a hook, never purges after every close burst,
/// and still tidies on exit when work ran since its last tidy. Times are seconds on one monotonic
/// clock.
public struct RuneWorkerTidy: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        /// No work ran since the last tidy; `last` is when this thread last ran the hook.
        case idle(last: Double?)
        /// Work ran since the last tidy; run the hook once nothing arrives before `due` (when a
        /// hook is installed), or unconditionally when a pool worker exits.
        case pending(last: Double?, due: Double)
    }

    public private(set) var state: State

    /// `Tidy::new`.
    public init() {
        state = .idle(last: nil)
    }

    private var last: Double? {
        switch state {
        case .idle(let last), .pending(let last, _): return last
        }
    }

    /// `Tidy::on_work_with`: work ran at `now`; the scheduled tidy is due `idle` later, but no
    /// sooner than `minGap` after the previous tidy.
    public func onWork(now: Double, idle: Double = RuneTask.idleTimeout, minGap: Double = RuneTask.idleMinGap) -> RuneWorkerTidy {
        let last = self.last
        let due = last.map { max($0 + minGap, now + idle) } ?? (now + idle)
        var next = self
        next.state = .pending(last: last, due: due)
        return next
    }

    /// `Tidy::wait`: how long to wait before the scheduled tidy, or `nil` to wait untimed (no hook,
    /// or no work since the last tidy).
    public func wait(now: Double, hasHook: Bool) -> Double? {
        guard hasHook else { return nil }
        switch state {
        case .idle: return nil
        case .pending(_, let due): return max(0.0, due - now)
        }
    }

    /// `Tidy::take_due`: whether the scheduled tidy is due at `now` (and records it ran).
    public mutating func takeDue(now: Double, hasHook: Bool) -> Bool {
        guard hasHook, case let .pending(_, due) = state, now >= due else { return false }
        state = .idle(last: now)
        return true
    }

    /// `Tidy::take_on_exit`: whether a retiring worker tidies on its way out (work ran since its
    /// last tidy, whatever the min gap says).
    public mutating func takeOnExit(hasHook: Bool) -> Bool {
        guard hasHook, case .pending = state else { return false }
        state = .idle(last: nil)
        return true
    }
}

#if !os(WASI)

/// The shared native task pool (`task/pool.rs`).
public final class RuneTaskPool: @unchecked Sendable {
    /// Default number of threads kept warm between bursts (`DEFAULT_KEEP`).
    public static let defaultKeep = 2
    /// How long any other thread waits after its last task before it ends (`LINGER`).
    public static let linger: Double = 10.0
    /// The default floor may retire after a minute of uninterrupted idleness.
    public static let keepIdleExit: Double = 60.0
    /// Each thread's stack reservation (`STACK`): image decoding runs here.
    public static let stackSize = 8 * 1024 * 1024

    /// What a retiring or idle worker runs (`TidyHook`): the process-wide `RuneTask.onIdle` hook,
    /// or an injected one for tests.
    public enum TidyHook: Sendable {
        case global
        case custom((@Sendable () -> Void)?)

        var isSet: Bool {
            switch self {
            case .global: return RuneTask.hasIdleHook
            case .custom(let hook): return hook != nil
            }
        }

        func run() {
            switch self {
            case .global: RuneTask.idle()
            case .custom(let hook): hook?()
            }
        }
    }

    /// The pool `RuneTask.setKeepThreads` configures.
    public static let shared = RuneTaskPool(
        keep: defaultKeep,
        linger: linger,
        tidyIdle: RuneTask.idleTimeout,
        tidyMinGap: RuneTask.idleMinGap,
        tidy: .global,
        hibernateAfter: keepIdleExit
    )

    private let cond = NSCondition()
    private var jobs = QueueDeque<(name: String, work: @Sendable () -> Void)>()
    private var hibernateAfter: Double?
    let timers = RuneTaskTimers()
    /// Threads waiting for a task now.
    private var idle = 0
    private var threadCount = 0
    /// Idle threads kept alive indefinitely.
    private var keepCount: Int
    let lingerSeconds: Double
    private let tidyIdle: Double
    private let tidyMinGap: Double
    private let tidy: TidyHook

    public init(keep: Int, linger: Double, tidyIdle: Double, tidyMinGap: Double,
                tidy: TidyHook, hibernateAfter: Double? = nil) {
        self.hibernateAfter = hibernateAfter.map { max(0, $0) }
        self.keepCount = max(0, keep)
        self.lingerSeconds = max(0, linger)
        self.tidyIdle = tidyIdle
        self.tidyMinGap = tidyMinGap
        self.tidy = tidy
    }

    static var now: Double {
        Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000.0
    }

    /// `Pool::set_keep`: applies from here on, including to idle workers already waiting.
    public func setKeep(_ keep: Int) {
        cond.lock()
        defer { cond.unlock() }
        let keep = max(0, keep)
        guard keepCount != keep || hibernateAfter != nil else { return }
        hibernateAfter = nil
        keepCount = keep
        if idle > 0 { cond.broadcast() }
    }

    /// `Pool::keep`.
    public var keep: Int {
        cond.lock()
        defer { cond.unlock() }
        return keepCount
    }

    /// Live worker threads (`Pool::threads`).
    public var threads: Int {
        cond.lock()
        defer { cond.unlock() }
        return threadCount
    }

    /// Wakes every idle worker without giving it work (`Pool::wake_all`, tests).
    func wakeAll() {
        cond.lock()
        cond.broadcast()
        cond.unlock()
    }

    /// `PoolHandle::run`: queues `work`, and starts a thread for it when every thread is busy.
    public func run(name: String, work: @escaping @Sendable () -> Void) throws {
        cond.lock()
        defer { cond.unlock() }
        jobs.pushBack((name, work))
        cond.signal()
        if idle >= jobs.count { return }
        let thread = Thread { [self] in worker() }
        thread.name = "rune-task"
        thread.stackSize = Self.stackSize
        threadCount += 1
        thread.start()
    }

    /// The worker loop. A worker retires `linger` after its last task (never reset by spurious
    /// wakes, stolen notifies, or keep changes) and runs its tidy on the way out whenever it ran
    /// work since its last tidy.
    private func worker() {
        var tidyState = RuneWorkerTidy()
        var lastActive = Self.now
        cond.lock()
        while true {
            if !jobs.isEmpty {
                var job = jobs.popFront()
                cond.unlock()
                Thread.current.name = job?.name
                job?.work()
                // Captures can enqueue more work from deinit. Release the job
                // before locking and remove it from the queue on first use.
                job = nil
                let now = Self.now
                lastActive = now
                tidyState = tidyState.onWork(now: now, idle: tidyIdle, minGap: tidyMinGap)
                cond.lock()
                continue
            }

            let now = Self.now
            let retireAfter = threadCount > keepCount ? lingerSeconds : hibernateAfter
            let hasTidy = tidy.isSet
            let action = Self.nextWorkerAction(
                now: now,
                exitDue: retireAfter.map { lastActive + $0 },
                tidyWait: tidyState.wait(now: now, hasHook: hasTidy)
            )
            switch action {
            case .exit:
                threadCount -= 1
                let runTidy = tidyState.takeOnExit(hasHook: hasTidy)
                cond.unlock()
                if runTidy { tidy.run() }
                return
            case .tidy:
                _ = tidyState.takeDue(now: now, hasHook: hasTidy)
                cond.unlock()
                tidy.run()
                cond.lock()
            case .wait(let timeout):
                idle += 1
                if let timeout {
                    _ = cond.wait(until: Date(timeIntervalSinceNow: min(timeout, 86_400)))
                } else {
                    cond.wait()
                }
                idle -= 1
            }
        }
    }

    enum WorkerAction: Equatable { case exit, tidy, wait(Double?) }

    static func nextWorkerAction(now: Double, exitDue: Double?, tidyWait: Double?) -> WorkerAction {
        if let exitDue, exitDue <= now { return .exit }
        if let tidyWait, tidyWait <= 0 { return .tidy }
        guard let exitDue else { return .wait(tidyWait) }
        return .wait(min(exitDue - now, tidyWait ?? .infinity))
    }
}

#endif

extension RuneTask {
    #if os(WASI)
    nonisolated(unsafe) private static var wasiKeepThreads = 2
    #endif

    /// Sets how many idle worker threads the shared native task pool keeps alive indefinitely
    /// (`task::set_keep_threads`, backing `App::task_pool_keep_threads`, default `2`). Applies
    /// process-wide from here on, including to idle workers already waiting. `0` lets every worker
    /// retire ten seconds after its last task (tidying on its way out); the next pooled spawn
    /// starts a worker on demand. Ignored on the web.
    public static func setKeepThreads(_ keep: Int) {
        #if os(WASI)
        wasiKeepThreads = max(0, keep)
        #else
        RuneTaskPool.shared.setKeep(keep)
        #endif
    }

    /// Current idle-thread floor of the shared native task pool (`task::keep_threads`).
    public static var keepThreads: Int {
        #if os(WASI)
        return wasiKeepThreads
        #else
        return RuneTaskPool.shared.keep
        #endif
    }

    /// Runs `work` on a shared native task thread (`task::spawn`'s pool path): a waiting thread
    /// takes it, or a new one starts when every thread is busy. On the web it runs after the
    /// current event, like `RuneTask.spawn`.
    public static func spawnPooled(name: String, work: @escaping @Sendable () -> Void) throws {
        #if os(WASI)
        WebTaskPool.shared.submit(.foreground) { work() }
        #else
        try RuneTaskPool.shared.run(name: name, work: work)
        #endif
    }

    /// Schedule non-interactive work. Native builds share the normal worker
    /// pool. In the browser the last four runners remain available to input,
    /// foreground work and served channels while background work is waiting.
    public static func spawnBackground(name: String, work: @escaping @Sendable () -> Void) throws {
        #if os(WASI)
        WebTaskPool.shared.submit(.background) { work() }
        #else
        try RuneTaskPool.shared.run(name: name, work: work)
        #endif
    }
}

extension App {
    /// Sets how many idle worker threads Rune's shared native task pool keeps alive indefinitely
    /// (default `2`, allowed to hibernate until explicitly configured) (`App::task_pool_keep_threads`, upstream a063e1d42).
    ///
    /// Applies process-wide from here on, including to idle workers already waiting in the pool.
    /// Passing `0` lets every worker retire ten seconds after its last task (running the
    /// `RuneTask.onIdle` hook on its way out whenever it ran work since its last tidy); the next
    /// pooled spawn starts a worker on demand. Ignored on the web.
    public func taskPoolKeepThreads(_ keep: Int) -> App {
        RuneTask.setKeepThreads(keep)
        return self
    }
}

// Port of `crates/rune-core/src/task/pool.rs` and the `Tidy` changes in `task.rs`
// (upstream a063e1d42, #3307: `App::task_pool_keep_threads` + tidy retiring workers).
//
// Native task threads, shared: a task runs on a thread that's waiting for one, and a new thread
// starts only when none is. Up to `keep` threads (default `RuneTaskPool.defaultKeep`, configurable
// through `RuneTask.setKeepThreads(_:)` / `App.taskPoolKeepThreads`) wait indefinitely; any other
// thread ends `RuneTaskPool.linger` after its last task, running `RuneTask.onIdle`'s hook on its way
// out when it ran work since its last tidy. So a burst of tasks reuses threads instead of making and
// ending one each, while an app that wants idle threads and their allocator heaps gone between
// bursts can set `keep` to zero. Ignored on the web (WASI has no threads).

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
    /// Default number of threads that wait for tasks for as long as the process lives (`DEFAULT_KEEP`).
    public static let defaultKeep = 2
    /// How long any other thread waits after its last task before it ends (`LINGER`).
    public static let linger: Double = 10.0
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
        tidy: .global
    )

    private let cond = NSCondition()
    private var jobs: [(name: String, work: @Sendable () -> Void)] = []
    private var head = 0
    /// Threads waiting for a task now.
    private var idle = 0
    private var threadCount = 0
    /// Idle threads kept alive indefinitely.
    private var keepCount: Int
    private let lingerSeconds: Double
    private let tidyIdle: Double
    private let tidyMinGap: Double
    private let tidy: TidyHook

    public init(keep: Int, linger: Double, tidyIdle: Double, tidyMinGap: Double, tidy: TidyHook) {
        self.keepCount = max(0, keep)
        self.lingerSeconds = linger
        self.tidyIdle = tidyIdle
        self.tidyMinGap = tidyMinGap
        self.tidy = tidy
    }

    private static var now: Double {
        Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000.0
    }

    /// `Pool::set_keep`: applies from here on, including to idle workers already waiting.
    public func setKeep(_ keep: Int) {
        cond.lock()
        defer { cond.unlock() }
        let keep = max(0, keep)
        guard keepCount != keep else { return }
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

    private var pending: Int { jobs.count - head }

    private func popJob() -> (name: String, work: @Sendable () -> Void)? {
        guard head < jobs.count else { return nil }
        let job = jobs[head]
        head += 1
        if head > 64 && head * 2 > jobs.count {
            jobs.removeFirst(head)
            head = 0
        }
        return job
    }

    /// `PoolHandle::run`: queues `work`, and starts a thread for it when every thread is busy.
    public func run(name: String, work: @escaping @Sendable () -> Void) throws {
        cond.lock()
        defer { cond.unlock() }
        jobs.append((name, work))
        cond.signal()
        if idle >= pending { return }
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
            if let job = popJob() {
                cond.unlock()
                job.work()
                let now = Self.now
                lastActive = now
                tidyState = tidyState.onWork(now: now, idle: tidyIdle, minGap: tidyMinGap)
                cond.lock()
                continue
            }

            let now = Self.now
            let lingerDue = lastActive + lingerSeconds
            let hasTidy = tidy.isSet

            if threadCount > keepCount && now >= lingerDue {
                threadCount -= 1
                let runTidy = tidyState.takeOnExit(hasHook: hasTidy)
                cond.unlock()
                if runTidy { tidy.run() }
                return
            }

            if tidyState.takeDue(now: now, hasHook: hasTidy) {
                cond.unlock()
                tidy.run()
                cond.lock()
                continue
            }

            let lingerWait: Double? = threadCount > keepCount ? max(0.0, lingerDue - now) : nil
            let tidyWait = tidyState.wait(now: now, hasHook: hasTidy)
            let wait: Double?
            switch (lingerWait, tidyWait) {
            case let (a?, b?): wait = min(a, b)
            case let (a?, nil): wait = a
            case let (nil, b?): wait = b
            case (nil, nil): wait = nil
            }

            idle += 1
            if let wait {
                _ = cond.wait(until: Date(timeIntervalSinceNow: wait))
            } else {
                cond.wait()
            }
            idle -= 1
        }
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
        spawn(name: name, work: work)
        #else
        try RuneTaskPool.shared.run(name: name, work: work)
        #endif
    }
}

extension App {
    /// Sets how many idle worker threads Rune's shared native task pool keeps alive indefinitely
    /// (default `2`) (`App::task_pool_keep_threads`, upstream a063e1d42).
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

import Foundation

/// Elapsed process age used by launch profiling and the desktop ready signal.
public func processAge() -> TimeInterval? { PerfLaunch.processAge() }

extension PerfLaunch {
    /// One application launch, shared by all windows. The first view and init
    /// are observed independently so later windows cannot overwrite either.
    struct Measurement {
        private var run: (stamp: UInt64, age: Double)?
        private var initMs: Double?
        private var viewMs: Double?
        private var done = false

        mutating func begin(now: UInt64, age: Double?) {
            guard run == nil else { return }
            run = (now, (age ?? 0) * 1000)
        }

        mutating func recordInit(milliseconds: Double) {
            if run != nil && initMs == nil && !done { initMs = milliseconds }
        }

        mutating func recordView(milliseconds: Double) {
            if run != nil && viewMs == nil && !done { viewMs = milliseconds }
        }

        mutating func finish(now: UInt64) -> String? {
            guard let run, !done else { return nil }
            done = true
            let total = run.age + Double(max(run.stamp, now) - run.stamp) / 1_000_000
            return PerfLaunch.report(setupMs: run.age, initMs: initMs ?? 0, viewMs: viewMs ?? 0, totalMs: total)
        }
    }

    #if DEBUG && !os(WASI)
    private static let lock = NSLock()
    nonisolated(unsafe) private static var launch = Measurement()
    #endif

    static func runStarts() {
        #if DEBUG && !os(WASI)
        PerfWarn.warm()
        let age = processAge()
        lock.withLock { launch.begin(now: RuneExecutionContext.uptimeNanoseconds, age: age) }
        #endif
    }

    static func initialize<Value>(_ body: () -> Value) -> Value {
        #if DEBUG && !os(WASI)
        let start = RuneExecutionContext.uptimeNanoseconds
        defer {
            let delta = max(start, RuneExecutionContext.uptimeNanoseconds) - start
            lock.withLock { launch.recordInit(milliseconds: Double(delta) / 1_000_000) }
        }
        return PerfWarn.Stall.timed("init", body)
        #else
        return body()
        #endif
    }

    static func recordFirstView(since start: UInt64) {
        #if DEBUG && !os(WASI)
        let delta = max(start, RuneExecutionContext.uptimeNanoseconds) - start
        lock.withLock { launch.recordView(milliseconds: Double(delta) / 1_000_000) }
        #endif
    }

    static func firstFrame() {
        #if DEBUG && !os(WASI)
        if let report = lock.withLock({ launch.finish(now: RuneExecutionContext.uptimeNanoseconds) }) {
            PerfWarn.warnOnce(site: "first frame") { report }
        }
        #endif
    }
}

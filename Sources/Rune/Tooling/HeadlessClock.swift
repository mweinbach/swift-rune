import Foundation

extension HeadlessRunner {
    /// Delay startup before collecting first-pixel timings so a sampling
    /// profiler can attach without making the run itself look slower.
    static func waitForProfiler() {
        #if !os(WASI)
        guard let raw = ProcessInfo.processInfo.environment["RUNE_HEADLESS_WAIT"],
              let seconds = Double(raw), let bounded = boundedDurationSeconds(seconds),
              bounded > 0 else { return }
        Thread.sleep(forTimeInterval: bounded)
        #endif
    }

    /// Wait for a mount, including a mounted target outside the viewport.
    /// A later point lookup checks visibility separately. Return true only
    /// when the frame start time should be reset to exclude the wall wait.
    static func awaitKey(
        _ key: String, seconds: Double, wake: HeadlessWakeSignal,
        mounted: () -> Bool, pump: () throws -> Bool
    ) throws -> Bool {
        guard !mounted() else { return false }
        let deadline = try waitUntil(startNs: RuneExecutionContext.uptimeNanoseconds, seconds: seconds)
        while true {
            if try !pump() || mounted() { return true }
            let now = RuneExecutionContext.uptimeNanoseconds
            guard now < deadline else {
                let duration = seconds.rounded() == seconds ? String(Int64(seconds)) : String(seconds)
                throw ToolingError.invalidArgument(
                    "script: no element with key \(String(reflecting: key)) after \(duration) s"
                )
            }
            wake.wait(timeout: min(Double(deadline - now) / 1e9, 0.02))
        }
    }
}

#if !os(WASI)
extension HeadlessWakeSignal {
    /// A wake drains pending updates without moving the clock or shifting
    /// the next tick. A quit handler may move the cleanup deadline earlier.
    @discardableResult
    func waitRealtime(
        until target: Double, since start: Double, cleanup: () -> Double? = { nil },
        onWake: (_ elapsed: Double) -> Bool
    ) -> Bool {
        while true {
            let elapsed = max(0, RuneExecutionContext.hostUptime - start)
            let deadline = min(target, cleanup() ?? target)
            guard elapsed < deadline else { return true }
            guard wait(timeout: deadline - elapsed) else { continue }
            let current = min(target, max(0, RuneExecutionContext.hostUptime - start))
            if !onWake(current) { return false }
        }
    }
}
#endif

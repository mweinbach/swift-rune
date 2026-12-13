import Foundation
import RunePerf

/// Captures only the chosen window after startup, input and background peers
/// have been processed. All samples in a shutter exposure share one row.
internal final class HeadlessFrameProfile {
    private let log: FrameProfileLog
    private let previousMode: UInt
    private var cpu: ThreadCpuMark?
    private var allocations: UInt64 = 0
    private var commits: UInt64 = 0
    private var shaped: UInt64 = 0
    private var encodeStart: UInt64 = 0
    private var encodeNs: UInt64 = 0
    private var updateMs = 0.0
    private var causes: UInt16 = 0

    init?(frames: Int, environment: [String: String] = ProcessInfo.processInfo.environment) {
        let path = environment["RUNE_FRAME_LOG"]
        guard path != nil || environment["RUNE_FRAME_PROFILE"] == "1" else { return nil }
        previousMode = FrameProfiling.beginLog()
        log = FrameProfileLog.open(path: path, frames: frames)
    }

    /// Convert the raw reading before taking the phases. A Windows sample
    /// that started before the cycle rate arrived can still be measured.
    static func frameCpuMs(
        _ mark: ThreadCpuMark?,
        since: (ThreadCpuMark) -> Double? = threadCpuSince
    ) -> Double? {
        mark.flatMap(since).map { $0 / 1e6 }
    }

    func begin<State>(_ runtime: Runtime<State>) {
        _ = takeFramePhases()
        allocations = ProcessCountingAllocator.shared.threadAllocations()
        commits = runtime.commitCount
        shaped = runtime.textSystem.shapedCallCount
        cpu = threadCpuMark()
        causes = 0
        encodeNs = 0
    }

    func encodeBegin() {
        encodeStart = RuneExecutionContext.uptimeNanoseconds
    }

    func encodeEnd() {
        encodeNs &+= RuneExecutionContext.uptimeNanoseconds &- encodeStart
    }

    func updated(ms: Double, commitWhy: UInt16 = 0) {
        // In a multi-sample exposure some draws precede later updates.
        updateMs = max(0, ms - Double(encodeNs) / 1e6)
        // A motion-gate observer may take the same causes before finish.
        causes |= commitWhy
    }

    func finish<State>(_ runtime: Runtime<State>, frame: Int, events: Int, animating: Bool) {
        let cpuMs = Self.frameCpuMs(cpu)
        let phases = takeFramePhases()
        let allocated = ProcessCountingAllocator.shared.threadAllocations()
        let names = CommitWhy.names(causes | runtime.commitWhy)
        runtime.commitWhy = 0
        log.push(.init(
            frame: frame,
            commits: Int(clamping: runtime.commitCount &- min(commits, runtime.commitCount)),
            shaped: Int(clamping: runtime.textSystem.shapedCallCount &- min(shaped, runtime.textSystem.shapedCallCount)),
            animating: animating, why: names, phases: phases, updateMs: updateMs,
            encodeMs: Double(encodeNs) / 1e6, events: events,
            allocations: allocated &- min(allocations, allocated), cpuMs: cpuMs
        ))
    }

    func report(to standardError: FileHandle) {
        FrameProfiling.endLog(previousMode)
        log.report(to: standardError)
    }
}

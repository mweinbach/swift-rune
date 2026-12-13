#if os(macOS) || os(Linux) || os(Windows) || (canImport(UIKit) && !os(watchOS))
import Foundation
import Dispatch
#if canImport(QuartzCore)
import QuartzCore
#endif

/// Type-erased sampling for a window group containing different app state types.
internal protocol NativeTraceRuntime: AnyObject {
    var viewport: Vec2 { get }
    var pixelScale: Float { get }
    var surfaceMeter: SurfaceMeter? { get }
    var appStats: (() -> String)? { get }
    func enableNativeTrace() -> () -> Void
    func writeNativeTrace(_ writer: ToolingTraceWriter, tMs: Double, cpuMs: Double, timing: TraceFrameTiming)
}

extension Runtime: NativeTraceRuntime {
    func enableNativeTrace() -> () -> Void {
        let enabledChannels = traceChannels == nil
        let previousLinkPolicy = urlOpener.headless
        if enabledChannels { traceChannels = [:] }
        urlOpener.headless = true
        return { [weak self] in
            guard let self else { return }
            if enabledChannels && !isTracing { traceChannels = nil }
            urlOpener.headless = previousLinkPolicy
        }
    }
    func writeNativeTrace(_ writer: ToolingTraceWriter, tMs: Double, cpuMs: Double, timing: TraceFrameTiming) {
        writer.frameTimed(runtime: self, tMs: tMs, cpuMs: cpuMs, timing: timing)
    }
}

/// AppKit terminates directly from its delegate. Keep the trace on disk while the window
/// is alive and drain the last submitted drawables while the window is still visible.
internal final class NativeWindowTrace {
    private let path: String
    private let all: Bool
    private let limit: Int?
    private let file: TraceOutput
    private var writer: ToolingTraceWriter?
    private var meter: SurfaceMeter?
    private var summary: (() -> String)?
    private var restoreRuntime: (() -> Void)?
    private var start = 0.0
    private var frames = 0
    private var closed = false
    private var previousRequestedFrame = false

    let presents: DrawablePresentLog?
    var keepsDrawing: Bool { !closed && limit != nil }
    var reachedLimit: Bool { limit.map { frames >= $0 } ?? false }

    init?(args: ToolingArgs, recordsDrawables: Bool) throws {
        guard let path = args.tracePath else { return nil }
        self.path = path
        all = args.traceAll
        limit = args.frameCount
        presents = recordsDrawables ? DrawablePresentLog() : nil
        file = try TraceOutput(path: path)
    }

    func begin(_ runtime: any NativeTraceRuntime, now: Double, refreshHz: @autoclosure () -> Double) {
        guard writer == nil, !closed else { return }
        start = now
        let hz = refreshHz()
        let trace = ToolingTraceWriter.openClock(path: path, viewport: runtime.viewport, fps: hz > 0 ? hz : 60,
                                                scale: runtime.pixelScale, traceAll: all, clock: .wall)
        if let presents { trace.recordPresents(source: presents, startNs: UInt64((now * 1e9).rounded())) }
        trace.streamLines(to: file.write)
        meter = runtime.surfaceMeter
        summary = runtime.appStats
        restoreRuntime = runtime.enableNativeTrace()
        writer = trace
    }

    func submitted(_ runtime: any NativeTraceRuntime, at time: Double, started: Double,
                   target: Double?, sequence: UInt64?, continuous: Bool, hz: Double? = nil) {
        guard let writer, !closed, !reachedLimit else { return }
        // A user event can restart animation after a long idle. The previous frame's
        // request determines whether the gap leading into this submit is cadence.
        let timing = TraceFrameTiming(targetMs: target.map { ($0 - start) * 1000 },
                                      drawable: sequence, continuous: previousRequestedFrame || keepsDrawing,
                                      hz: hz)
        previousRequestedFrame = continuous
        runtime.writeNativeTrace(writer, tMs: (time - start) * 1000,
                                 cpuMs: (time - started) * 1000, timing: timing)
        frames += 1
    }

    #if canImport(UIKit) && !os(watchOS)
    /// Let Core Animation commit the final frame while an embedded app keeps servicing its run loop.
    @MainActor func finishAfterDisplay() async throws {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(150))
        while writer?.awaitingPresentations == true, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        try finish(waitForPresents: 0)
    }
    #endif

    func stopSampling() {
        restoreRuntime?()
        restoreRuntime = nil
    }

    func finish(waitForPresents: Double = 0.150) throws {
        guard !closed else { return }
        closed = true
        stopSampling()
        try writer?.finish(waitForPresents: waitForPresents)
        try file.finish()
        var report = ""
        if let stats = meter?.currentStats() { report += "rune: frames \(stats.summary())\n" }
        if let summary { report += "rune: app \(summary())\n" }
        meter = nil
        summary = nil
        if let summary = writer?.presentSummary { report += "\(summary.displayDescription)\n" }
        if !report.isEmpty { try? FileHandle.standardError.write(contentsOf: Data(report.utf8)) }
    }
}
#endif

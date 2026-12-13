import Foundation
import RuneMotion
import RuneRef

/// Milliseconds stay at full precision until the clip report is serialized.
struct HeadlessSettleSummary {
    private(set) var frames = 0
    private(set) var timeouts = 0
    private(set) var totalWaitMs = 0.0
    private(set) var maxWaitMs = 0.0

    mutating func record(_ outcome: HeadlessRunner.SettleOutcome) {
        frames += 1
        if outcome.timedOut { timeouts += 1 }
        totalWaitMs += outcome.waitMs
        maxWaitMs = max(maxWaitMs, outcome.waitMs)
    }

    var json: [String: Any]? {
        guard frames > 0 else { return nil }
        return [
            "frames": frames, "timeouts": timeouts,
            "totalWaitMs": (totalWaitMs * 1000).rounded() / 1000,
            "maxWaitMs": (maxWaitMs * 1000).rounded() / 1000,
        ]
    }

    var timeoutSummaryLine: String? {
        guard timeouts > 0 else { return nil }
        return String(format: "rune: --settle timed out on \(timeouts) of \(frames) frame(s) (total wait %.1f ms, max %.1f ms)",
                      locale: Locale(identifier: "en_US_POSIX"), totalWaitMs, maxWaitMs)
    }
}

/// Capture bounds and per-clip statistics shared by the single and pooled headless hosts.
struct HeadlessClip {
    private var idleSince: Int?
    private var movingFrames = 0
    private var settles = HeadlessSettleSummary()
    private(set) var cropLocked = false
    private(set) var crop: CapturePixelRect?
    private(set) var fixedSize: CapturePixelRect?
    private(set) var written = 0

    /// The first frame after --start defines the clip's layout. Subsequent
    /// frames keep this rectangle even when an element moves or disappears.
    mutating func lockCrop<State>(
        _ frame: Frame, runtime: Runtime<State>, args: ToolingArgs, hasSink: Bool,
        trace: ToolingTraceWriter? = nil
    ) throws {
        try lockCrop(width: frame.width, height: frame.height, runtime: runtime, args: args,
                     hasSink: hasSink, trace: trace)
    }

    mutating func lockCrop<State>(
        width: Int, height: Int, runtime: Runtime<State>, args: ToolingArgs, hasSink: Bool,
        trace: ToolingTraceWriter? = nil
    ) throws {
        guard !cropLocked else { return }
        crop = try HeadlessRunner.clipRect(runtime: runtime, args: args, width: width, height: height, hasSink: hasSink)
        trace?.crop(crop, scale: args.pixelScale)
        cropLocked = true
    }

    mutating func outputFrame(_ frame: Frame, fixed: Bool) -> Frame {
        let output = crop?.crop(frame) ?? frame
        if fixed, fixedSize == nil {
            fixedSize = CapturePixelRect(x: 0, y: 0, width: output.width, height: output.height)
        }
        written += 1
        return output
    }

    mutating func record(_ outcome: HeadlessRunner.SettleOutcome?, frame: Int, time: Double, standardError: FileHandle) {
        guard let outcome else { return }
        settles.record(outcome)
        if outcome.timedOut {
            let line = String(
                format: "rune: --settle timed out on frame \(frame) (t=%.3fs) after %.1f ms waiting for settle_ready (capture may be incomplete)\n",
                locale: Locale(identifier: "en_US_POSIX"), time, outcome.waitMs
            )
            standardError.write(Data(line.utf8))
        }
    }

    /// Allow the initial layout and onReady to enqueue work before counting idle frames.
    mutating func canStop(frame: Int, dt: Double, idle: Bool, scriptDone: Bool, tail: Double?) -> Bool {
        if !idle { movingFrames += 1 }
        guard frame > 0, idle, scriptDone else {
            idleSince = nil
            return false
        }
        let start = idleSince ?? frame
        idleSince = start
        guard let tail else { return false }
        return Double(frame - start) * dt + 1e-9 >= tail
    }

    func write(
        args: ToolingArgs, steps: [ScriptStep], frames: Int, size: Vec2, pixels: Frame, samples: [Double],
        standardError: FileHandle
    ) throws {
        if let line = settles.timeoutSummaryLine {
            standardError.write(Data((line + "\n").utf8))
        }
        guard let path = args.clipOut else { return }
        let cpu = samples.sorted()
        func percentile(_ p: Double) -> Double {
            cpu.isEmpty ? 0 : cpu[Int((Double(cpu.count - 1) * p).rounded())]
        }
        let marks: [[String: Any]] = steps.compactMap { step in
            guard case .mark(let name) = step.action else { return nil }
            return ["name": name, "timeSec": step.t, "frame": (step.t * args.fps).rounded()]
        }
        func value<T>(_ optional: T?) -> Any { optional as Any? ?? NSNull() }
        let width = pixels.width > 0 ? pixels.width : max(1, Int((size.x * args.pixelScale).rounded()))
        let height = pixels.height > 0 ? pixels.height : max(1, Int((size.y * args.pixelScale).rounded()))
        var metadata: [String: Any] = [
            "scene": value(args.sceneName), "story": value(args.playgroundName), "variant": value(args.playgroundVariant),
            "sizePt": [size.x, size.y], "scale": args.pixelScale,
            "pixelSize": [crop?.width ?? fixedSize?.width ?? width, crop?.height ?? fixedSize?.height ?? height],
            "cropPx": value(crop?.coordinates),
            "fps": args.fps, "videoFps": args.videoRate, "framesWritten": frames,
            "durationSec": Double(frames) / args.videoRate, "marks": marks, "idleAtFrame": value(idleSince),
            "animatingFrames": movingFrames, "cpuMsP50": percentile(0.5), "cpuMsP95": percentile(0.95),
        ]
        if let summary = settles.json { metadata["settle"] = summary }
        let file = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys, .prettyPrinted])
        try data.write(to: file, options: .runeOutput)
    }
}

extension Runtime {
    var headlessIdle: Bool {
        !isAnimating && !hasPendingCommit && !hasPendingActions && !hasPendingWindowFrame && !textIdleOwed
            && !hasPendingFrameCaptures && !hasCaptureAnswers && nextWakeDeadline(after: currentTime) == nil
    }
}

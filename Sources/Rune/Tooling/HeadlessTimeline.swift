import Foundation
import RuneMotion

/// A single resolved clock for snapshots, window pools, and desktop compositions.
/// Mark offsets resolve after the entire script has loaded, before any state initializer runs.
struct HeadlessTimeline {
    let fps: Double
    let dt: Double
    let marks: [String: Double]
    let startFrame: Int
    let atTime: Double?
    let snapFrame: Int
    let treeFrames: [(frame: Int, index: Int)]
    let lastFrame: Int
    /// Nil means that no output range was requested. An explicit zero range
    /// still takes precedence over an implicit video or directory duration.
    let outputCount: Int?
    var frames: Int { outputCount ?? 0 }

    /// Only t=0 input needs to hit an existing tree. An unconditional warm-up
    /// would run a poll and a layout-feedback pass before every frame-zero snap.
    static func requiresInitialLayout(_ steps: [ScriptStep]) -> Bool {
        guard let first = steps.first(where: { step in
            switch step.action { case .mark, .selectWindow: false; default: true }
        }) else { return false }
        return first.t <= 1e-9
    }

    /// Extra layout passes are confined to requested captures. Warming up a
    /// script or skipping a frame in a sampled strip must not run readiness.
    func shouldSettle(
        frame k: Int, args: ToolingArgs, hasSink: Bool, extraTree: Bool? = nil
    ) -> Bool {
        guard args.settle else { return false }
        if k == snapFrame && (args.snapPath != nil || args.treePath != nil) { return true }
        if extraTree ?? treeFrames.contains(where: { $0.frame == k }) { return true }
        guard k >= startFrame, k - startFrame < frames else { return false }
        if args.videoPath != nil || hasSink { return true }
        if args.outDir != nil || args.framesDir != nil || args.stripPath != nil {
            return (k - startFrame).isMultiple(of: max(1, args.stripEvery ?? 1))
        }
        return args.frameCount != nil
    }

    /// Direct Swift runners have historically returned a sorted, unique
    /// list with their typed errors. The command line reports marks in
    /// replay order, including repeated cues.
    static func forRunner(_ args: ToolingArgs, steps: [ScriptStep]) throws -> Self {
        do {
            return try Self(args, steps: steps)
        } catch ToolingError.unknownMark(let name, let known) where StartupScope.current == nil {
            throw ToolingError.unknownMark(name: name, known: Set(known).sorted())
        } catch ToolingError.invalidMarkTime(let spec, let known) where StartupScope.current == nil {
            throw ToolingError.invalidMarkTime(spec: spec, known: Set(known).sorted())
        }
    }

    init(_ args: ToolingArgs, steps: [ScriptStep]) throws {
        // Keep the public Swift dictionary and use exact UTF-8 for script keys.
        // Two separately named cues can be canonically equivalent in Swift.
        var marks: [String: Double] = [:]
        var exact: [TextUTF8Key: Double] = [:]
        var known: [String] = []
        for step in steps {
            if case .mark(let name) = step.action {
                known.append(name)
                if marks[name] == nil { marks[name] = step.t }
                let key = TextUTF8Key(name)
                if exact[key] == nil { exact[key] = step.t }
            }
        }
        self.marks = marks
        let fps = args.fps
        let dt = 1 / fps
        guard fps.isFinite, fps > 0, dt.isFinite else {
            throw ToolingError.invalidArgument("Invalid capture frame rate")
        }
        self.fps = fps
        self.dt = dt
        func index(_ seconds: Double, rounding: FloatingPointRoundingRule = .toNearestOrAwayFromZero) throws -> Int {
            guard seconds >= 0, let frame = Int(exactly: (seconds * fps).rounded(rounding)),
                  frame >= 0, frame < Int.max else {
                throw ToolingError.invalidArgument("Capture time exceeds the frame counter")
            }
            return frame
        }
        func lookup(_ name: String) -> Double? { exact[TextUTF8Key(name)] }
        let start = try args.resolvedStartTime(known: known, lookup: lookup)
        let startFrame = try index(start)
        self.startFrame = startFrame
        let at: Double?
        if let expr = args.atMarkExpr {
            at = try ToolingArgs.resolveMarkTime(expr, known: known, lookup: lookup)
        } else if let mark = args.atMark {
            guard let base = lookup(mark.name) else {
                throw ToolingError.unknownMark(name: mark.name, known: known)
            }
            at = max(0, base + mark.offset)
        } else {
            at = args.atTime
        }
        self.atTime = at
        let treeTimes: [Double] = try args.treeAt.map { spec in
            switch spec {
            case .seconds(let seconds): seconds
            case .mark(let expr): try ToolingArgs.resolveMarkTime(expr, known: known, lookup: lookup)
            }
        }
        treeFrames = try treeTimes.enumerated().map { (try index($0.element), $0.offset) }
        let lastTree = treeFrames.map(\.frame).max() ?? 0
        let atFrame = try at.map { try index($0) }
        let required = max(startFrame, atFrame ?? 0, lastTree)
        let cap: Int?
        if let maxDuration = args.maxDuration {
            let limit = try index(maxDuration, rounding: .down)
            guard start <= maxDuration else {
                throw ToolingError.invalidArgument("--max-duration is earlier than --start")
            }
            if let at, at > maxDuration { throw ToolingError.invalidArgument("--max-duration is earlier than --at") }
            if treeTimes.contains(where: { $0 > maxDuration }) {
                throw ToolingError.invalidArgument("--max-duration is earlier than --tree-at")
            }
            if required > limit {
                throw ToolingError.invalidArgument("--max-duration excludes a requested capture frame at this --fps")
            }
            cap = limit
        } else if args.untilIdle != nil {
            cap = max(required, try index(30, rounding: .down))
        } else {
            cap = nil
        }
        let scriptEnd = steps.last?.t ?? 0
        let requested: Int?
        if let n = args.frameCount {
            requested = max(0, n)
        } else if let duration = args.durationOverride {
            requested = max(1, try index(duration))
        } else if let cap, !args.durationAuto || args.untilIdle != nil {
            requested = cap - startFrame + 1
        } else if args.durationAuto || args.outDir != nil || args.framesDir != nil || args.videoPath != nil
                    || args.stripPath != nil || args.clipOut != nil {
            requested = max(0, try index(marks["end"] ?? (scriptEnd + 1)) - startFrame) + 1
        } else {
            requested = nil
        }
        let outputCount = requested.map { count in cap.map { min(count, $0 - startFrame + 1) } ?? count }
        let frames = outputCount ?? 0
        guard frames <= Int.max - startFrame else {
            throw ToolingError.invalidArgument("Capture range is too large")
        }
        if args.videoPath != nil, frames == 0 {
            throw ToolingError.invalidArgument("--video needs at least one frame in the capture range")
        }
        self.outputCount = outputCount
        let lastOutput = startFrame + max(1, frames) - 1
        let snap: Int
        if let atFrame { snap = atFrame }
        else if frames > 0 { snap = lastOutput }
        else { snap = try index(steps.isEmpty ? 0 : scriptEnd + 1) }
        lastFrame = min(max(lastOutput, snap, lastTree), cap ?? Int.max)
        snapFrame = min(snap, lastFrame)
        guard (Double(lastFrame) * dt).isFinite else {
            throw ToolingError.invalidArgument("Capture range is too large")
        }
    }

    func report(_ args: ToolingArgs, steps: [ScriptStep], scale: Float, size: Vec2) -> HeadlessRun {
        let report = HeadlessRun(
            scriptPath: args.scriptArg,
            events: HeadlessRunner.headlessEvents(from: steps),
            scale: scale,
            fps: Float(fps),
            size: size,
            start: Double(startFrame) * dt,
            frames: frames,
            end: Double(lastFrame) * dt,
            desktopPath: args.desktopPath
        )
        report.exactFPS = fps
        return report
    }
}

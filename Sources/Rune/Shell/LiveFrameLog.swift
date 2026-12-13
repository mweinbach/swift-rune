import Foundation

/// Per-thread native redraw diagnostics for RUNE_FRAME_LOG. Headless runners
/// own their file separately and never open a native sink.
enum LiveFrameLog {
    typealias Row = [String: Any]

    private static let slot = "rune.frameProfile.native"
    private static let path = ProcessInfo.processInfo.environment["RUNE_FRAME_LOG"]

    /// All native render threads append to one stream. A new window must not
    /// truncate the log of a previously opened window in this process.
    private static let output = path.flatMap(Sink.init)

    final class Sink: @unchecked Sendable {
        #if !os(WASI)
        private let lock = NSLock()
        private let file: FileHandle

        init?(_ path: String) {
            if !FileManager.default.fileExists(atPath: path) {
                guard FileManager.default.createFile(atPath: path, contents: nil) else { return nil }
            }
            do {
                file = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
                try file.truncate(atOffset: 0)
            } catch { return nil }
        }

        deinit { try? file.close() }

        func write(_ row: Row) {
            guard var data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]) else { return }
            data.append(0x0a)
            lock.lock()
            defer { lock.unlock() }
            try? file.write(contentsOf: data)
        }
        #else
        init?(_ path: String) { return nil }
        func write(_ row: Row) {}
        #endif
    }

    struct Stamp {
        let wall: UInt64
        let cpu: ThreadCpuMark?

        static func now() -> Stamp {
            Stamp(wall: RuneExecutionContext.uptimeNanoseconds, cpu: threadCpuMark())
        }

        func wallDelta(to end: Stamp) -> UInt64 { end.wall - min(wall, end.wall) }

        func rawDelta(to end: Stamp) -> UInt64? {
            guard let cpu, let later = end.cpu else { return nil }
            return cpu.rawDelta(to: later)
        }

        func cpuDelta(to end: Stamp) -> UInt64? {
            rawDelta(to: end).flatMap(ThreadCpuMark.rawCPUTime).map(LiveFrameLog.unsigned)
        }
    }

    private static func unsigned(_ value: Double) -> UInt64 {
        guard value > 0 else { return 0 }
        return value < Double(UInt64.max) ? UInt64(value) : .max
    }

    static var current: Collector? {
        guard FrameProfiling.isEnabled else { return nil }
        if let collector = RuneExecutionContext.locals[slot] as? Collector { return collector }
        guard path != nil else { return nil }
        let collector = Collector()
        RuneExecutionContext.locals[slot] = collector
        return collector
    }

    /// Scoped also for nested host draws. No file is opened for an in-memory capture.
    static func captureFrames<T>(_ body: () throws -> T) rethrows -> (T, [Row]) {
        try FrameProfiling.withRecording {
            let old = RuneExecutionContext.locals[slot]
            let collector = Collector()
            var rows: [Row] = []
            collector.capture = { rows.append($0) }
            RuneExecutionContext.locals[slot] = collector
            defer { RuneExecutionContext.locals[slot] = old }
            let result = try body()
            return (result, rows)
        }
    }

    private struct Events {
        var inputs: UInt64 = 0, input: UInt64 = 0
        var wakes: UInt64 = 0, wake: UInt64 = 0
        var asked: [String] = []
        var wakers: [(String, UInt64)] = []
        var pacing = SIMD4<UInt32>.zero
        var missed = SIMD4<UInt32>.zero
        var pressure = SIMD3<UInt32>.zero

        func attach(to row: inout Row) {
            row["inputs"] = inputs
            row["input"] = input
            row["wakes"] = wakes
            row["wake"] = wake
            row["asked"] = asked
            row["wakers"] = wakers.map { "\($0.0) \($0.1)ms" }
            if pacing != .zero {
                row["pacing_skip"] = [
                    "stale": pacing.x, "submit_gap": pacing.y, "target_gap": pacing.z, "drain": pacing.w,
                ]
            }
            if missed != .zero || pressure != .zero {
                row["missed"] = [
                    "occluded": missed.x, "timeout": missed.y, "outdated": missed.z,
                    "unconfigured": missed.w, "reconfigured": pressure.x,
                    "slot_busy": pressure.y, "next_drawable_nil": pressure.z,
                ]
            }
        }
    }

    final class Collector {
        private var events = Events()
        private(set) weak var frame: Frame?

        func activate(_ next: Frame) {
            guard frame !== next else { return }
            next.outer = frame
            frame = next
        }

        func deactivate(_ current: Frame) {
            guard frame === current else { return }
            frame = current.outer
            current.outer = nil
        }
        fileprivate var capture: ((Row) -> Void)?

        func input(start: UInt64, end: UInt64 = RuneExecutionContext.uptimeNanoseconds) {
            events.inputs &+= 1
            events.input &+= end - min(start, end)
        }

        func wake(start: UInt64, end: UInt64 = RuneExecutionContext.uptimeNanoseconds) {
            events.wakes &+= 1
            events.wake &+= end - min(start, end)
        }

        func asked(file: StaticString = #fileID, line: UInt = #line) {
            let site = "\(file):\(line)"
            if !events.asked.contains(site) { events.asked.append(site) }
        }

        func waker(wait: Double, file: StaticString = #fileID, line: UInt = #line) {
            let site = "\(file):\(line)"
            let ms = unsigned(wait * 1e3)
            if let index = events.wakers.firstIndex(where: { $0.0 == site }) {
                events.wakers[index].1 = min(ms, events.wakers[index].1)
            } else { events.wakers.append((site, ms)) }
        }

        func pacingSkip(_ reason: PacingSkip) {
            switch reason {
            case .stale: events.pacing.x &+= 1
            case .submitGap: events.pacing.y &+= 1
            case .targetGap: events.pacing.z &+= 1
            case .drain: events.pacing.w &+= 1
            }
        }

        func missed(_ reason: SurfaceMissed) {
            switch reason {
            case .occluded: events.missed.x &+= 1
            case .timeout: events.missed.y &+= 1
            case .outdated: events.missed.z &+= 1
            case .unconfigured: events.missed.w &+= 1
            }
        }

        func reconfigured() { events.pressure.x &+= 1 }
        func slotBusy() { events.pressure.y &+= 1 }
        func nextDrawableNil() { events.pressure.z &+= 1 }

        func begin<State>(_ runtime: Runtime<State>) -> Frame? {
            guard capture != nil || output != nil else { return nil }
            _ = takeFramePhases()
            let sample = Frame(log: self, shaped: runtime.textSystem.shapedCallCount)
            activate(sample)
            return sample
        }

        func emit(_ row: Row) {
            var row = row
            events.attach(to: &row)
            events = Events()
            if let capture { capture(row) } else { output?.write(row) }
        }
    }

    /// Retain raw CPU samples until the final boundary. On Windows, the
    /// cycles-to-time calibration can become available partway through a draw.
    final class Frame {
        let log: Collector
        let entry: Stamp
        let shaped: UInt64
        private var previous: Stamp
        private var stack: [FrameStage] = []
        private var elapsed: [FrameStage: UInt64] = [:]
        private var cycles: [FrameStage: UInt64] = [:]
        private var missing = Set<FrameStage>()
        private var between = FrameStage.redraw
        var looped: Int?
        var loopWhy: String?
        private var changed: [UInt32]?
        fileprivate weak var outer: Frame?

        func noteChange(_ bounds: SIMD4<UInt32>?) {
            changed = bounds.map { [$0.x, $0.y, $0.z, $0.w] }
        }

        init(log: Collector, shaped: UInt64, entry: Stamp = .now()) {
            self.log = log
            self.entry = entry
            self.previous = entry
            self.shaped = shaped
        }

        // Stages may nest (an upload inside encode), and some hosts acquire a
        // drawable *after* building. Charge each interval to just one stage.
        private func charge(until end: Stamp) {
            let stage = stack.last ?? between
            elapsed[stage, default: 0] &+= previous.wallDelta(to: end)
            if let raw = previous.rawDelta(to: end) { cycles[stage, default: 0] &+= raw }
            else { missing.insert(stage) }
            previous = end
        }

        func event(_ event: FrameStageEvent) {
            switch event.stage {
            case .acquire, .runtime, .upload, .encode, .submit, .present:
                record(event.stage, event.boundary, at: .now())
            default: break
            }
        }

        func record(_ stage: FrameStage, _ edge: StageBoundary, at stamp: Stamp) {
            charge(until: stamp)
            switch edge {
            case .begin: stack.append(stage)
            case .end:
                if let i = stack.lastIndex(of: stage) { stack.remove(at: i) }
                if stack.isEmpty { between = stage }
            }
        }

        private func stageCPU(_ stage: FrameStage) -> UInt64? {
            guard !missing.contains(stage), entry.cpu != nil else { return nil }
            return ThreadCpuMark.rawCPUTime(cycles[stage] ?? 0).map(LiveFrameLog.unsigned)
        }

        func timings(at end: Stamp, phases: [Double]) -> Row {
            charge(until: end)
            var row: Row = [
                "t": entry.wall, "total": entry.wallDelta(to: end), "cpu": entry.cpuDelta(to: end) as Any? ?? NSNull(),
            ]
            for (name, stage) in [("prebuild", FrameStage.redraw), ("acquire", .acquire), ("build", .runtime),
                                  ("upload", .upload), ("encode", .encode), ("submit", .submit), ("present", .present)] {
                row[name] = elapsed[stage] ?? 0
                if stage != .redraw && stage != .upload {
                    row[name + "_cpu"] = stageCPU(stage) as Any? ?? NSNull()
                }
            }
            for (i, phase) in ["view", "commit", "layout", "text", "paint", "apply"].enumerated() {
                row[phase] = i < phases.count ? unsigned(phases[i] * 1e6) : 0
            }
            return row
        }

        func finish<State>(_ rt: Runtime<State>, moving: Bool) {
            let end = Stamp.now()
            var row = timings(at: end, phases: takeFramePhases())
            row["nodes"] = rt.flatNodes.count
            let now = rt.textSystem.shapedCallCount
            row["shaped"] = now - min(now, shaped)
            row["instances"] = rt.lastPaintInstanceCount
            row["animating"] = rt.isAnimating
            row["why"] = CommitWhy.names(rt.commitWhy)
            rt.commitWhy = 0
            let poll = rt.polledAt()
            let pollDue = rt.pollWakeDeadline().map { $0 - poll }.flatMap { $0.isFinite ? $0 : nil }
            let loopDue = rt.motionWakeDeadline().map { $0 - poll }.flatMap { $0.isFinite ? $0 : nil }
            row["poll_due"] = pollDue as Any? ?? NSNull()
            row["loop_due"] = loopDue as Any? ?? NSNull()
            var loops: [String] = []
            if loopDue != nil, !rt.loopRuntime.tracks.isEmpty {
                let visible = rt.paintCommands.map { Set($0.visibleLoops) }
                for node in rt.flatNodes where rt.loopRuntime.tracks[node.nodeId] != nil {
                    if visible?.contains(node.nodeId) ?? (rt.kitHooks.unseenPresence.frameById[node.nodeId]?.inView == true) {
                        loops.append(node.path)
                    }
                }
            }
            row["loops"] = loops
            let due = rt.logicalWakeDeadline().map { $0 <= rt.currentTime + Runtime<State>.timerFrameInterval } ?? false
            let commit = rt.hasPendingCommit
            let causes: [(String, Bool)] = [
                ("motion", rt.isAnimating), ("frame_move", moving), ("commit", commit),
                ("relayout_or_queue", !commit && (rt.isStale || rt.hasPendingActions)),
                ("input", rt.hasPendingInput), ("live", rt.livePending),
                ("window_frame", rt.hasPendingWindowFrame), ("timer", due),
            ]
            row["next"] = causes.compactMap { $0.1 ? $0.0 : nil }
            row["damage"] = NSNull()
            row["whole"] = NSNull()
            switch rt.lastPresentedDamage.kind {
            case .none: break
            case .whole(let cause): row["whole"] = cause
            case .rects:
                let scale = rt.pixelScale
                row["damage"] = rt.lastPresentedDamage.rects.map { rect -> [Int32] in
                    [rect.x, rect.y, rect.x + rect.z, rect.y + rect.w].map { value in
                        let px = value * scale
                        return px.isFinite ? Int32(clamping: Int64(max(-2147483648, min(2147483648, px.rounded())))) : 0
                    }
                }
            }
            row["change"] = changed as Any? ?? NSNull()
            row["looped"] = looped as Any? ?? NSNull()
            row["loop_why"] = loopWhy as Any? ?? NSNull()
            if let check = rt.loopCheck?.difference {
                row["loop_check"] = [Double(check.count), check.worst.isFinite ? Double(check.worst) : -1]
            } else { row["loop_check"] = NSNull() }
            log.emit(row)
        }
    }
}

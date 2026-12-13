// crates/rune/src/tooling/trace.rs and frame/present_time.rs
import Foundation
import RuneMotion
import RuneRef

public enum TraceClockMode: String, Sendable {
    case virtual
    case wall
}

/// Source reporting drawable presentation timestamps for trace timing (`frame::present_time::Source`).
public protocol TracePresentSource: AnyObject, Sendable {
    func take() -> [(seq: UInt64, atNs: UInt64?)]
}

/// Per-frame display target and drawable correlation metadata (`tooling::trace::FrameTiming`).
public struct TraceFrameTiming: Sendable, Equatable {
    public var targetMs: Double?
    public var drawable: UInt64?
    public var continuous: Bool
    /// The display's current refresh rate, when known.
    public var hz: Double?

    public init(targetMs: Double? = nil, drawable: UInt64? = nil, continuous: Bool = false, hz: Double? = nil) {
        self.targetMs = targetMs
        self.drawable = drawable
        self.continuous = continuous
        self.hz = hz
    }
}

/// Nearest-rank percentiles over a sample (`frame::present_time::Spread`).
public struct TracePresentSpread: Sendable, Equatable {
    public var p50: Double
    public var p95: Double
    public var max: Double

    public static func of(_ values: [Double]) -> TracePresentSpread? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        func rank(_ p: Double) -> Double {
            let idx = Swift.max(1, Swift.min(sorted.count, Int((p * Double(sorted.count)).rounded(.up)))) - 1
            return sorted[idx]
        }
        return TracePresentSpread(p50: rank(0.5), p95: rank(0.95), max: sorted[sorted.count - 1])
    }
}

/// Summary of drawable present cadence in a wall-clock trace (`frame::present_time::Summary`).
public struct TracePresentSummary: Sendable, Equatable {
    public static let bunchedMs: Double = 2.0

    public var hz: Double
    public var frames: Int
    public var presented: Int
    public var skipped: Int
    public var interval: TracePresentSpread?
    public var bunched: Int
    public var missed: Int
    public var lag: TracePresentSpread?

    public static func ofTrace(_ text: String) -> TracePresentSummary? {
        var samples: TracePresentSamples?
        for rawLine in text.split(whereSeparator: \.isNewline) {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(rawLine.utf8)) as? [String: Any] else { continue }
            if samples == nil {
                samples = TracePresentSamples(hz: (obj["hz"] as? NSNumber)?.doubleValue ?? 60)
            } else if obj["t"] != nil {
                if let rate = (obj["hz"] as? NSNumber)?.doubleValue, rate.isFinite, rate > 0 {
                    samples?.updateHz(rate)
                }
                let at = (obj["present_ms"] as? NSNumber)?.doubleValue
                samples?.append(at: at, skipped: obj["present_ms"] != nil && at == nil,
                                interval: (obj["present_dt_ms"] as? NSNumber)?.doubleValue,
                                target: (obj["target_ms"] as? NSNumber)?.doubleValue)
            }
        }
        return samples?.summary()
    }

    internal var displayDescription: String {
        func spread(_ sample: TracePresentSpread?) -> String {
            guard let sample else { return "none" }
            return String(format: "p50 %.2f p95 %.2f max %.2f ms", sample.p50, sample.p95, sample.max)
        }
        return String(format: "present: %d frames, %d presented, %d skipped at %.0f Hz; interval %@; %d bunched (<2 ms), %d missed (>%.2f ms); lag %@",
                      frames, presented, skipped, hz, spread(interval), bunched, missed, 1500 / hz, spread(lag))
    }
}

private struct TracePresentSamples {
    var hz: Double
    private var frames = 0
    private var presented = 0
    private var skipped = 0
    private var intervals: [Double] = []
    private var lags: [Double] = []

    init(hz: Double) { self.hz = hz > 0 && hz.isFinite ? hz : 60 }

    mutating func updateHz(_ rate: Double) {
        if rate.isFinite && rate > 0 {
            self.hz = rate
        }
    }

    mutating func append(at: Double?, skipped: Bool, interval: Double?, target: Double?) {
        frames += 1
        if skipped { self.skipped += 1 }
        guard let at else { return }
        presented += 1
        if let interval { intervals.append(interval) }
        if let target { lags.append(at - target) }
    }

    func summary() -> TracePresentSummary? {
        guard presented + skipped > 0 else { return nil }
        return TracePresentSummary(
            hz: hz, frames: frames, presented: presented, skipped: skipped, interval: TracePresentSpread.of(intervals),
            bunched: intervals.count { $0 < TracePresentSummary.bunchedMs },
            missed: intervals.count { $0 > 1500 / hz }, lag: TracePresentSpread.of(lags)
        )
    }
}

internal final class TracePresentsQueue {
    private static let waitFrames: UInt32 = 32

    private enum Present {
        case noDrawable
        case waiting(seq: UInt64)
        case landed(seq: UInt64, at: Double)
        case skipped(seq: UInt64)

        var seq: UInt64? {
            switch self {
            case .noDrawable: return nil
            case .waiting(let seq), .landed(let seq, _), .skipped(let seq): return seq
            }
        }
    }

    private struct Pending {
        var lineWithoutBrace: String
        var present: Present
        var continuous: Bool
        var targetMs: Double?
        var age: UInt32
    }

    private enum Cadence {
        case broken
        case after(Double)
    }

    private let source: any TracePresentSource
    private let startNs: UInt64
    private var pending: [Pending] = []
    private var cadence: Cadence = .broken

    private var samples: TracePresentSamples
    var summary: TracePresentSummary? { samples.summary() }

    init(source: any TracePresentSource, startNs: UInt64, hz: Double) {
        samples = TracePresentSamples(hz: hz)
        self.source = source
        self.startNs = startNs
    }

    func updateHz(_ rate: Double) {
        samples.updateHz(rate)
    }

    private static func r3(_ v: Double) -> Double {
        (v * 1000.0).rounded() / 1000.0
    }

    private static func msSince(startNs: UInt64, atNs: UInt64) -> Double {
        let diff = Int64(bitPattern: atNs) &- Int64(bitPattern: startNs)
        return r3(Double(diff) / 1_000_000.0)
    }

    func push(lineWithoutBrace: String, seq: UInt64?, continuous: Bool, targetMs: Double?, into out: inout [String]) {
        for i in pending.indices {
            pending[i].age &+= 1
        }
        let present: Present = seq.map { .waiting(seq: $0) } ?? .noDrawable
        pending.append(Pending(lineWithoutBrace: lineWithoutBrace, present: present, continuous: continuous, targetMs: targetMs, age: 0))
        poll()
        writeReady(into: &out, all: false)
    }

    func flush(into out: inout [String]) {
        poll()
        writeReady(into: &out, all: true)
    }

    func hasOutstandingPresents() -> Bool {
        poll()
        return pending.contains { if case .waiting = $0.present { true } else { false } }
    }

    private func poll() {
        for (seq, atNs) in source.take() {
            guard let idx = pending.firstIndex(where: { $0.present.seq == seq }) else { continue }
            if let atNs {
                pending[idx].present = .landed(seq: seq, at: Self.msSince(startNs: startNs, atNs: atNs))
            } else {
                pending[idx].present = .skipped(seq: seq)
            }
        }
    }

    private func writeReady(into out: inout [String], all: Bool) {
        while let first = pending.first {
            let ready: Bool
            if all || first.age >= Self.waitFrames {
                ready = true
            } else if case .waiting = first.present {
                ready = false
            } else {
                ready = true
            }
            guard ready else { break }
            let item = pending.removeFirst()
            out.append(finishLine(item))
        }
    }

    private func finishLine(_ item: Pending) -> String {
        var line = item.lineWithoutBrace
        let last: Double?
        if case .after(let prev) = cadence, item.continuous {
            last = prev
        } else {
            last = nil
        }
        switch item.present {
        case .landed(_, let at):
            cadence = .after(at)
            samples.append(at: at, skipped: false, interval: last.map { Self.r3(at - $0) }, target: item.targetMs)
            line.append(",\"present_ms\":\(at)")
            if let last {
                line.append(",\"present_dt_ms\":\(Self.r3(at - last))")
            }
        case .skipped:
            cadence = .broken
            samples.append(at: nil, skipped: true, interval: nil, target: nil)
            line.append(",\"present_ms\":null")
        case .noDrawable, .waiting:
            cadence = .broken
            samples.append(at: nil, skipped: false, interval: nil, target: nil)
        }
        line.append("}")
        return line
    }
}

internal final class ToolingTraceWriter {
    private let hz: Double
    private var lastHz: Double
    var presentSummary: TracePresentSummary? { presents?.summary }
    private let path: String
    private let traceAll: Bool
    private var lines: [String] = []
    private var nextId: UInt32 = 1
    private var ids: [String: UInt32] = [:]
    private var nodeIdToPath: [NodeId: String] = [:]
    private var closed = false
    var trackedCounts: (states: Int, paths: Int, descriptions: Int, nodes: Int) {
        (states.count, ids.count, described.count, nodeIdToPath.count)
    }
    private var described: [UInt32: (String, String, String, String)] = [:]
    private var states: [UInt32: [Int]] = [:]
    private var scrolled: [UInt32: [Int]] = [:]
    private var effects: [UInt32: [String]] = [:]
    private var goals: [UInt32: [Int64]] = [:]
    private var channels = TraceChannels()
    private var presents: TracePresentsQueue?
    private var receiveLines: (([String]) -> Void)?
    #if !os(WASI) && canImport(Dispatch)
    private var backgroundWriter: TraceOutput?
    #endif

    convenience init(path: String, viewport: Vec2, fps: Double, scale: Float, traceAll: Bool) {
        self.init(path: path, viewport: viewport, fps: fps, scale: scale, traceAll: traceAll, clock: .virtual)
    }

    static func openClock(
        path: String,
        viewport: Vec2,
        fps: Double,
        scale: Float,
        traceAll: Bool = false,
        clock: TraceClockMode = .wall
    ) -> ToolingTraceWriter {
        ToolingTraceWriter(path: path, viewport: viewport, fps: fps, scale: scale, traceAll: traceAll, clock: clock)
    }

    init(path: String, viewport: Vec2, fps: Double, scale: Float, traceAll: Bool, clock: TraceClockMode) {
        self.hz = fps
        self.lastHz = Self.r2Double(fps)
        self.path = path
        self.traceAll = traceAll
        var header: [String: Any] = [
            "type": "header",
            "launch": "rune",
            "width": viewport.x,
            "height": viewport.y,
            "hz": fps,
            "scale": scale,
            "platform": "rune",
            "units": "pt",
            "clock": clock.rawValue,
        ]
        if clock != .virtual {
            header["timestamp"] = "cpu-submit"
        }
        if let json = Self.encodeJSONLine(header) {
            lines.append(json)
        }
    }

    func crop(_ rect: CapturePixelRect?, scale: Float) {
        guard let rect, let first = lines.first, scale > 0,
              var header = try? JSONSerialization.jsonObject(with: Data(first.utf8)) as? [String: Any],
              header["type"] as? String == "header" else { return }
        header["cropPx"] = rect.coordinates
        header["cropOriginPt"] = [Double(rect.x) / Double(scale), Double(rect.y) / Double(scale)]
        if let line = Self.encodeJSONLine(header) { lines[0] = line }
    }

    func enableBackgroundWriter() throws {
        #if !os(WASI) && canImport(Dispatch)
        guard backgroundWriter == nil else { return }
        // Keep the header editable until the first frame resolves its crop.
        backgroundWriter = try TraceOutput(path: path)
        #endif
    }

    func recordPresents(source: any TracePresentSource, startNs: UInt64) {
        presents = TracePresentsQueue(source: source, startNs: startNs, hz: hz)
    }

    /// A live window can run indefinitely. Deliver ready JSONL in submission order,
    /// including the header, while the trace is open.
    func streamLines(to receiver: @escaping ([String]) -> Void) {
        receiveLines = receiver
        sendReadyLines()
    }

    private func sendReadyLines() {
        guard !lines.isEmpty else { return }
        if let receiveLines {
            receiveLines(lines)
            lines.removeAll(keepingCapacity: false)
            return
        }
        #if !os(WASI) && canImport(Dispatch)
        if let backgroundWriter {
            backgroundWriter.write(lines)
            lines.removeAll(keepingCapacity: false)
        }
        #endif
    }

    func recordFrame<State>(runtime: Runtime<State>, tMs: Double, cpuMs: Double) {
        frameTimed(runtime: runtime, tMs: tMs, cpuMs: cpuMs, timing: TraceFrameTiming())
    }

    func frameTimed<State>(runtime: Runtime<State>, tMs: Double, cpuMs: Double, timing: TraceFrameTiming = TraceFrameTiming()) {
        defer { sendReadyLines() }
        let els = runtime.elements()
        func isTraced(_ e: ElementInfo) -> Bool {
            (traceAll || e.key != nil || e.traceName != nil) && !e.virtualExtent
        }
        func idFor(_ path: String) -> UInt32 {
            if let existing = ids[path] { return existing }
            let id = nextId
            nextId += 1
            ids[path] = id
            return id
        }

        let cuts = runtime.traceCutIntents()
        // Swift starts with a settled scene. The implicit first mount has
        // no previous pose to cut from. Keep explicit settle requests and
        // authored step/cut bits visible independently of that policy.
        let initialMount = runtime.commitCount == 1 && runtime.traceLandings?.commit == TxCommit.animate.rawValue
        let settled = runtime.settled && !initialMount
        let reduced = runtime.reducedMotion
        let blank = runtime.blankLeaves()
        var metas: [[String: Any]] = []
        var changed: [[Any]] = []
        var scrolledRows: [[Any]] = []
        var seen = Set<UInt32>()

        for e in els where isTraced(e) {
            let id = idFor(e.path)
            let name = e.traceName ?? e.path
            let cls = e.traceNamespace?.className ?? "rune"
            let host = e.traceNamespace?.host ?? "rune"
            seen.insert(id)
            if described[id] == nil
                || described[id]?.0 != name
                || described[id]?.1 != cls
                || described[id]?.2 != host
                || described[id]?.3 != e.roleName {
                described[id] = (name, cls, host, e.roleName)
                var meta: [String: Any] = [
                    "id": id,
                    "cls": cls,
                    "nm": name,
                    "host": host,
                    "role": e.roleName,
                ]
                if let pIdx = e.parentIndex, els.indices.contains(pIdx), isTraced(els[pIdx]) {
                    meta["pv"] = idFor(els[pIdx].path)
                }
                metas.append(meta)
            }

            let effNames = ["\(name).scale", "\(name).blur"]
            channels.sample(name: effNames[0], kind: .position, value: e.scale)
            channels.owner(name: effNames[0], owner: id, unit: "ratio")
            channels.sample(name: effNames[1], kind: .position, value: e.blur)
            channels.owner(name: effNames[1], owner: id, unit: "pt")
            if let prevEff = effects.updateValue(effNames, forKey: id) {
                for oldName in prevEff where !effNames.contains(oldName) {
                    channels.remove(name: oldName)
                }
            }

            let r = e.rect.count == 4 ? e.rect : [Float](repeating: 0, count: 4)
            let v = e.visible.count == 4 ? e.visible : r
            let clipped = zip(r, v).contains { abs($0 - $1) > 0.5 }
            var intent = e.liveIntent | (cuts[e.path] ?? 0)
            if settled {
                intent |= TraceLandings.geometry | TraceIntent.transition | TraceIntent.reveal
            }
            if reduced { intent |= TraceLandings.geometry }
            if e.revealing { intent |= TraceIntent.reveal }
            if e.inGrowingRow { intent |= TraceIntent.size | TraceIntent.reveal }
            var mask = intent << 8
            if e.moving || e.inGrowingRow { mask |= TraceFlags.animated }
            if e.scrolling { mask |= TraceFlags.scrolling }
            if clipped { mask |= TraceFlags.clipped }
            if blank.contains(e.path) { mask |= TraceFlags.blank }
            if e.loopPhase != nil { mask |= TraceFlags.looping }
            if e.flying { mask |= TraceFlags.flying }
            let flags = Int(mask)
            let q = [
                Int((Double(r[0]) * 100.0).rounded()),
                Int((Double(r[1]) * 100.0).rounded()),
                Int((Double(r[2]) * 100.0).rounded()),
                Int((Double(r[3]) * 100.0).rounded()),
                Int((Double(e.opacity) * 1000.0).rounded()),
                Int((Double(e.radius) * 100.0).rounded()),
                flags,
                Int((Double(v[0]) * 100.0).rounded()),
                Int((Double(v[1]) * 100.0).rounded()),
                Int((Double(v[2]) * 100.0).rounded()),
                Int((Double(v[3]) * 100.0).rounded()),
            ]
            if states[id] != q {
                states[id] = q
                var row: [Any] = [
                    id,
                    Self.r2(r[0]),
                    Self.r2(r[1]),
                    Self.r2(r[2]),
                    Self.r2(r[3]),
                    Self.r3(e.opacity),
                    Self.r2(e.radius),
                    flags,
                ]
                if clipped {
                    row.append(contentsOf: [Self.r2(v[0]), Self.r2(v[1]), Self.r2(v[2]), Self.r2(v[3])])
                }
                changed.append(row)
            }
            let sc = e.carriedScrolled.count == 2 ? e.carriedScrolled : [0, 0]
            let qsc = [Int((Double(sc[0]) * 100.0).rounded()), Int((Double(sc[1]) * 100.0).rounded())]
            if (scrolled[id] ?? [0, 0]) != qsc {
                scrolledRows.append([id, Self.r2(sc[0]), Self.r2(sc[1])])
                if qsc == [0, 0] {
                    scrolled.removeValue(forKey: id)
                } else {
                    scrolled[id] = qsc
                }
            }
        }

        let gone = states.keys.filter { !seen.contains($0) }.sorted()
        var cutGone: [UInt32: UInt32] = [:]
        var removals: [[Any]] = []
        if !gone.isEmpty, !settled, let trace = runtime.traceLandings {
            for (path, bits) in trace.gone {
                if let id = ids[path] { cutGone[id, default: 0] |= bits }
            }
        }
        for id in gone {
            if let previous = states.removeValue(forKey: id),
               let bits = settled ? TraceLandings.presence : cutGone[id] {
                removals.append([id, Double(previous[0]) / 100, Double(previous[1]) / 100,
                                 Double(previous[2]) / 100, Double(previous[3]) / 100, bits, 0])
            }
            described.removeValue(forKey: id)
            scrolled.removeValue(forKey: id)
            if let oldNames = effects.removeValue(forKey: id) {
                for n in oldNames {
                    channels.remove(name: n)
                }
            }
        }

        // A handover can refer to the preceding frame's departing endpoint.
        // Retain that lookup until its last use, never across a second turn.
        var currentPaths: [NodeId: String] = [:]
        for node in runtime.flatNodes where ids[node.path] != nil {
            currentPaths[node.nodeId] = node.path
        }
        var handoverRows: [[String: Any]] = []
        for h in runtime.takeRawMatchedHandovers() {
            let fromPath = nodeIdToPath[h.from] ?? currentPaths[h.from]
            let toPath = currentPaths[h.to] ?? nodeIdToPath[h.to]
            let fromId: UInt32? = fromPath.flatMap { ids[$0] }
            let toId: UInt32? = toPath.flatMap { ids[$0] }
            guard fromId != nil || toId != nil else { continue }
            let fromRect: [Float] = [h.start.left, h.start.top, h.start.right - h.start.left, h.start.bottom - h.start.top]
            let toRect: [Float]
            if let toPath, let presented = runtime.presentedRectByPath[toPath] {
                toRect = [presented.left, presented.top, presented.right - presented.left, presented.bottom - presented.top]
            } else {
                toRect = [h.end.left, h.end.top, h.end.right - h.end.left, h.end.bottom - h.end.top]
            }
            handoverRows.append([
                "from": fromId.map { $0 as Any } ?? NSNull(),
                "to": toId.map { $0 as Any } ?? NSNull(),
                "from_rect": fromRect.map(Self.r2),
                "to_rect": toRect.map(Self.r2),
            ])
        }
        nodeIdToPath = currentPaths
        if !gone.isEmpty {
            ids = ids.filter { seen.contains($0.value) }
        }

        var retargetRows: [[Any]] = []
        for (path, goal) in runtime.traceGoals() {
            guard let id = ids[path], goal.count == 7 else { continue }
            let q = goal.map { Int64((Double($0) * 10000.0).rounded()) }
            if let old = goals.updateValue(q, forKey: id), old.count == 7 {
                let scaleBit = (old[6] != q[6]) ? 15 : 0
                let posBits = ((old[0] != q[0] || old[4] != q[4]) ? 1 : 0)
                    | ((old[1] != q[1] || old[5] != q[5]) ? 2 : 0)
                let ownBits = posBits | scaleBit | ((old[2] != q[2]) ? 4 : 0) | ((old[3] != q[3]) ? 8 : 0)
                if ownBits != 0 {
                    retargetRows.append([id, ownBits, posBits | scaleBit])
                }
            }
        }
        goals = goals.filter { seen.contains($0.key) }

        let (edges, positionError) = runtime.scene.samplingError()
        let retargetAudit = runtime.takeRetargetAudit()
        let why = AnimSource.names(runtime.isAnimating ? runtime.animSources : 0)

        let decodeMs = runtime.takeVideoDecodeMs()
        var quality: [String: Any] = [
            "cpu_ms": Self.r3(max(0, cpuMs - decodeMs)),
            "scene_edges": edges,
            "position_error_px": Self.r3(positionError),
            "retarget_lanes": retargetAudit.lanes,
            "velocity_error_pt_s": Self.r3(retargetAudit.maxVelocityError),
            "animating": runtime.isAnimating,
            "why": why,
        ]
        // Keep a positive sub-microsecond sample observable. No field means
        // that the frame reused its video surfaces without decoding.
        if decodeMs > 0 { quality["decode_ms"] = decodeMs }
        var line: [String: Any] = [
            "t": (tMs * 1000.0).rounded() / 1000.0,
            "n": 1,
            "quality": quality,
        ]
        if let targetMs = timing.targetMs {
            line["target_ms"] = Self.r3(targetMs)
        }
        if runtime.pressedPath != nil {
            line["k"] = 1
        }
        if !retargetRows.isEmpty {
            line["retarget"] = retargetRows
        }
        let touched = runtime.touchedTracks()
        if !touched.isEmpty {
            line["tk"] = touched.map { (path, prop, active) -> [Any] in
                let who: Any = ids[path] ?? path
                return [who, prop, active ? 1 : 0]
            }
        }
        if !runtime.traceEvents.isEmpty {
            line["ev"] = runtime.traceEvents
            runtime.traceEvents.removeAll()
        }
        if !metas.isEmpty { line["m"] = metas }
        if !changed.isEmpty { line["e"] = changed }
        if !gone.isEmpty { line["g"] = gone }
        if !handoverRows.isEmpty { line["handover"] = handoverRows }
        if !scrolledRows.isEmpty { line["sc"] = scrolledRows }
        if !removals.isEmpty { line["ai"] = removals }
        if reduced { line["reduced_motion"] = true }
        if let trace = runtime.traceLandings {
            if let commit = trace.commit {
                line["commit"] = commit
                trace.commit = nil
            }
            if !trace.launches.isEmpty {
                line["launches"] = trace.launches.map(Self.launchJSON)
                trace.launches.removeAll(keepingCapacity: true)
            }
        }

        if let runtimeChannels = runtime.traceChannels {
            for (name, sample) in runtimeChannels {
                channels.sample(name: name, kind: sample.kind, value: sample.value)
            }
        }

        if var json = Self.encodeJSONLine(line) {
            if json.hasSuffix("}") {
                json.removeLast()
                channels.writeJSON(into: &json)
                if let rawHz = timing.hz, rawHz.isFinite, rawHz > 0 {
                    let roundedHz = Self.r2Double(rawHz)
                    if roundedHz > 0 && roundedHz != lastHz {
                        lastHz = roundedHz
                        presents?.updateHz(roundedHz)
                        json.append(",\"hz\":\(roundedHz)")
                    }
                }
                if let presents {
                    presents.push(
                        lineWithoutBrace: json,
                        seq: timing.drawable,
                        continuous: timing.continuous,
                        targetMs: timing.targetMs.map { Self.r3($0) },
                        into: &lines
                    )
                    return
                }
                json.append("}")
            }
            lines.append(json)
        }
    }

    var awaitingPresentations: Bool { presents?.hasOutstandingPresents() == true }

    /// Drain pending presents and lines without closing the file. Needed for
    /// fast-exit runs that cannot rely on deinitialization to finish a write.
    func settlePresents(wait seconds: Double = 0) throws {
        guard !closed else { return }
        #if canImport(QuartzCore) && !os(watchOS)
        if seconds > 0 {
            let deadline = ProcessInfo.processInfo.systemUptime + seconds
            while awaitingPresentations && ProcessInfo.processInfo.systemUptime < deadline {
                Thread.sleep(forTimeInterval: 0.002)
            }
        }
        #endif
        presents?.flush(into: &lines)
        sendReadyLines()
        #if !os(WASI) && canImport(Dispatch)
        if let backgroundWriter { try backgroundWriter.flush(); return }
        #endif
        if receiveLines == nil { try writeBufferedTrace() }
    }

    func finish(waitForPresents seconds: Double = 0) throws {
        guard !closed else { return }
        defer { closed = true }
        try settlePresents(wait: seconds)
        #if !os(WASI) && canImport(Dispatch)
        try backgroundWriter?.finish()
        #endif
    }

    deinit {
        #if !os(WASI) && canImport(Dispatch)
        if receiveLines != nil || backgroundWriter != nil { try? finish() }
        #endif
    }

    private func writeBufferedTrace() throws {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let body = lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
        try Data(body.utf8).write(to: url, options: .runeOutput)
    }

    private static func launchJSON(_ launch: LaunchTraceRecord) -> [String: Any] {
        var item: [String: Any] = ["ev": launch.event, "target": launch.target]
        for (name, rect) in [("from", launch.from), ("from_clip", launch.clip),
                             ("start", launch.start), ("to", launch.to)] {
            if let rect { item[name] = [rect.x, rect.y, rect.width, rect.height].map(r2) }
        }
        if let reason = launch.reason { item["reason"] = reason }
        return item
    }

    private static func r2(_ v: Float) -> Double {
        r2Double(Double(v))
    }

    private static func r2Double(_ v: Double) -> Double {
        (v * 100.0).rounded() / 100.0
    }

    private static func r3<T: BinaryFloatingPoint>(_ v: T) -> Double {
        (Double(v) * 1000.0).rounded() / 1000.0
    }

    private static func encodeJSONLine(_ obj: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}

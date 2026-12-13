import Foundation
import RuneMotion
import RunePerf
#if !canImport(Darwin) && canImport(Dispatch)
import Synchronization
#endif

// MARK: - 1. Audio Recorder Backwards-Compatible Wrapper

extension RecordFormat {
    public var fileExtension: String {
        switch self {
        case .aac: return "m4a"
        case .wav: return "wav"
        case .opusWebM: return "webm"
        }
    }
}

public struct AudioLevel: Sendable, Equatable {
    public var rms: Float
    public var peak: Float
    public var smoothed: Float

    public init(rms: Float = 0, peak: Float = 0, smoothed: Float = 0) {
        self.rms = rms
        self.peak = peak
        self.smoothed = smoothed
    }

    public init(level: Level) {
        let rmsLin = level.rmsDB() > RecorderMeterConstants.floorDB ? powf(10.0, level.rmsDB() / 20.0) : 0.0
        let peakLin = level.peakDB() > RecorderMeterConstants.floorDB ? powf(10.0, level.peakDB() / 20.0) : 0.0
        self.rms = rmsLin
        self.peak = peakLin
        self.smoothed = level.meter()
    }
}

public struct RecordingResult: Sendable, Equatable {
    public let url: URL
    public let durationSeconds: Double
    public let format: RecordFormat
    public let sizeBytes: UInt64

    public init(url: URL, durationSeconds: Double, format: RecordFormat, sizeBytes: UInt64) {
        self.url = url
        self.durationSeconds = durationSeconds
        self.format = format
        self.sizeBytes = sizeBytes
    }
}

/// Convenience wrapper around `Recorder` preserving legacy `AudioRecorder` callers.
public final class AudioRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorder: Recorder?
    private var _format: RecordFormat = .wav
    private var _headlessClock: Double = 0.0
    private var fakeMic: FakeMicrophone?

    public init(fakeMicrophone: FakeMicrophone? = nil) {
        self.fakeMic = fakeMicrophone
    }

    public var state: RecorderState {
        lock.withLock { recorder }?.state() ?? .idle
    }

    public var level: AudioLevel {
        guard let rec = lock.withLock({ recorder }) else { return AudioLevel() }
        return AudioLevel(level: rec.level())
    }

    public var elapsedSeconds: Double {
        lock.withLock { recorder }?.elapsed() ?? 0.0
    }

    public func start(outputURL: URL, format: RecordFormat = .wav) {
        try? FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var rec = Recorder.toFile(outputURL).format(format)
        if let mic = fakeMic {
            rec = rec.fake(mic)
        }
        lock.withLock {
            _format = format
            _headlessClock = 0.0
            recorder = rec
        }
        if fakeMic != nil || !MediaPlaybackGate.isEnabled {
            HeadlessClock.set(0.0)
            Recorder.headlessReset()
        }
        rec.start()
    }

    public func advanceHeadless(deltaSeconds: Double) {
        guard deltaSeconds > 0 else { return }
        let rec = lock.withLock { () -> Recorder? in
            _headlessClock += deltaSeconds
            return recorder
        }
        HeadlessClock.set(lock.withLock { _headlessClock })
        Recorder.headlessFrame(clock: lock.withLock { _headlessClock })
        _ = rec?.level()
    }

    public func pause() {
        lock.withLock { recorder }?.pause()
    }

    public func resume() {
        lock.withLock { recorder }?.resume()
    }

    public func stop() throws -> RecordingResult {
        guard let rec = lock.withLock({ recorder }) else {
            throw NSError(domain: "RuneRecorder", code: 1, userInfo: [NSLocalizedDescriptionKey: "not recording"])
        }
        let fmt = lock.withLock { _format }
        switch rec.stop() {
        case .success(let recording):
            let attrs = try? FileManager.default.attributesOfItem(atPath: recording.url.path)
            let size = (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
            return RecordingResult(url: recording.url, durationSeconds: recording.duration, format: fmt, sizeBytes: size)
        case .failure(let msg):
            throw NSError(domain: "RuneRecorder", code: 2, userInfo: [NSLocalizedDescriptionKey: msg.message])
        }
    }

    public func cancel() {
        lock.withLock { recorder }?.cancel()
    }
}

// MARK: - 2. Deterministic Flight Event Recorder & Replay

public struct FlightEventRecord: Sendable, Equatable, Codable {
    public var timestampSeconds: Double
    public var kind: String
    public var payload: [String: String]

    public init(timestampSeconds: Double, kind: String, payload: [String: String] = [:]) {
        self.timestampSeconds = timestampSeconds
        self.kind = kind
        self.payload = payload
    }
}

/// Deterministic event + timestamp flight recorder with JSON serialization & replay.
public final class FlightRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [FlightEventRecord] = []
    public var isRecording: Bool = true

    public init() {}

    public func record(kind: String, at timestampSeconds: Double, payload: [String: String] = [:]) {
        lock.withLock {
            guard isRecording else { return }
            _events.append(FlightEventRecord(timestampSeconds: timestampSeconds, kind: kind, payload: payload))
        }
    }

    public var events: [FlightEventRecord] {
        lock.withLock { _events }
    }

    public func clear() {
        lock.withLock { _events.removeAll() }
    }

    public func exportJSON() throws -> Data {
        let snap = lock.withLock { _events }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(snap)
    }

    public static func importJSON(_ data: Data) throws -> FlightRecorder {
        let decoded = try JSONDecoder().decode([FlightEventRecord].self, from: data)
        let rec = FlightRecorder()
        rec._events = decoded
        return rec
    }

    public func replay(_ handler: (FlightEventRecord) -> Void) {
        let snap = lock.withLock { _events.sorted { $0.timestampSeconds < $1.timestampSeconds } }
        for ev in snap {
            handler(ev)
        }
    }
}

// MARK: - 3. Rewind Frame/State Recorder & Scrubber

public struct RewindElementSnapshot: Sendable, Equatable, Codable {
    public var key: String
    /// Stable scene identity when the sample came from a Rune window.
    public var nodeID: UInt64?
    public var left: Float
    public var top: Float
    public var right: Float
    public var bottom: Float
    public var opacity: Float

    public var rect: MotionRect {
        MotionRect(left: left, top: top, right: right, bottom: bottom)
    }

    public init(key: String, rect: MotionRect, opacity: Float, nodeID: UInt64? = nil) {
        self.key = key
        self.nodeID = nodeID
        self.left = rect.left
        self.top = rect.top
        self.right = rect.right
        self.bottom = rect.bottom
        self.opacity = opacity
    }
}

public struct RewindFrame: Sendable, Equatable, Codable {
    public var index: Int
    public var timeSeconds: Double
    public var elements: [RewindElementSnapshot]

    public init(index: Int, timeSeconds: Double, elements: [RewindElementSnapshot]) {
        self.index = index
        self.timeSeconds = timeSeconds
        self.elements = elements
    }
}

public struct RewindChange: Sendable, Equatable {
    public let id: UInt32
    public let key: String
    public let fromRect: MotionRect?
    public let toRect: MotionRect?
    public let fromOpacity: Float?
    public let toOpacity: Float?
    public let jump: Bool

    public init(
        id: UInt32 = 0,
        key: String,
        fromRect: MotionRect?,
        toRect: MotionRect?,
        fromOpacity: Float?,
        toOpacity: Float?,
        jump: Bool = false
    ) {
        self.id = id
        self.key = key
        self.fromRect = fromRect
        self.toRect = toRect
        self.fromOpacity = fromOpacity
        self.toOpacity = toOpacity
        self.jump = jump
    }

    /// Points moved (largest edge displacement); `0` when appearing or disappearing (`Change::distance`).
    public var distance: Float {
        guard let a = fromRect, let b = toRect else { return 0 }
        return Self.edgeDistance(a, b)
    }

    static func edgeDistance(_ a: MotionRect, _ b: MotionRect) -> Float {
        max(
            abs(a.left - b.left),
            max(
                abs(a.top - b.top),
                max(abs(a.right - b.right), abs(a.bottom - b.bottom))
            )
        )
    }

    /// Short human-readable summary: e.g. `title ↓7.5 pt` (`Change::label`).
    public func label() -> String {
        guard let a = fromRect, let b = toRect else {
            return "\(key) \(toRect != nil ? "appears" : "goes")"
        }
        func fmtDelta(_ x: Float) -> String {
            abs(x) >= 10.0 ? String(format: "%.0f", abs(x)) : String(format: "%.1f", abs(x))
        }
        var parts: [String] = []
        let dx = b.left - a.left
        let dy = b.top - a.top
        let dw = b.width - a.width
        let dh = b.height - a.height
        if abs(dy) >= 0.05 { parts.append("\(dy > 0 ? "↓" : "↑")\(fmtDelta(dy))") }
        if abs(dx) >= 0.05 { parts.append("\(dx > 0 ? "→" : "←")\(fmtDelta(dx))") }
        if abs(dw) >= 0.05 { parts.append("w \(dw > 0 ? "+" : "−")\(fmtDelta(dw))") }
        if abs(dh) >= 0.05 { parts.append("h \(dh > 0 ? "+" : "−")\(fmtDelta(dh))") }
        var out = key
        if !parts.isEmpty {
            out += " \(parts.joined(separator: " ")) pt"
        }
        if let fo = fromOpacity, let to = toOpacity, abs(to - fo) >= 0.005 {
            out += String(format: " %.2f→%.2f", fo, to)
        }
        return out
    }
}

public struct RewindClip: Sendable, Equatable, Codable {
    private typealias Q = RewindTape.Quantized
    private typealias Entry = (id: UInt32, value: Q)
    private static let stride = 64

    private let marks: ArraySlice<RewindTape.Mark>
    private let words: ArraySlice<UInt32>
    private let starts: [Int]
    private let checkpoints: [[Entry]]
    private let nodeIDs: [UInt64?]
    private let elementKeys: [RewindStableKey]?
    private let staticNames: [Bool]
    public let omittedDynamicNames: UInt64
    public var evictedFrames: UInt64 { UInt64(clamping: marks.first?.index ?? 0) }
    // Caller-provided frames can contain unquantized coordinates and arbitrary element order.
    private let authored: (frames: [RewindFrame], ids: [[UInt32]])?
    public let viewportWidth: Float
    public let viewportHeight: Float
    public let names: [String]
    public let activity: [Float]
    public let jumps: [[UInt32]]

    public var viewport: Vec2 { Vec2(viewportWidth, viewportHeight) }
    public var len: Int { marks.count }
    public var isEmpty: Bool { marks.isEmpty }
    public var durationSeconds: Double { max(0, -time(0)) }
    public var duration: Double { durationSeconds }

    /// Materializes every frame for compatibility. A single scrub or export range reads its own deltas.
    public var frames: [RewindFrame] {
        if let authored { return authored.frames }
        var result: [RewindFrame] = []
        result.reserveCapacity(len)
        var state = checkpoint(before: 0)
        for k in 0..<len {
            apply(k, to: &state)
            result.append(makeFrame(k, state: state))
        }
        return result
    }

    private enum LegacyIdentity: Hashable {
        case node(UInt64)
        case label(TextUTF8Key, Int)
    }

    public init(frames: [RewindFrame], viewport: Vec2 = Vec2(800, 600)) {
        var tape = RewindTape(window: .infinity, maxBytes: .max)
        var indices: [LegacyIdentity: UInt32] = [:]
        var nodeIDs: [UInt64?] = []
        var frameIDs: [[UInt32]] = []
        // Caller-constructed clips may use arbitrary times, including decreasing
        // times. Pack in ordinal order and restore their exact timestamps below.
        for (k, frame) in frames.enumerated() {
            tape.begin(at: Double(k), viewport: viewport)
            var occurrences: [TextUTF8Key: Int] = [:]
            var ids: [UInt32] = []
            ids.reserveCapacity(frame.elements.count)
            for shot in frame.elements {
                let identity: LegacyIdentity
                if let node = shot.nodeID {
                    identity = .node(node)
                } else {
                    let key = TextUTF8Key(shot.key)
                    let ordinal = occurrences[key, default: 0]
                    occurrences[key] = ordinal + 1
                    identity = .label(key, ordinal)
                }
                let id = indices[identity] ?? UInt32(nodeIDs.count)
                if Int(id) == nodeIDs.count {
                    indices[identity] = id
                    nodeIDs.append(shot.nodeID)
                }
                ids.append(id)
                // The same sparse tape can store the original float bits, including subpixel differences.
                let q: Q = (Int32(bitPattern: shot.left.bitPattern), Int32(bitPattern: shot.top.bitPattern),
                            Int32(bitPattern: shot.right.bitPattern), Int32(bitPattern: shot.bottom.bitPattern),
                            Int32(bitPattern: shot.opacity.bitPattern))
                tape.sample(nodeID: UInt64(id), name: shot.key, q: q)
            }
            tape.end()
            frameIDs.append(ids)
        }
        let frozen = tape.frozen(authored: frames)
        self.init(frozen, viewport: viewport, nodeIDs: nodeIDs, authored: (frames, frameIDs))
    }

    internal init(_ frozen: RewindTape.Frozen) {
        self.init(frozen, viewport: frozen.viewport, nodeIDs: frozen.nodeIDs, authored: nil)
    }

    private init(_ frozen: RewindTape.Frozen, viewport: Vec2, nodeIDs: [UInt64?],
                 authored: (frames: [RewindFrame], ids: [[UInt32]])?) {
        self.names = frozen.names
        self.nodeIDs = nodeIDs
        elementKeys = authored == nil ? frozen.elementKeys : nil
        staticNames = frozen.staticNames
        omittedDynamicNames = frozen.omittedDynamicNames
        self.viewportWidth = viewport.x
        self.viewportHeight = viewport.y
        self.authored = authored
        // A trimmed clip should release the discarded prefix when the live recorder is released.
        let marks = frozen.marks.startIndex == 0 ? frozen.marks : Array(frozen.marks)[...]
        let words = frozen.words.startIndex == 0 ? frozen.words : Array(frozen.words)[...]
        self.marks = marks
        self.words = words
        var starts = [words.startIndex]
        var checkpoints: [[Entry]] = []
        var state = frozen.base
        var activity: [Float] = []
        var jumps: [[UInt32]] = []
        var previousDistances: [UInt32: Move] = [:]
        var previous = FrameMotion()
        var changedSinceCheckpoint = true
        activity.reserveCapacity(frozen.marks.count)
        jumps.reserveCapacity(frozen.marks.count)
        starts.reserveCapacity(frozen.marks.count + 1)
        for (k, mark) in marks.enumerated() {
            if k.isMultiple(of: Self.stride) {
                if !changedSinceCheckpoint, let previous = checkpoints.last {
                    checkpoints.append(previous)
                } else {
                    checkpoints.append(state.enumerated().compactMap { (i, q) in q.map { (UInt32(i), $0) } })
                }
                changedSinceCheckpoint = false
            }
            if mark.len > 0 { changedSinceCheckpoint = true }
            let start = starts[k]
            let end = start + Int(mark.len)
            starts.append(end)
            var motion = FrameMotion()
            Self.apply(words[start..<end], to: &state) { id, before, after in
                guard let before, let after else { return }
                if before.4 != after.4 {
                    if authored == nil {
                        motion.faded = true
                    } else {
                        let a = Float(bitPattern: UInt32(bitPattern: before.4))
                        let b = Float(bitPattern: UInt32(bitPattern: after.4))
                        motion.faded = motion.faded || abs(a - b) >= 0.0001
                    }
                }
                guard (before.0, before.1, before.2, before.3) != (after.0, after.1, after.2, after.3) else { return }
                let a = Self.geometry(before, exact: authored != nil)
                let b = Self.geometry(after, exact: authored != nil)
                let d = RewindChange.edgeDistance(a.rect, b.rect)
                if d > 0 {
                    motion.order.append(id)
                    motion.moves[id] = Move(distance: d, before: a.rect, after: b.rect)
                    motion.most = max(motion.most, d)
                }
            }
            activity.append(motion.most == 0 && motion.faded ? 0.25 : motion.most)
            if k > 0 { jumps.append(previous.jumps(between: previousDistances, and: motion.moves)) }
            previousDistances = previous.moves
            previous = motion
        }
        if !frozen.marks.isEmpty { jumps.append(previous.jumps(between: previousDistances, and: [:])) }
        self.starts = starts
        self.checkpoints = checkpoints
        self.activity = activity
        self.jumps = jumps
    }

    private struct Move {
        var distance: Float
        var before: MotionRect
        var after: MotionRect
    }

    private struct FrameMotion {
        var order: [UInt32] = []
        var moves: [UInt32: Move] = [:]
        var most: Float = 0
        var faded = false

        func jumps(between prior: [UInt32: Move], and next: [UInt32: Move]) -> [UInt32] {
            order.filter { id in
                guard let move = moves[id], move.distance >= 4 else { return false }
                let near = max(prior[id]?.distance ?? 0, next[id]?.distance ?? 0)
                let returned = next[id].map { RewindChange.edgeDistance($0.after, move.before) < 0.5 } ?? false
                return move.distance > 2.5 * near || returned
            }
        }
    }

    private static func geometry(_ q: Q, exact: Bool) -> (rect: MotionRect, opacity: Float) {
        if !exact { return RewindTape.dequantize(q) }
        func value(_ bits: Int32) -> Float { Float(bitPattern: UInt32(bitPattern: bits)) }
        return (MotionRect(left: value(q.0), top: value(q.1), right: value(q.2), bottom: value(q.3)), value(q.4))
    }

    private func snapshot(_ id: UInt32, _ q: Q) -> RewindElementSnapshot {
        let value = Self.geometry(q, exact: authored != nil)
        return RewindElementSnapshot(key: names[Int(id)], rect: value.rect, opacity: value.opacity, nodeID: nodeIDs[Int(id)])
    }

    private static func apply(_ words: ArraySlice<UInt32>, to state: inout [Q?],
                              change: (UInt32, Q?, Q?) -> Void = { _, _, _ in }) {
        RewindTape.decode(words) { id, mask, values in
            let i = Int(id)
            let before = state[i]
            if mask == 0 {
                state[i] = nil
            } else {
                var q = before ?? (0, 0, 0, 0, 0)
                if mask & 1 != 0 { q.0 = values.0 }
                if mask & 2 != 0 { q.1 = values.1 }
                if mask & 4 != 0 { q.2 = values.2 }
                if mask & 8 != 0 { q.3 = values.3 }
                if mask & 16 != 0 { q.4 = values.4 }
                state[i] = q
            }
            change(id, before, state[i])
        }
    }

    private func apply(_ k: Int, to state: inout [Q?], change: (UInt32, Q?, Q?) -> Void = { _, _, _ in }) {
        Self.apply(words[starts[k]..<starts[k + 1]], to: &state, change: change)
    }

    private func checkpoint(before k: Int) -> [Q?] {
        var state = [Q?](repeating: nil, count: names.count)
        guard !isEmpty else { return state }
        for (id, value) in checkpoints[k / Self.stride] { state[Int(id)] = value }
        let start = k - k % Self.stride
        for frame in start..<k { apply(frame, to: &state) }
        return state
    }

    private func makeFrame(_ index: Int, state: [Q?]) -> RewindFrame {
        let mark = marks[marks.startIndex + index]
        let elements = state.enumerated().compactMap { (i, q) in q.map { snapshot(UInt32(i), $0) } }
        return RewindFrame(index: mark.index, timeSeconds: mark.t, elements: elements)
    }

    /// Replays one frame by its position in the clip, preserving its original recording index and timestamp.
    public func recordedFrame(_ index: Int) -> RewindFrame? {
        guard index >= 0, index < len else { return nil }
        if let authored { return authored.frames[index] }
        var state = checkpoint(before: index)
        apply(index, to: &state)
        return makeFrame(index, state: state)
    }

    internal func absoluteTime(_ index: Int) -> Double {
        guard index >= 0, index < len else { return 0 }
        return marks[marks.startIndex + index].t
    }

    public func time(_ index: Int) -> Double {
        guard index >= 0, index < len else { return 0 }
        return absoluteTime(index) - absoluteTime(len - 1)
    }

    public func activity(_ index: Int) -> Float { activity.indices.contains(index) ? activity[index] : 0 }
    public func hasJump(_ index: Int) -> Bool { jumps.indices.contains(index) && !jumps[index].isEmpty }
    public func name(_ id: UInt32) -> String {
        guard let index = Int(exactly: id), names.indices.contains(index) else { return "" }
        return names[index]
    }
    public func id(forKey key: String) -> UInt32? { names.firstIndex { $0.utf8.elementsEqual(key.utf8) }.map(UInt32.init) }

    internal func stableKey(_ id: Int) -> RewindStableKey? {
        if let elementKeys, elementKeys.indices.contains(id), elementKeys[id].legacyID != nil {
            return elementKeys[id]
        }
        return nodeID(id).map(RewindStableKey.raw)
    }
    internal func nodeID(_ id: Int) -> UInt64? { nodeIDs.indices.contains(id) ? nodeIDs[id] : nil }

    internal func isStaticName(_ id: Int) -> Bool {
        staticNames.indices.contains(id) && staticNames[id]
    }

    internal var initialQuantized: [(id: UInt32, value: RewindTape.Quantized)] { checkpoints.first ?? [] }

    internal func frameWords(_ index: Int) -> ArraySlice<UInt32> {
        guard index >= 0 && index < len else { return [] }
        return words[starts[index]..<starts[index + 1]]
    }

    public func frame(_ index: Int) -> [(id: UInt32, snapshot: RewindElementSnapshot)] {
        guard index >= 0, index < len else { return [] }
        if let authored { return Array(zip(authored.ids[index], authored.frames[index].elements)) }
        var state = checkpoint(before: index)
        apply(index, to: &state)
        return state.enumerated().compactMap { (i, q) in q.map { (UInt32(i), snapshot(UInt32(i), $0)) } }
    }

    internal func frameBefore(_ index: Int) -> [(id: UInt32, snapshot: RewindElementSnapshot)] {
        if index > 0 { return frame(index - 1) }
        guard index == 0, let first = checkpoints.first else { return [] }
        return first.map { ($0.id, snapshot($0.id, $0.value)) }
    }

    internal func forEachFrameChanges(in range: Range<Int>, _ body: (Int, [RewindChange]) throws -> Void) rethrows {
        let start = max(0, range.lowerBound), end = min(len, range.upperBound)
        guard start < end else { return }
        var state = checkpoint(before: start)
        for k in start..<end {
            var changes: [RewindChange] = []
            let jumped = Set(jumps[k])
            apply(k, to: &state) { id, before, after in
                let a = before.map { Self.geometry($0, exact: authored != nil) }
                let b = after.map { Self.geometry($0, exact: authored != nil) }
                changes.append(RewindChange(id: id, key: name(id), fromRect: a?.rect, toRect: b?.rect,
                                            fromOpacity: a?.opacity, toOpacity: b?.opacity, jump: jumped.contains(id)))
            }
            changes.sort { a, b in a.jump == b.jump ? a.distance > b.distance : a.jump }
            try body(k, changes)
        }
    }

    public func changes(atFrame index: Int) -> [RewindChange] {
        guard index >= 0, index < len, starts[index] != starts[index + 1] else { return [] }
        var changes: [RewindChange] = []
        forEachFrameChanges(in: index..<(index + 1)) { _, frame in changes = frame }
        return changes
    }

    public func changes(_ index: Int) -> [RewindChange] { changes(atFrame: index) }

    public func path(id: UInt32, range: Range<Int>) -> [(frame: Int, snapshot: RewindElementSnapshot)] {
        let start = max(0, range.lowerBound), end = min(range.upperBound, len)
        guard let index = Int(exactly: id), names.indices.contains(index), start < end else { return [] }
        var state = checkpoint(before: start)
        var out: [(Int, RewindElementSnapshot)] = []
        for k in start..<end {
            apply(k, to: &state)
            if let q = state[index] { out.append((k, snapshot(id, q))) }
        }
        return out
    }

    public func nextActive(from index: Int, step: Int) -> Int? {
        guard step != 0 else { return nil }
        var (i, overflow) = index.addingReportingOverflow(step)
        while !overflow && activity.indices.contains(i) {
            if activity[i] > 0 { return i }
            (i, overflow) = i.addingReportingOverflow(step)
        }
        return nil
    }

    public func track(forKey key: String) -> [(timeSeconds: Double, rect: MotionRect, opacity: Float)] {
        guard let id = id(forKey: key) else { return [] }
        return path(id: id, range: 0..<len).map { (absoluteTime($0.frame), $0.snapshot.rect, $0.snapshot.opacity) }
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.viewport == rhs.viewport, lhs.len == rhs.len, lhs.names == rhs.names,
              lhs.nodeIDs == rhs.nodeIDs, lhs.activity == rhs.activity, lhs.jumps == rhs.jumps else { return false }
        if let a = lhs.authored, let b = rhs.authored { return a.frames == b.frames }
        guard lhs.frameBefore(0).elementsEqual(rhs.frameBefore(0), by: { $0.id == $1.id && $0.snapshot == $1.snapshot }) else { return false }
        if lhs.authored == nil, rhs.authored == nil, lhs.marks.elementsEqual(rhs.marks),
           lhs.words.elementsEqual(rhs.words) { return true }
        return (0..<lhs.len).allSatisfy { lhs.recordedFrame($0) == rhs.recordedFrame($0) }
    }

    private enum CodingKeys: String, CodingKey {
        case frames, viewportWidth, viewportHeight, recording
    }

    // Recorded JSON retains the state before the first kept frame and the dense identity table.
    // Both matter after eviction, even when a previously seen node is absent in the first frame.
    private struct Recording: Codable {
        var version: Int
        var names: [String]
        var nodeIDs: [UInt64?]
        var elementKeys: [RewindStableKey]?
        var indices: [Int]
        var times: [Double]
        var counts: [UInt32]
        var base: [UInt32]
        var words: [UInt32]

        func isValidStream(_ words: [UInt32], range: Range<Int>, absolute: Bool = false) -> Bool {
            var cursor = range.lowerBound
            var seen: Set<UInt32> = []
            while cursor < range.upperBound {
                let header = words[cursor]
                let id = header >> 5, mask = header & 31
                let count = mask.nonzeroBitCount
                guard Int(id) < names.count, !absolute || mask == 31, seen.insert(id).inserted,
                      count <= range.upperBound - cursor - 1 else { return false }
                cursor += 1 + count
            }
            return true
        }

        func frozen(viewport: Vec2, at path: [CodingKey]) throws -> RewindTape.Frozen {
            let invalid = DecodingError.dataCorrupted(.init(codingPath: path, debugDescription: "Invalid rewind recording"))
            if let elementKeys {
                guard elementKeys.count == nodeIDs.count,
                      elementKeys.indices.allSatisfy({ elementKeys[$0].legacyID == nodeIDs[$0] }) else { throw invalid }
            }
            guard version == 1, names.count == nodeIDs.count, times.count == indices.count,
                  times.count == counts.count, isValidStream(base, range: base.indices, absolute: true) else { throw invalid }
            var offset = 0
            var marks: [RewindTape.Mark] = []
            marks.reserveCapacity(times.count)
            for k in times.indices {
                guard let count = Int(exactly: counts[k]), count <= words.count - offset, times[k].isFinite,
                      isValidStream(words, range: offset..<(offset + count)) else { throw invalid }
                marks.append(.init(index: indices[k], t: times[k], len: counts[k]))
                offset += count
            }
            guard offset == words.count else { throw invalid }
            var state = [Q?](repeating: nil, count: names.count)
            RewindClip.apply(base[...], to: &state)
            return RewindTape.Frozen(names: names, nodeIDs: nodeIDs, marks: marks[...],
                                     words: words[...], base: state, viewport: viewport, elementKeys: elementKeys)
        }
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let width = try values.decodeIfPresent(Float.self, forKey: .viewportWidth) ?? 800
        let height = try values.decodeIfPresent(Float.self, forKey: .viewportHeight) ?? 600
        let viewport = Vec2(width, height)
        if values.contains(.recording) {
            let recording = try values.decode(Recording.self, forKey: .recording)
            self.init(try recording.frozen(viewport: viewport, at: decoder.codingPath))
        } else {
            self.init(frames: try values.decode([RewindFrame].self, forKey: .frames), viewport: viewport)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(viewportWidth, forKey: .viewportWidth)
        try values.encode(viewportHeight, forKey: .viewportHeight)
        if let authored {
            try values.encode(authored.frames, forKey: .frames)
        } else {
            var base: [UInt32] = []
            if let first = checkpoints.first {
                base.reserveCapacity(first.count * 6)
                for (id, q) in first {
                    base.append((id << 5) | 31)
                    base.append(UInt32(bitPattern: q.0))
                    base.append(UInt32(bitPattern: q.1))
                    base.append(UInt32(bitPattern: q.2))
                    base.append(UInt32(bitPattern: q.3))
                    base.append(UInt32(bitPattern: q.4))
                }
            }
            // Preserve the original ID-only JSON shape for authored and raw
            // recordings. A label-only caller never exports a hash of that label.
            let keys = elementKeys.flatMap { entries -> [RewindStableKey]? in
                guard entries.contains(where: { $0.primary >> 62 == 0 }) else { return nil }
                return entries.map { $0.legacyID == nil ? .label("") : $0 }
            }
            let recording = Recording(version: 1, names: names, nodeIDs: nodeIDs, elementKeys: keys,
                                      indices: marks.map(\.index),
                                      times: marks.map(\.t), counts: marks.map(\.len), base: base, words: Array(words))
            try values.encode(recording, forKey: .recording)
        }
    }

    public func exportJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public static func importJSON(_ data: Data) throws -> RewindClip {
        try JSONDecoder().decode(RewindClip.self, from: data)
    }
}

/// Quantized delta ring buffer backing `RewindRecorder` (`crates/rune/src/rewind/tape.rs`).
public struct RewindTape: Sendable {
    public typealias Quantized = (Int32, Int32, Int32, Int32, Int32)

    public struct Mark: Sendable, Equatable {
        public var index: Int
        public var t: Double
        public var len: UInt32
    }

    private static let fields = 5
    private static let maskBits: UInt32 = 5

    public var window: Double
    public var maxBytes: Int
    private enum Phase: Sendable, Equatable {
        case needsSync, paused
        case synced(writerID: UInt64, widthBits: UInt32, heightBits: UInt32)
        static func synced(_ writerID: UInt64, _ viewport: Vec2) -> Self {
            .synced(writerID: writerID, widthBits: viewport.x.bitPattern, heightBits: viewport.y.bitPattern)
        }
    }
    private var phase: Phase = .needsSync
    public var paused: Bool {
        get { phase == .paused }
        set {
            if newValue { phase = .paused }
            else if paused { phase = .needsSync }
        }
    }

    public var privacySafe: Bool = false {
        didSet {
            guard privacySafe && !oldValue else { return }
            for i in storedNames.indices where !staticNames[i] { scrubName(i) }
            syncGauge()
        }
    }
    public private(set) var omittedDynamicNames: UInt64 = 0
    private static let gauge = MemoryGauge.heap("rune.runtime.rewind")
    private var lease = MemoryLease.empty(gauge: Self.gauge)
    public var viewport: Vec2 = Vec2(800, 600)

    /// Copy-on-write views of kept deltas. Indexing runs after the recorder releases its lock.
    internal struct Frozen: Sendable {
        let names: [String]
        let nodeIDs: [UInt64?]
        let marks: ArraySlice<Mark>
        let words: ArraySlice<UInt32>
        let base: [Quantized?]
        let viewport: Vec2
        // Legacy JSON has no trusted source for author-supplied trace names.
        var staticNames: [Bool] = []
        var omittedDynamicNames: UInt64 = 0
        var elementKeys: [RewindStableKey]? = nil
    }

    private var sceneIDs: [RewindStableKey: UInt32] = [:]
    private var elementKeys: [RewindStableKey] = []
    // Own our UTF-8 storage so a secure transition can wipe it, including
    // when no geometry changed or the node moved off screen. No borrowed
    // dynamic strings survive in the runtime identity table.
    /// A static label can share its immutable storage. Dynamic labels use
    /// an exact-sized UTF-8 allocation wiped on final release, including
    /// when privacy-safe mode scrubs an already recorded name.
    private enum TapeName: Sendable {
        case borrowed(String)
        case owned(SecureTextBytes)

        var string: String {
            switch self {
            case .borrowed(let text): text
            case .owned(let bytes): bytes.string
            }
        }

        var count: Int {
            switch self {
            case .borrowed(let text): text.utf8.count
            case .owned(let bytes): bytes.count
            }
        }

        var heapBytes: Int {
            if case .owned(let bytes) = self { return bytes.count }
            return 0
        }
    }

    private var storedNames: [TapeName] = []
    private var staticNames: [Bool] = []
    public var names: [String] { storedNames.map(\.string) }
    private var nameBytes: Int = 0
    private(set) var nameHeapBytes: Int = 0
    private(set) var compactAt = 2048
    private var last: [Quantized] = []
    private var seen: [UInt32] = []
    private var present: [UInt32] = []
    private var nextPresent: [UInt32] = []
    private var serial: UInt32 = 0
    private var nextFrameIndex: Int = 0
    private var openFrame: (t: Double, start: Int)? = nil
    private var marks = RewindDeque<RewindPackedMark>()
    private var ring = RewindDeltaRing()
    private var clock = RewindFrameClock()
    private var liveBaseCount = 0
    private var evictedNonemptyFrames: UInt64 = 0
    private var lastTrimScan: (Int, UInt64) = (0, 0)

    public private(set) var base: [Quantized?] = []
    internal var frameCount: Int { marks.count }
    internal var scratchCapacity: Int { nextPresent.capacity }
    internal var ringBytes: Int { ring.count }
    internal var anchorCount: Int { clock.anchorCount }
    internal var deadSlotsUpperBound: Int { storedNames.count - max(liveBaseCount, present.count) }

    /// Compatibility views of the uncompressed clip format. Recording only
    /// updates the byte ring. The absolute-word stream is materialized on read.
    public var frames: [Mark] { projection(includeWords: false).marks }
    public var words: [UInt32] { projection(includeWords: true).words }

    private func projection(includeWords: Bool, authored: [RewindFrame]? = nil) -> (marks: [Mark], words: [UInt32]) {
        var cursor = ring.cursor()
        var state = base
        var words: [UInt32] = []
        var result: [Mark] = []
        result.reserveCapacity(marks.count)
        if includeWords { words.reserveCapacity(ring.count / 2) }
        clock.forEachTime(in: marks) { k, t in
            var len: UInt32 = 0
            cursor.decode(length: Int(marks[k].byteCount)) { id, mask, deltas in
                len += 1 + UInt32(mask.nonzeroBitCount)
                guard includeWords else { return }
                words.append((id << Self.maskBits) | mask)
                let i = Int(id)
                if mask == 0 {
                    state[i] = nil
                } else {
                    let q = Self.applied(deltas, mask: mask, to: state[i])
                    state[i] = q
                    for f in 0..<Self.fields where mask & (1 << f) != 0 {
                        words.append(UInt32(bitPattern: Self.field(q, at: f)))
                    }
                }
            }
            result.append(Mark(index: nextFrameIndex - frameCount + k,
                               t: authored?[k].timeSeconds ?? t, len: len))
        }
        return (result, words)
    }

    internal func frozen(authored: [RewindFrame]? = nil) -> Frozen {
        let clip = projection(includeWords: true, authored: authored)
        return Frozen(names: names, nodeIDs: elementKeys.map(\.legacyID), marks: clip.marks[...],
                      words: clip.words[...], base: base, viewport: viewport,
                      staticNames: staticNames, omittedDynamicNames: omittedDynamicNames, elementKeys: elementKeys)
    }

    public init(window: Double = RewindRecorder.defaultWindowSeconds, maxBytes: Int = RewindRecorder.defaultMaxBytes) {
        self.window = max(0.0, window)
        self.maxBytes = max(0, maxBytes)
    }

    public static func quantize(rect: MotionRect, opacity: Float) -> Quantized {
        quantize(xywh: SIMD4(rect.left, rect.top, rect.width, rect.height), opacity: opacity)
    }

    public static func quantize(xywh: SIMD4<Float>, opacity: Float) -> Quantized {
        func q(_ v: Float, _ k: Float) -> Int32 {
            let scaled = (v * k).rounded()
            if scaled.isNaN { return 0 }
            if scaled >= Float(Int32.max) { return .max }
            if scaled <= Float(Int32.min) { return .min }
            return Int32(scaled)
        }
        return (
            q(xywh.x, 100.0),
            q(xywh.y, 100.0),
            q(xywh.z, 100.0),
            q(xywh.w, 100.0),
            q(opacity, 1000.0)
        )
    }

    public static func dequantize(_ q: Quantized) -> (rect: MotionRect, opacity: Float) {
        let r = MotionRect.fromXYWH(
            Float(q.0) / 100.0,
            Float(q.1) / 100.0,
            Float(q.2) / 100.0,
            Float(q.3) / 100.0
        )
        return (r, Float(q.4) / 1000.0)
    }

    static func field(_ q: Quantized, at i: Int) -> Int32 {
        switch i {
        case 0: return q.0
        case 1: return q.1
        case 2: return q.2
        case 3: return q.3
        default: return q.4
        }
    }

    static func setField(_ q: inout Quantized, at i: Int, value: Int32) {
        switch i {
        case 0: q.0 = value
        case 1: q.1 = value
        case 2: q.2 = value
        case 3: q.3 = value
        default: q.4 = value
        }
    }

    public mutating func begin(at t: Double, viewport: Vec2) {
        if serial == .max {
            for i in seen.indices { seen[i] = 0 }
            for id in present { seen[Int(id)] = 1 }
            serial = 2
        } else {
            serial += 1
        }
        self.viewport = viewport
        openFrame = (t, ring.count)
        nextPresent.removeAll(keepingCapacity: true)
    }

    public mutating func sample(key: String, q: Quantized) {
        sampleTaggedString(key: .label(key), q: q, secure: false, staticName: nil) { key }
    }

    public mutating func sample(nodeID: UInt64, name: String, q: Quantized) {
        sampleTagged(nodeID: nodeID, q: q, secure: false, staticName: nil) { name }
    }

    /// A secure element is always anonymous. A static trace name can be
    /// recorded without evaluating a potentially sensitive dynamic key.
    public mutating func sampleTagged(
        nodeID: UInt64, q: Quantized, secure: Bool, staticName: String?, dynamicName: () -> String
    ) {
        sampleTaggedString(nodeID: nodeID, q: q, secure: secure, staticName: staticName, dynamicName: dynamicName)
    }

    /// Copy the dynamic UTF-8 payload only on a miss. Swift String values
    /// retain their storage, so a dynamic name needs no intermediate buffer.
    internal mutating func sampleTaggedString(
        nodeID: UInt64, q: Quantized, secure: Bool, staticName: String?, dynamicName: () -> String
    ) {
        sampleTaggedString(key: .raw(nodeID), q: q, secure: secure, staticName: staticName, dynamicName: dynamicName)
    }

    internal mutating func sampleTaggedString(
        key: RewindStableKey, q: Quantized, secure: Bool, staticName: String?, dynamicName: () -> String
    ) {
        let prior = nextPresent.count < present.count ? present[nextPresent.count] : nil
        let same = prior.flatMap { elementKeys[Int($0)] == key ? $0 : nil }
        let id: UInt32
        if let existing = same ?? sceneIDs[key] {
            if secure { scrubName(Int(existing)) }
            id = existing
        } else {
            if secure || (staticName == nil && privacySafe) {
                noteOmitted()
                id = addIdentity(name: "", key: key)
            } else if let staticName {
                id = addIdentity(name: staticName, key: key, isStatic: true)
            } else {
                id = addIdentity(name: dynamicName(), key: key)
            }
            sceneIDs[key] = id
        }
        sample(id: id, q: q)
    }

    public mutating func scrubNodeName(_ nodeID: UInt64) {
        scrubName(for: .raw(nodeID))
    }

    mutating func scrubName(for key: RewindStableKey) {
        if let id = sceneIDs[key], scrubName(Int(id)) {
            syncGauge()
        }
    }

    private mutating func noteOmitted() {
        if omittedDynamicNames < UInt64.max { omittedDynamicNames += 1 }
    }

    @discardableResult
    private mutating func scrubName(_ index: Int) -> Bool {
        if staticNames[index] { staticNames[index] = false }
        guard storedNames[index].count > 0 else { return false }
        nameBytes -= storedNames[index].count
        nameHeapBytes -= storedNames[index].heapBytes
        storedNames[index] = .borrowed("")
        noteOmitted()
        return true
    }

    private mutating func addIdentity(name: String, key: RewindStableKey, isStatic: Bool = false) -> UInt32 {
        // Frozen word headers reserve the low five bits for the field mask.
        precondition(storedNames.count <= Int(UInt32.max >> Self.maskBits),
                     "Rewind tape exceeded the 27-bit identity limit")
        let id = UInt32(storedNames.count)
        if !isStatic, let bytes = SecureTextBytes.copy(name) {
            storedNames.append(.owned(bytes))
            nameHeapBytes += bytes.count
        } else {
            storedNames.append(.borrowed(name))
        }
        staticNames.append(isStatic)
        nameBytes += name.utf8.count
        elementKeys.append(key)
        last.append((0, 0, 0, 0, 0))
        seen.append(0)
        base.append(nil)
        return id
    }

    private mutating func sample(id: UInt32, q: Quantized) {
        let i = Int(id)
        if seen[i] == serial { return }
        let was = seen[i] != 0 && seen[i] == (serial &- 1)
        seen[i] = serial
        nextPresent.append(id)
        if ring.append(id: id, previous: was ? last[i] : nil, next: q) {
            last[i] = q
        }
    }

    public mutating func end(writerID: UInt64 = 0) {
        guard let open = openFrame else { return }
        openFrame = nil
        for id in present where seen[Int(id)] != serial {
            ring.append(id: id, mask: 0, deltas: RewindDeltaRing.empty)
        }
        guard let len = finishLength(from: open.start) else { return }
        swap(&present, &nextPresent)
        nextPresent.removeAll(keepingCapacity: true)
        pushFrame(open.t, byteCount: len)
        if !paused { phase = .synced(writerID, viewport) }
    }

    private mutating func finishLength(from start: Int) -> UInt32? {
        if let len = UInt32(exactly: ring.count - start) { return len }
        ring.truncate(to: start)
        nextPresent.removeAll(keepingCapacity: true)
        markNeedsResync()
        syncGauge()
        return nil
    }

    public mutating func markNeedsResync() {
        if !paused { phase = .needsSync }
    }

    public func canRecordUnchanged(writerID: UInt64, viewport: Vec2) -> Bool {
        paused || (phase == .synced(writerID, viewport) && frameCount > 0 && openFrame == nil)
    }

    /// Preserve the last full sample serial and presence set. The next
    /// changed frame can still encode a sparse mask against the same state.
    @discardableResult
    public mutating func recordUnchanged(writerID: UInt64, at time: Double, viewport: Vec2) -> Bool {
        if paused { return true }
        guard canRecordUnchanged(writerID: writerID, viewport: viewport) else { return false }
        self.viewport = viewport
        pushFrame(time, byteCount: 0)
        return true
    }

    /// A retained paint may update a small set of already-present slots.
    /// Verify every identity before changing even the first one so callers
    /// can safely fall back to a full scene walk on a missed lookup.
    mutating func recordSlotDeltas(
        writerID: UInt64, at time: Double, viewport: Vec2, deltas: [(UInt64, Quantized, Bool)], absent: [UInt64] = []
    ) -> Bool {
        recordStableSlotDeltas(writerID: writerID, at: time, viewport: viewport,
                               deltas: deltas.map { (.raw($0.0), $0.1, $0.2) }, absent: absent.map(RewindStableKey.raw))
    }

    internal func lookupPresentSlot(_ key: RewindStableKey) -> UInt32? {
        guard let id = sceneIDs[key], seen[Int(id)] == serial else { return nil }
        return id
    }

    mutating func recordStableSlotDeltas(
        writerID: UInt64, at time: Double, viewport: Vec2,
        deltas: [(RewindStableKey, Quantized, Bool)], absent: [RewindStableKey] = []
    ) -> Bool {
        if paused { return true }
        guard canRecordUnchanged(writerID: writerID, viewport: viewport) else { return false }
        for key in absent where lookupPresentSlot(key) != nil { return false }
        // Resolve every slot while holding the same writer lock. An exiting
        // and a remounted report can have the same path. In that case take a
        // fresh full sample before applying any deltas or scrubbing names.
        return withUnsafeTemporaryAllocation(of: UInt32.self, capacity: deltas.count) { ids in
            var seenIDs = Set<UInt32>()
            for i in deltas.indices {
                guard let id = lookupPresentSlot(deltas[i].0) else { return false }
                if deltas.count <= 32 {
                    for j in 0..<i where ids[j] == id { return false }
                } else if !seenIDs.insert(id).inserted { return false }
                ids[i] = id
            }
            self.viewport = viewport
            let start = ring.count
            for k in deltas.indices {
                let (_, q, secure) = deltas[k]
                let id = ids[k]
                let i = Int(id)
                if secure { scrubName(i) }
                if ring.append(id: id, previous: last[i], next: q) { last[i] = q }
            }
            guard let len = finishLength(from: start) else { return false }
            pushFrame(time, byteCount: len)
            return true
        }
    }

    private static func applied(_ deltas: Quantized, mask: UInt32, to previous: Quantized?) -> Quantized {
        var q = previous ?? RewindDeltaRing.empty
        for f in 0..<fields where mask & (1 << f) != 0 {
            let value = field(q, at: f) &+ field(deltas, at: f)
            setField(&q, at: f, value: value)
        }
        return q
    }

    @discardableResult
    private mutating func evictFront() -> Int {
        var disappeared = 0
        let n = Int(marks[0].byteCount)
        marks.popFirst(replacingWith: RewindPackedMark(deltaUS: 0, byteCount: 0))
        if n > 0 {
            if evictedNonemptyFrames < .max { evictedNonemptyFrames += 1 }
            ring.drain(length: n) { id, mask, deltas in
                let i = Int(id)
                if mask == 0 {
                    if base[i] != nil {
                        liveBaseCount -= 1
                        disappeared += 1
                    }
                    base[i] = nil
                } else {
                    if base[i] == nil { liveBaseCount += 1 }
                    base[i] = Self.applied(deltas, mask: mask, to: base[i])
                }
            }
        }
        if marks.isEmpty { clock = RewindFrameClock() }
        else { clock.popFront(next: &marks[0]) }
        return disappeared
    }

    private var budgetMinimumDead: Int { max(1, min(64, (storedNames.count + 3) / 4)) }

    private mutating func reclaimForBudget() {
        if compact(minimumDead: budgetMinimumDead) {
            updateCompactThreshold()
            lastTrimScan = (0, 0)
        }
        shrink(exact: false, budget: true)
    }

    /// Retain the newest frame even if that one frame exceeds the cap.
    /// Spare capacity is reclaimed before discarding retained history.
    private mutating func enforceHeapBudget() {
        guard heapBytes > maxBytes else { return }
        reclaimForBudget()
        var disappeared = 0
        var evicted = false
        while marks.count > 1 && heapBytes > maxBytes {
            // Equal-size churn adds as many baseline rows as it removes.
            // Count actual removals instead of the net change in live rows.
            disappeared += evictFront()
            evicted = true
            if disappeared >= budgetMinimumDead {
                disappeared = 0
                reclaimForBudget()
            } else if max(16, marks.count) * 2 < marks.capacity {
                marks.trimForBudget(minimum: 16)
                clock.trimForBudget()
                ring.trimForBudget()
            }
        }
        if evicted && heapBytes > maxBytes { reclaimForBudget() }
    }

    private mutating func pushFrame(_ time: Double, byteCount: UInt32) {
        let t = clock.sanitized(time, empty: marks.isEmpty)
        if !marks.isEmpty, t + 0.00001 < clock.lastTime {
            // A recording clock may restart. Fold the old sequence into the
            // base before installing the first mark in the new time domain.
            while !marks.isEmpty { evictFront() }
        }
        let dt = clock.push(t, empty: marks.isEmpty)
        marks.append(RewindPackedMark(deltaUS: dt, byteCount: byteCount))
        nextFrameIndex += 1
        while marks.count > 1 {
            let first = clock.baseTime
            let expired = t.isFinite && (!first.isFinite || first > t + 0.00001 || t - first > window)
            if !expired { break }
            evictFront()
        }
        enforceHeapBudget()
        if storedNames.count >= compactAt {
            compact(minimumDead: 1)
            updateCompactThreshold()
            shrink(exact: false)
        }
        syncGauge()
    }

    private mutating func updateCompactThreshold() {
        compactAt = max(2048, storedNames.count + storedNames.count / 2)
    }

    @discardableResult
    private mutating func compact(minimumDead: Int) -> Bool {
        guard deadSlotsUpperBound >= minimumDead else { return false }
        var kept = base.map { $0 != nil }
        for id in present { kept[Int(id)] = true }
        guard kept.lazy.filter({ !$0 }).prefix(minimumDead).count == minimumDead else { return false }
        do {
            var cursor = ring.cursor()
            for k in 0..<marks.count {
                cursor.decode(length: Int(marks[k].byteCount)) { id, _, _ in kept[Int(id)] = true }
            }
        }
        let indices = kept.indices.filter { kept[$0] }
        guard storedNames.count - indices.count >= minimumDead else { return false }
        var newID = [UInt32](repeating: .max, count: storedNames.count)
        for (new, old) in indices.enumerated() { newID[old] = UInt32(new) }
        storedNames = indices.map { storedNames[$0] }
        staticNames = indices.map { staticNames[$0] }
        elementKeys = indices.map { elementKeys[$0] }
        seen = indices.map { seen[$0] }
        last = indices.map { last[$0] }
        base = indices.map { base[$0] }
        nameBytes = storedNames.reduce(0) { $0 + $1.count }
        nameHeapBytes = storedNames.reduce(0) { $0 + $1.heapBytes }
        sceneIDs = sceneIDs.compactMapValues { old in kept[Int(old)] ? newID[Int(old)] : nil }
        present = present.map { newID[Int($0)] }
        ring.remap(newID, frames: &marks)
        return true
    }

    mutating func rest() {
        guard !paused, openFrame == nil else { return }
        compact(minimumDead: 1)
        updateCompactThreshold()
        lastTrimScan = (0, 0)
        shrink(exact: true)
        syncGauge()
    }

    public mutating func trimUnused() {
        guard !paused, openFrame == nil else { return }
        let total = storedNames.count
        let minDead = min(512, total >= 1024 ? (total + 3) / 4 : Int.max)
        if deadSlotsUpperBound >= minDead && lastTrimScan != (total, evictedNonemptyFrames) {
            if compact(minimumDead: minDead) {
                updateCompactThreshold()
                lastTrimScan = (0, 0)
            } else {
                // An unchanged mark cannot free any identity. Defer another
                // scan until an identity is added or a real delta is evicted.
                lastTrimScan = (total, evictedNonemptyFrames)
            }
        }
        shrink(exact: false)
        syncGauge()
    }

    private mutating func shrink(exact: Bool, budget: Bool = false) {
        func target(_ count: Int, _ minimum: Int, capacity: Int) -> Int? {
            if exact { return capacity > count ? count : nil }
            let base = max(minimum, count)
            let trigger = budget ? base * 2 : max(minimum, count + count / 2)
            guard capacity > trigger else { return nil }
            return budget ? base + base / 4 : max(minimum, count + count / 4)
        }
        func shrinkBuffer<T>(_ buffer: inout [T], minimum: Int = 32) {
            guard let capacity = target(buffer.count, minimum, capacity: buffer.capacity) else { return }
            var smaller: [T] = []
            smaller.reserveCapacity(capacity)
            smaller.append(contentsOf: buffer)
            buffer = smaller
        }
        func shrinkTable<Key>(_ table: inout [Key: UInt32]) {
            guard let capacity = target(table.count, 32, capacity: table.capacity) else { return }
            var smaller = [Key: UInt32](minimumCapacity: capacity)
            // Swift's native hash table rounds to a power of two.
            guard smaller.capacity < table.capacity else { return }
            for (key, id) in table { smaller[key] = id }
            table = smaller
        }
        if budget {
            marks.trimForBudget(minimum: 16)
            ring.trimForBudget()
            clock.trimForBudget()
        } else {
            marks.trim(minimum: 64, exact: exact)
            ring.trim(exact: exact)
            clock.trim(exact: exact)
        }
        shrinkTable(&sceneIDs)
        shrinkBuffer(&present)
        shrinkBuffer(&nextPresent, minimum: max(32, present.count))
        shrinkBuffer(&elementKeys)
        shrinkBuffer(&storedNames)
        shrinkBuffer(&staticNames)
        shrinkBuffer(&last)
        shrinkBuffer(&seen)
        shrinkBuffer(&base)
    }

    /// Logical recording size includes borrowed labels and live delta bytes.
    /// Eviction uses retained heap capacity (`heapBytes`) instead.
    public var bytes: Int {
        ring.count + frameCount * MemoryLayout<RewindPackedMark>.stride
            + clock.bytes + nameBytes + storedNames.count * (24 + 2 * 20 + 16 + 16 + 1)
    }

    public var heapBytes: Int {
        func storage<T>(_ buffer: [T]) -> Int { buffer.capacity * MemoryLayout<T>.stride }
        func storage<Key>(_ table: [Key: UInt32]) -> Int {
            let stride = MemoryLayout<Key>.stride + MemoryLayout<UInt32>.stride
            guard table.capacity != 0 else { return 0 }
            return max(2, table.capacity * 4 / 3) * (stride + 1) + 16
        }
        var total = nameHeapBytes + storage(storedNames) + storage(staticNames) + storage(elementKeys)
        total += storage(sceneIDs)
        total += ring.heapBytes + marks.heapBytes + clock.heapBytes + storage(base) + storage(seen)
        total += storage(last) + storage(present) + storage(nextPresent)
        return total
    }

    internal var gaugeBytes: Int64 { lease.bytes }

    private mutating func syncGauge() {
        if !isKnownUniquelyReferenced(&lease) { lease = .empty(gauge: Self.gauge) }
        lease.set(Int64(clamping: heapBytes))
    }

    public static func decode(_ slice: ArraySlice<UInt32>, _ body: (UInt32, UInt32, Quantized) -> Void) {
        var k = slice.startIndex
        while k < slice.endIndex {
            let head = slice[k]
            let id = head >> maskBits
            let mask = head & ((1 << maskBits) - 1)
            k = slice.index(after: k)
            var q: Quantized = (0, 0, 0, 0, 0)
            for f in 0..<fields where (mask & (1 << f)) != 0 {
                if k < slice.endIndex {
                    setField(&q, at: f, value: Int32(bitPattern: slice[k]))
                    k = slice.index(after: k)
                }
            }
            body(id, mask, q)
        }
    }

    public func toFrames() -> [RewindFrame] {
        RewindClip(frozen()).frames
    }
}

/// Ring-buffered frame/state recorder (`rune::rewind::Rewind`).
public final class RewindRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var tape: RewindTape
    public var windowSeconds: Double {
        get { lock.withLock { tape.window } }
        set { lock.withLock { tape.window = max(0, newValue) } }
    }
    public var maxBytes: Int {
        get { lock.withLock { tape.maxBytes } }
        set { lock.withLock { tape.maxBytes = max(0, newValue) } }
    }
    public var viewport: Vec2 { lock.withLock { tape.viewport } }
    public var isPaused: Bool { lock.withLock { tape.paused } }

    public static let defaultMaxBytes = 2 << 20
    public static let defaultWindowSeconds: Double = 30

    public init(windowSeconds: Double = RewindRecorder.defaultWindowSeconds,
                maxBytes: Int = RewindRecorder.defaultMaxBytes) {
        self.tape = RewindTape(window: windowSeconds, maxBytes: maxBytes)
    }

    public static func newPrivacySafe() -> RewindRecorder { RewindRecorder().privacySafe(true) }

    public var isPrivacySafe: Bool { lock.withLock { tape.privacySafe } }

    @discardableResult
    public func privacySafe(_ enabled: Bool) -> Self {
        lock.withLock { tape.privacySafe = enabled }
        return self
    }

    public func snapshotClip() -> RewindClip {
        let snapshot = lock.withLock { tape }
        return RewindClip(snapshot.frozen())
    }

    public func markNeedsResync() { lock.withLock { tape.markNeedsResync() } }

    public func canRecordUnchanged(writerID: UInt64, viewport: Vec2) -> Bool {
        lock.withLock { tape.canRecordUnchanged(writerID: writerID, viewport: viewport) }
    }

    @discardableResult
    public func recordUnchanged(writerID: UInt64, at time: Double, viewport: Vec2) -> Bool {
        lock.withLock { tape.recordUnchanged(writerID: writerID, at: time, viewport: viewport) }
    }

    internal func recordStableSlotDeltas(
        writerID: UInt64, at time: Double, viewport: Vec2,
        deltas: [(RewindStableKey, RewindTape.Quantized, Bool)], absent: [RewindStableKey] = []
    ) -> Bool {
        lock.withLock {
            tape.recordStableSlotDeltas(writerID: writerID, at: time, viewport: viewport,
                                         deltas: deltas, absent: absent)
        }
    }
    public var heapBytes: Int { lock.withLock { tape.heapBytes } }
    public func trimUnused() { lock.withLock { tape.trimUnused() } }

    /// Builder-style window duration (`Rewind::seconds`).
    @discardableResult
    public func seconds(_ s: Double) -> Self {
        lock.withLock { tape.window = max(0, s) }
        return self
    }

    /// Builder-style memory budget (`Rewind::max_bytes`).
    @discardableResult
    public func maxBytes(_ bytes: Int) -> Self {
        lock.withLock { tape.maxBytes = max(0, bytes) }
        return self
    }

    public func setViewport(_ viewport: Vec2) {
        lock.withLock { tape.viewport = viewport }
    }

    public var frameCount: Int { lock.withLock { tape.frameCount } }

    /// Estimated byte size matching upstream `Rewind::bytes` (`Tape::bytes`).
    public var estimatedBytes: Int { lock.withLock { tape.bytes } }

    /// Records the presented elements directly into the tape. Frozen recordings skip the inspection.
    internal func recordFrame(at timeSeconds: Double, viewport: Vec2, writerID: UInt64 = 0,
                              sample: (inout RewindTape) -> Void) {
        lock.withLock {
            guard !tape.paused else { return }
            tape.begin(at: timeSeconds, viewport: viewport)
            sample(&tape)
            tape.end(writerID: writerID)
        }
    }

    public func recordFrame(at timeSeconds: Double, elements: [RewindElementSnapshot]) {
        lock.withLock {
            guard !tape.paused else { return }
            tape.begin(at: timeSeconds, viewport: tape.viewport)
            for el in elements {
                let q = RewindTape.quantize(rect: el.rect, opacity: el.opacity)
                if let nodeID = el.nodeID { tape.sample(nodeID: nodeID, name: el.key, q: q) }
                else { tape.sample(key: el.key, q: q) }
            }
            tape.end()
        }
    }

    public func freeze() -> RewindClip {
        let snapshot = lock.withLock {
            tape.paused = true
            return tape
        }
        return RewindClip(snapshot.frozen())
    }

    func rest() {
        lock.withLock { tape.rest() }
    }

    public func resume() {
        lock.withLock { tape.paused = false }
    }
}

/// Interactive scrubber over a frozen `RewindClip` (`rune::rewind::Scrub`).
public final class RewindScrubber: @unchecked Sendable {
    public private(set) var isOpen: Bool = false
    public private(set) var clip: RewindClip?
    public private(set) var currentFrameIndex: Int = 0
    public var selectionStartFrame: Int = 0
    public var selectionEndFrame: Int = 0
    var heldRecorder: RewindRecorder?
    var anchorFrame: Int?
    public var pickedId: UInt32?
    public var noteEdit = TextEdit("")

    public init() {}

    public func open(_ recorder: RewindRecorder) {
        if let prevHeld = heldRecorder, prevHeld !== recorder {
            prevHeld.resume()
        }
        let frozen = recorder.freeze()
        showClip(frozen, holding: recorder)
    }

    /// Shows `clip` while keeping any previously frozen recorder paused until `close()` (`Scrub::show`).
    public func show(_ clip: RewindClip) {
        showClip(clip, holding: heldRecorder)
    }

    private func showClip(_ clip: RewindClip, holding recorder: RewindRecorder?) {
        self.heldRecorder = recorder
        self.clip = clip
        self.isOpen = true
        let last = max(0, clip.len - 1)
        let activeFrame: Int
        if clip.activity(last) > 0 {
            activeFrame = last
        } else {
            activeFrame = clip.nextActive(from: last, step: -1) ?? last
        }
        self.currentFrameIndex = activeFrame
        self.anchorFrame = nil
        self.pickedId = nil
        self.noteEdit = TextEdit("")
        self.selectionStartFrame = activeFrame
        self.selectionEndFrame = activeFrame
    }

    public func close(resuming recorder: RewindRecorder? = nil) {
        let held = heldRecorder
        self.heldRecorder = nil
        self.isOpen = false
        self.clip = nil
        self.anchorFrame = nil
        self.pickedId = nil
        held?.resume()
        if recorder !== held { recorder?.resume() }
    }

    public var currentFrame: RewindFrame? {
        clip?.recordedFrame(currentFrameIndex)
    }

    public func seek(toFrame index: Int) {
        seek(index, extend: false)
    }

    /// Shows frame `index`; with `extend == true`, grows the selection from the anchor (`Scrub::seek`).
    public func seek(_ index: Int, extend: Bool) {
        guard let clip, !clip.isEmpty else { return }
        let clamped = min(max(0, index), clip.len - 1)
        if extend {
            if anchorFrame == nil { anchorFrame = currentFrameIndex }
        } else {
            anchorFrame = nil
        }
        currentFrameIndex = clamped
        let a = anchorFrame ?? clamped
        selectionStartFrame = min(a, clamped)
        selectionEndFrame = max(a, clamped)
    }

    public func seek(toFraction fraction: Double) {
        guard let clip, !clip.isEmpty else { return }
        let f = fraction.clamped(to: 0...1)
        let idx = Int((f * Double(clip.len - 1)).rounded())
        seek(toFrame: idx)
    }

    public func stepForward() {
        seek(toFrame: currentFrameIndex + 1)
    }

    public func stepBackward() {
        seek(toFrame: currentFrameIndex - 1)
    }
}

// MARK: - 4. Hot Reload Watcher & ColdBox

/// Watches files and directories for edits, replacements, and removal (`rune::hot`).
public final class HotWatcher: @unchecked Sendable {
    private let lock = NSLock()
    private var watchers: [HotFileWatcher] = []

    public init() {}

    deinit {
        stop()
    }

    public func watch(path: URL, onChange: @escaping @Sendable (URL) -> Void) -> Bool {
        #if os(WASI)
        let _ = (path, onChange)
        return false
        #else
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path.path, isDirectory: &isDir) else {
            return false
        }
        let targetURL = path
        let watchDir = isDir.boolValue
        guard let watcher = try? HotFileWatcher(
            roots: [path],
            options: HotFileWatcher.Options(extensions: nil, debounceMs: 15),
            onChange: { events in
                if let first = events.first {
                    onChange(watchDir ? first.url : targetURL)
                } else {
                    onChange(targetURL)
                }
            }
        ) else {
            return false
        }
        lock.withLock {
            watchers.append(watcher)
        }
        watcher.start()
        return true
        #endif
    }

    public func stop() {
        let toStop = lock.withLock { () -> [HotFileWatcher] in
            let current = watchers
            watchers.removeAll()
            return current
        }
        for w in toStop {
            w.stop()
        }
    }
}

/// Copy-on-write lazy storage box (`rune::cold::Cold<T>`).
public struct ColdBox<T: Sendable>: Sendable {
    private final class Storage: @unchecked Sendable {
        var value: T
        init(_ value: T) { self.value = value }
    }

    private var storage: Storage?
    private let defaultValue: @Sendable () -> T

    public init(defaultValue: @escaping @Sendable () -> T) {
        self.defaultValue = defaultValue
    }

    public init(_ value: T, defaultValue: @escaping @Sendable () -> T) {
        self.storage = Storage(value)
        self.defaultValue = defaultValue
    }

    public static func fromOwned(_ value: T, defaultValue: @escaping @Sendable () -> T) -> Self {
        Self(value, defaultValue: defaultValue)
    }

    public var isEmpty: Bool { storage == nil }
    public func get() -> T? { storage?.value }
    public consuming func intoOwned() -> T { value }
    public static func ptrEq(_ lhs: Self, _ rhs: Self) -> Bool { lhs.storage === rhs.storage }

    /// Diagnostic only. Optimizer and call-site temporaries may retain a box
    /// during a read. Mutation uses isKnownUniquelyReferenced independently.
    public var strongCount: Int {
        guard storage != nil else { return 0 }
        return max(1, Int(_getRetainCount(storage!)) - 1)
    }

    public var value: T {
        get { storage?.value ?? defaultValue() }
        _modify {
            ensureUnique()
            yield &storage!.value
        }
    }

    @discardableResult
    public mutating func mutateIfPresent(_ body: (inout T) -> Void) -> Bool {
        guard storage != nil else { return false }
        mutate(body)
        return true
    }

    public mutating func mutate(_ body: (inout T) -> Void) {
        ensureUnique()
        body(&storage!.value)
    }

    private mutating func ensureUnique() {
        if storage == nil {
            storage = Storage(defaultValue())
        } else if !isKnownUniquelyReferenced(&storage) {
            storage = Storage(storage!.value)
        }
    }
}

public typealias Cold<Value: Sendable> = ColdBox<Value>

/// A single-pointer box whose value is copied lazily on the first write
/// to a shared copy. Useful in memoized views where most fields are read.
public struct SharedBox<Value> {
    private final class Storage {
        var value: Value
        init(_ value: Value) { self.value = value }
    }
    private var storage: Storage

    public init(_ value: Value) { storage = Storage(value) }

    public static func ptrEq(_ lhs: Self, _ rhs: Self) -> Bool { lhs.storage === rhs.storage }

    /// Diagnostic only. Temporary Swift references can affect this count.
    public var strongCount: Int { max(1, Int(_getRetainCount(storage)) - 1) }

    public consuming func intoInner() -> Value { storage.value }

    public var value: Value {
        get { storage.value }
        _modify {
            if !isKnownUniquelyReferenced(&storage) { storage = Storage(storage.value) }
            yield &storage.value
        }
    }
}

extension SharedBox: @unchecked Sendable where Value: Sendable {}

private extension NSLock {
    func withLock<T>(_ body: () -> T) -> T {
        lock()
        defer { unlock() }
        return body()
    }
}

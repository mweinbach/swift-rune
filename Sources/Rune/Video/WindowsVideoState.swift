import Foundation

/// Explicit, platform-independent Windows video decoder & inbox state machines
/// (`crates/rune-media/src/video/windows/state.rs` & `inbox.rs`, `r482`, `#1547`, `#1551`,
/// `#1558`, `#1563`, `#1571`, `#1572`, `#1580`, `#1733`, `#1770`).
///
/// Kept free of Win32 / Media Foundation imports so every transition runs in tests on all hosts.
public enum WindowsVideoState {
    /// Media Foundation's SDR NV12 pictures are display-referred. Match the G22
    /// DirectComposition layer when the same picture goes through a shader or CPU reader.
    public static func mfPictureColor(matrix: SurfaceMatrix) -> SurfaceColorInfo {
        SurfaceColorInfo(matrix: matrix, transfer: .srgb)
    }

    public static let layerLeadSeconds: Double = 0.002
    public static let soundBurst: UInt32 = 8
    public static let muteMarginSeconds: Double = 0.1
    public static let layerStarvedSeconds: Double = 0.25
    /// Consecutive sample-less `ReadSample` iterations before still/thumbnail decoding stops (`3462ac124`).
    public static let maxEmptyStillReads: Int = 64
    /// Startup timeout for opening Windows WASAPI playback streams (`3462ac124`).
    public static let wasapiStartupTimeoutSeconds: Double = 0.75

    /// Playback clock anchor relating monotonic time `at` (seconds) to media position `pos` at `rate` (`3462ac124`).
    public struct Anchor: Sendable, Equatable {
        /// Maximum delta in seconds representable without overflowing nanosecond `Int64` clocks (~292 years).
        public static let maxDeltaSeconds: Double = 9_223_372_036.0

        public var at: Double
        public var pos: Double
        public var rate: Double

        public init(at: Double, pos: Double, rate: Double) {
            self.at = at
            self.pos = pos
            self.rate = rate
        }

        /// Media position at monotonic instant `t`.
        public func position(at t: Double) -> Double {
            if t >= at {
                return pos + (t - at) * rate
            } else {
                return pos - (at - t) * rate
            }
        }

        /// Monotonic instant when the clock reaches `targetPos`; returns `at` on non-positive/non-finite
        /// rates or deltas that would overflow monotonic clock arithmetic (`3462ac124`).
        public func when(_ targetPos: Double) -> Double {
            guard rate > 0.0 && rate.isFinite else { return at }
            let d = (targetPos - pos) / rate
            guard d.isFinite && abs(d) <= Self.maxDeltaSeconds else { return at }
            let target = at + d
            return target.isFinite ? target : at
        }
    }

    /// Clamps an `MF_MT_MINIMUM_DISPLAY_APERTURE` box `(offsetX, offsetY, width, height)` inside
    /// `coded` (`>= 2 x 2`), keeping all four coordinates even and at least `2 x 2` (`3462ac124`).
    public static func clampAperture(
        coded: (UInt32, UInt32),
        offsetX: Int16,
        offsetY: Int16,
        width: Int32,
        height: Int32
    ) -> (UInt32, UInt32, UInt32, UInt32) {
        if width <= 0 || height <= 0 {
            return (0, 0, max(coded.0 & ~1, 2), max(coded.1 & ~1, 2))
        }
        let maxX = coded.0 > 2 ? coded.0 - 2 : 0
        let maxY = coded.1 > 2 ? coded.1 - 2 : 0
        let x = min(UInt32(max(offsetX, 0)), maxX) & ~1
        let y = min(UInt32(max(offsetY, 0)), maxY) & ~1
        let remW = coded.0 >= x ? coded.0 - x : 0
        let remH = coded.1 >= y ? coded.1 - y : 0
        let w = max(min(UInt32(width), remW) & ~1, 2)
        let h = max(min(UInt32(height), remH) & ~1, 2)
        return (x, y, w, h)
    }

    /// Validates NV12 plane pitch and byte length against `crop` (`(x, y, w, h)`), returning the
    /// luma plane row count (`uv` starts at `rows * pitch`) when every luma and chroma row slice
    /// lies within `avail` bytes from scanline 0 (`3462ac124`).
    public static func nv12LumaRows(
        pitch: Int32,
        avail: Int,
        codedHeight: UInt32,
        crop: (UInt32, UInt32, UInt32, UInt32)
    ) -> Int? {
        guard pitch > 0, avail >= 0 else { return nil }
        let p = Int(pitch)
        guard let x = Int(exactly: crop.0), let y = Int(exactly: crop.1),
              let w = Int(exactly: crop.2), let h = Int(exactly: crop.3),
              let coded = Int(exactly: codedHeight) else { return nil }
        if w < 2 || h < 2 || ((x | y | w | h) & 1) != 0 {
            return nil
        }
        let (xEnd, xOv) = x.addingReportingOverflow(w)
        if xOv || xEnd > p {
            return nil
        }
        let (yEnd, yOv) = y.addingReportingOverflow(h)
        if yOv {
            return nil
        }
        let (avail2, aOv) = UInt64(avail).multipliedReportingOverflow(by: 2)
        let (pitch3, pOv) = UInt64(p).multipliedReportingOverflow(by: 3)
        let inferred: Int
        if aOv || pOv || pitch3 == 0 {
            inferred = 0
        } else {
            inferred = Int(min(avail2 / pitch3, UInt64(Int.max)))
        }
        let rows: Int = (inferred == 0) ? max(coded, yEnd) : max(inferred, yEnd)
        let (totalRows, trOv) = rows.addingReportingOverflow(yEnd / 2)
        if trOv { return nil }
        let (neededBytes, nbOv) = totalRows.multipliedReportingOverflow(by: p)
        if nbOv || neededBytes > avail { return nil }
        return rows
    }

    public struct LayerSize: Sendable, Equatable, Hashable {
        public var width: UInt32
        public var height: UInt32
        public init(_ width: UInt32, _ height: UInt32) {
            self.width = width
            self.height = height
        }
    }

    public struct PresentedMark: Sendable, Equatable {
        public var pts: Double
        public var generation: UInt32
        public init(pts: Double, generation: UInt32) {
            self.pts = pts
            self.generation = generation
        }
    }

    public struct ShownMark: Sendable, Equatable {
        public var size: LayerSize
        public var generation: UInt32
        public init(size: LayerSize, generation: UInt32) {
            self.size = size
            self.generation = generation
        }
    }

    public enum LayerChannel<S: Sendable & Equatable>: Sendable, Equatable {
        case off(lastPresented: PresentedMark?)
        case requested(ask: LayerSize, lastPresented: PresentedMark?)
        case active(ask: LayerSize?, surface: S, shown: ShownMark?, lastPresented: PresentedMark?)
        case refused(lastPresented: PresentedMark?)

        public static var initial: LayerChannel<S> { .off(lastPresented: nil) }

        public var lastPresented: PresentedMark? {
            switch self {
            case .off(let p), .requested(_, let p), .active(_, _, _, let p), .refused(let p):
                return p
            }
        }

        public func status(running: Bool, generation: UInt32) -> LayerQuery<S> {
            switch self {
            case .off, .requested:
                return LayerQuery(surface: nil, showing: false, refused: false)
            case .active(let ask, let surface, let shown, _):
                let isShowing = running && ask != nil && shown == ShownMark(size: ask!, generation: generation)
                return LayerQuery(surface: surface, showing: isShowing, refused: false)
            case .refused:
                return LayerQuery(surface: nil, showing: false, refused: true)
            }
        }

        public func isShowing(size: LayerSize, generation: UInt32) -> Bool {
            if case .active(let ask?, _, let shown?, _) = self {
                return ask == size && shown == ShownMark(size: size, generation: generation)
            }
            return false
        }

        public func presented(generation: UInt32) -> Double? {
            guard let mark = lastPresented, mark.generation == generation else { return nil }
            return mark.pts
        }

        public var ask: LayerSize? {
            switch self {
            case .requested(let ask, _): return ask
            case .active(let ask, _, _, _): return ask
            case .off, .refused: return nil
            }
        }

        public var wantsPresent: Bool {
            if case .active(let ask, _, _, _) = self { return ask != nil }
            return false
        }

        public func followAction(hasLayer: Bool) -> LayerAction {
            switch (ask, hasLayer) {
            case (let size?, false): return .create(size)
            case (let size?, true): return .resize(size)
            case (nil, true): return .destroy
            case (nil, false): return .none
            }
        }
    }

    public struct LayerQuery<S: Sendable & Equatable>: Sendable, Equatable {
        public var surface: S?
        public var showing: Bool
        public var refused: Bool
        public init(surface: S?, showing: Bool, refused: Bool) {
            self.surface = surface
            self.showing = showing
            self.refused = refused
        }
    }

    public enum LayerAction: Sendable, Equatable {
        case none
        case create(LayerSize)
        case resize(LayerSize)
        case destroy
    }

    public enum LayerEvent<S: Sendable & Equatable>: Sendable, Equatable {
        case ask(LayerSize?)
        case attach(S)
        case detach
        case notePresented(pts: Double, generation: UInt32)
        case markShown(size: LayerSize, generation: UInt32)
        case refuse
        case flush
    }

    public enum LayerEffect: Sendable, Equatable {
        case pokeDecoder
    }

    @discardableResult
    public static func stepLayer<S: Sendable & Equatable>(
        _ state: inout LayerChannel<S>,
        _ event: LayerEvent<S>
    ) -> [LayerEffect] {
        switch (state, event) {
        case (.off(let p), .ask(nil)):
            state = .off(lastPresented: p)
            return []
        case (.off(let p), .ask(let ask?)):
            state = .requested(ask: ask, lastPresented: p)
            return [.pokeDecoder]
        case (.requested(_, let p), .ask(nil)):
            state = .off(lastPresented: p)
            return [.pokeDecoder]
        case (.requested(let cur, let p), .ask(let next?)):
            if cur == next { return [] }
            state = .requested(ask: next, lastPresented: p)
            return [.pokeDecoder]
        case (.active(let cur, let surface, let shown, let p), .ask(let next)):
            if cur == next { return [] }
            state = .active(ask: next, surface: surface, shown: shown, lastPresented: p)
            return [.pokeDecoder]
        case (.refused, .ask):
            return []

        case (.requested(let ask, let p), .attach(let surface)):
            state = .active(ask: ask, surface: surface, shown: nil, lastPresented: p)
            return []
        case (.active(let ask, _, _, let p), .attach(let surface)):
            state = .active(ask: ask, surface: surface, shown: nil, lastPresented: p)
            return []
        case (.off, .attach), (.refused, .attach):
            return []

        case (.active(_, _, _, let p), .detach):
            state = .off(lastPresented: p)
            return []
        case (.off, .detach), (.requested, .detach), (.refused, .detach):
            return []

        case (.off, .notePresented(let pts, let gen)):
            state = .off(lastPresented: PresentedMark(pts: pts, generation: gen))
            return []
        case (.requested(let ask, _), .notePresented(let pts, let gen)):
            state = .requested(ask: ask, lastPresented: PresentedMark(pts: pts, generation: gen))
            return []
        case (.active(let ask, let s, let shown, _), .notePresented(let pts, let gen)):
            state = .active(ask: ask, surface: s, shown: shown, lastPresented: PresentedMark(pts: pts, generation: gen))
            return []
        case (.refused, .notePresented):
            return []

        case (.active(let ask, let s, _, let p), .markShown(let size, let gen)):
            state = .active(ask: ask, surface: s, shown: ShownMark(size: size, generation: gen), lastPresented: p)
            return []
        case (.off, .markShown), (.requested, .markShown), (.refused, .markShown):
            return []

        case (let now, .refuse):
            state = .refused(lastPresented: now.lastPresented)
            return []

        case (.off, .flush):
            state = .off(lastPresented: nil)
            return []
        case (.requested(let ask, _), .flush):
            state = .requested(ask: ask, lastPresented: nil)
            return []
        case (.active(let ask, let s, _, _), .flush):
            state = .active(ask: ask, surface: s, shown: nil, lastPresented: nil)
            return []
        case (.refused, .flush):
            state = .refused(lastPresented: nil)
            return []
        }
    }

    // MARK: - EOS Phase

    public enum EosPhase: Sendable, Equatable {
        case open
        case videoEnded(generation: UInt32)
        case ended(generation: UInt32, audioEnd: Double?)

        public func isEnded(generation: UInt32) -> Bool {
            if case .ended(let g, _) = self { return g == generation }
            return false
        }

        public func isVideoEnded(generation: UInt32) -> Bool {
            switch self {
            case .videoEnded(let g), .ended(let g, _): return g == generation
            case .open: return false
            }
        }

        public func audioEnd(generation: UInt32) -> Double? {
            if case .ended(let g, let end) = self, g == generation { return end }
            return nil
        }
    }

    public enum EosEvent: Sendable, Equatable {
        case videoEnded(generation: UInt32)
        case clipEnded(generation: UInt32, audioEnd: Double?)
        case audioMuted(generation: UInt32)
        case reset
    }

    public enum EosEffect: Sendable, Equatable {
        case wakeUi
    }

    @discardableResult
    public static func stepEos(_ state: inout EosPhase, _ event: EosEvent) -> [EosEffect] {
        switch (state, event) {
        case (_, .reset):
            state = .open
            return []
        case (.ended(let g, _), .videoEnded(let gen)) where g == gen:
            return []
        case (_, .videoEnded(let gen)):
            state = .videoEnded(generation: gen)
            return []
        case (_, .clipEnded(let gen, let audioEnd)):
            state = .ended(generation: gen, audioEnd: audioEnd)
            return []
        case (.ended(let g, .some), .audioMuted(let gen)) where g == gen:
            state = .ended(generation: g, audioEnd: nil)
            return [.wakeUi]
        case (_, .audioMuted):
            return []
        }
    }

    // MARK: - StreamTrack, Landing, AudioSkip, Scheduling

    public enum StreamTrack: Sendable, Equatable {
        case absent
        case open(index: UInt32)
        case ended(index: UInt32)

        public static func fromIndex(_ index: UInt32?) -> StreamTrack {
            index.map { .open(index: $0) } ?? .absent
        }

        public var index: UInt32? {
            switch self {
            case .absent: return nil
            case .open(let i), .ended(let i): return i
            }
        }

        public var isPresent: Bool { self != .absent }
        public var isOpen: Bool { if case .open = self { return true }; return false }
        public var isEnded: Bool { if case .ended = self { return true }; return false }

        public func matchesStream(_ stream: UInt32) -> Bool {
            index == stream
        }

        public mutating func markEnded() {
            if case .open(let i) = self { self = .ended(index: i) }
        }

        public mutating func reopen() {
            if case .ended(let i) = self { self = .open(index: i) }
        }
    }

    /// Exact vs. keyframe seek landing state machine (`#1558`, `#1940`, `r482`).
    public enum Landing: Sendable, Equatable {
        case keyframe
        case seeking(target: Double, passed: Double?)
        case retryLast(target: Double)
        case landed(skipBefore: Double?)

        public static func forSeek(target: Double, exact: Bool) -> Landing {
            exact ? .seeking(target: target, passed: nil) : .keyframe
        }

        public var isLanded: Bool {
            if case .landed = self { return true }
            return false
        }

        public var skipBefore: Double? {
            switch self {
            case .keyframe: return nil
            case .seeking(let t, _), .retryLast(let t): return t
            case .landed(let s): return s
            }
        }

        public mutating func keeps(time: Double, frame: Double) -> Bool {
            switch self {
            case .keyframe:
                self = .landed(skipBefore: nil)
                return true
            case .seeking(let t, let passed):
                if time + frame * 0.5 >= t {
                    self = .landed(skipBefore: t)
                    return true
                }
                self = .seeking(target: t, passed: passed.map { max($0, time) } ?? time)
                return false
            case .retryLast(let t):
                if time + frame * 0.5 >= t {
                    self = .landed(skipBefore: t)
                    return true
                }
                return false
            case .landed(let skipBefore):
                return skipBefore.map { time + frame * 0.5 >= $0 } ?? true
            }
        }

        public mutating func ended() -> Double? {
            if case .seeking(_, let last?) = self {
                self = .retryLast(target: last)
                return last
            }
            return nil
        }
    }

    public enum AudioSkip: Sendable, Equatable {
        case awaitKeyframe
        case before(Double)

        public static func forSeek(target: Double, exact: Bool, hasVideo: Bool) -> AudioSkip {
            (exact || !hasVideo) ? .before(target) : .awaitKeyframe
        }

        public mutating func onVideoKept(pts: Double) {
            if case .awaitKeyframe = self { self = .before(pts) }
        }

        public mutating func advanceTo(_ clockPos: Double) {
            switch self {
            case .awaitKeyframe: self = .before(clockPos)
            case .before(let cur): self = .before(max(cur, clockPos))
            }
        }

        public var pushThreshold: Double {
            switch self {
            case .awaitKeyframe: return -.infinity
            case .before(let t): return t
            }
        }
    }

    public enum DecodeStream: Sendable, Equatable {
        case sound
        case picture
    }

    public static func nextRead(sound: Bool, picture: Bool, landed: Bool, burst: UInt32) -> DecodeStream? {
        switch (sound, picture) {
        case (false, false): return nil
        case (true, false): return .sound
        case (false, true): return .picture
        case (true, true): return (!landed || burst >= soundBurst) ? .picture : .sound
        }
    }

    public static func mutedAudioTarget(
        clockPos: Double?,
        front: Double?,
        frame: Double,
        layered: Bool,
        hasVideo: Bool
    ) -> Double? {
        let videoPos = front.map { layered ? $0 : max(0.0, $0 - frame) }
        let pos: Double?
        switch (clockPos, videoPos) {
        case (let c?, let v?): pos = min(c, v)
        case (nil, let v?): pos = v
        case (let c?, nil) where !hasVideo: pos = c
        default: pos = nil
        }
        return pos.map { $0 - muteMarginSeconds }
    }

    public static func mutedAudioWant(audioPts: Double?, epoch: Double, target: Double?) -> Bool {
        guard let target else { return false }
        return (audioPts ?? epoch) < target
    }

    public static func clipDone(video: StreamTrack, audio: StreamTrack, outputOpen: Bool) -> Bool {
        !video.isOpen && (!audio.isOpen || (video.isPresent && !outputOpen))
    }

    public static func nextLoopEpoch(epoch: Double, duration: Double, audioEnd: Double?) -> Double {
        let base = epoch + duration
        return audioEnd.map { max(base, $0) } ?? base
    }

    public static func drainEnd(epoch: Double, duration: Double, videoEnd: Double?, audioEnd: Double?) -> Double? {
        let candidates = [duration > 0 ? (epoch + duration) : nil, videoEnd, audioEnd].compactMap { $0 }
        return candidates.max()
    }

    /// Re-read the current anchor before presenting. A different playback
    /// rate invalidates the previous due time, while a drift nudge shifts it.
    public static func layerDue(initial: Anchor, current: Anchor?, pts: Double) -> Double? {
        guard let current, current.rate == initial.rate else { return nil }
        let due = current.when(pts)
        return due >= layerLeadSeconds ? due - layerLeadSeconds : due
    }

    public static func superseded(pos: Double, pts: Double, frame: Double, sinceLastPresentSeconds: Double?) -> Bool {
        guard pos >= pts + frame, let since = sinceLastPresentSeconds else { return false }
        return since < layerStarvedSeconds
    }

    // MARK: - Inbox & Off-Lock Seek Landing (`inbox.rs`, `#1547`, `#1551`, `#1563`)

    public struct SeekAsk: Sendable, Equatable {
        public var to: Double
        public var generation: UInt32
        public var exact: Bool
        public init(to: Double, generation: UInt32, exact: Bool = true) {
            self.to = to
            self.generation = generation
            self.exact = exact
        }
    }

    public enum Pick: Sendable, Equatable {
        case first
        case due(Double)
        case hold
    }

    public struct DecodedItem<Payload: Sendable>: Sendable {
        public var generation: UInt32
        public var pts: Double
        public var payload: Payload
        public init(generation: UInt32, pts: Double, payload: Payload) {
            self.generation = generation
            self.pts = pts
            self.payload = payload
        }
    }

    public struct Inbox<Payload: Sendable, SurfaceHandle: Sendable & Equatable>: Sendable {
        public var seek: SeekAsk? = nil
        public var looping: Bool = false
        public var sound: Float? = nil
        public var stop: Bool = false
        public var touchedAt: Double? = nil
        public var frames: [DecodedItem<Payload>] = []
        public var eos: EosPhase = .open
        public var unread: [DecodedItem<Payload>] = []
        public var layer: LayerChannel<SurfaceHandle> = .initial

        public init() {}

        public mutating func take(generation: UInt32, pick: Pick) -> DecodedItem<Payload>? {
            while let first = frames.first, first.generation != generation {
                unread.append(frames.removeFirst())
            }
            switch pick {
            case .first:
                return frames.isEmpty ? nil : frames.removeFirst()
            case .due(let pos):
                var newest: DecodedItem<Payload>? = nil
                while let first = frames.first, first.pts <= pos {
                    if let prev = newest { unread.append(prev) }
                    newest = frames.removeFirst()
                }
                return newest
            case .hold:
                return nil
            }
        }

        public mutating func flush() {
            unread.append(contentsOf: frames)
            frames.removeAll(keepingCapacity: true)
            stepEos(&eos, .reset)
            stepLayer(&layer, .flush)
        }

        @discardableResult
        public mutating func push(_ decoded: DecodedItem<Payload>) -> Bool {
            let wasEmpty = frames.isEmpty
            frames.append(decoded)
            return wasEmpty
        }

        public mutating func keepNewest() {
            let older = max(0, frames.count - 1)
            if older > 0 {
                unread.append(contentsOf: frames.prefix(older))
                frames.removeFirst(older)
            }
        }

        public mutating func pushPresented(_ decoded: DecodedItem<Payload>, now: Double) {
            stepLayer(&layer, .notePresented(pts: decoded.pts, generation: decoded.generation))
            push(decoded)
            keepNewest()
            touchedAt = now
        }

        public func presented(generation: UInt32) -> Double? {
            layer.presented(generation: generation)
        }
    }

    /// Synchronized pipe allowing `landSeeks` to unlock the inbox while running the slow seek (`#1563`).
    public final class Pipe<Payload: Sendable, SurfaceHandle: Sendable & Equatable>: @unchecked Sendable {
        private let condition = NSCondition()
        private var inbox: Inbox<Payload, SurfaceHandle>

        public init(inbox: Inbox<Payload, SurfaceHandle> = Inbox()) {
            self.inbox = inbox
        }

        public func withInbox<R>(_ body: (inout Inbox<Payload, SurfaceHandle>) -> R) -> R {
            condition.lock()
            defer { condition.unlock() }
            return body(&inbox)
        }

        public func poke() {
            condition.lock()
            condition.broadcast()
            condition.unlock()
        }

        /// Lands pending seeks strictly off the inbox lock so UI frames never stall behind seeks (`#1563`).
        /// Examine the condition under the same lock used by the producer.
        /// Return false on timeout so polling a stalled decoder remains bounded.
        @discardableResult
        public func wait(patience: TimeInterval, while waiting: (Inbox<Payload, SurfaceHandle>) -> Bool) -> Bool {
            condition.lock()
            defer { condition.unlock() }
            #if os(WASI)
            return !waiting(inbox)
            #else
            let delay = patience.isFinite ? max(0, patience) : 0
            let deadline = Date(timeIntervalSinceNow: delay)
            while waiting(inbox) {
                if !condition.wait(until: deadline) { return !waiting(inbox) }
            }
            return true
            #endif
        }

        public func landSeeks(_ seekFn: (SeekAsk) throws -> Void) rethrows {
            while true {
                let ask: SeekAsk? = {
                    condition.lock()
                    defer { condition.unlock() }
                    guard let next = inbox.seek else { return nil }
                    inbox.seek = nil
                    inbox.flush()
                    return next
                }()
                guard let ask else { return }
                try seekFn(ask)
            }
        }
    }
}

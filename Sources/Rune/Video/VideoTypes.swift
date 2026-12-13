import Foundation

/// Fallback seconds per frame for internal snapping when a stream reports no positive rate (`DEFAULT_FRAME`).
public let VIDEO_DEFAULT_FRAME: Double = 1.0 / 30.0

/// Source location for a `Player` (`rune::video::MediaSource`).
public enum MediaSource: Sendable, Hashable {
    case file(URL)
    case url(URL)
    case stream(MediaStream)

    public var locationURL: URL {
        switch self {
        case .file(let u), .url(let u): return u
        case .stream(let stream): return stream.url
        }
    }

    public var isStream: Bool {
        if case .stream = self { return true }
        return false
    }

    public var isFile: Bool {
        if case .file = self { return true }
        return locationURL.isFileURL
    }

    public static func parse(_ pathOrUrl: String) -> MediaSource {
        if pathOrUrl.contains("://"), let u = URL(string: pathOrUrl), u.scheme != nil {
            return .url(u)
        }
        return .file(URL(fileURLWithPath: pathOrUrl, isDirectory: false))
    }
}

/// Snapshot of desired playback controls & URL request headers (`rune::video::MediaRequest`).
public struct MediaRequest: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public var source: MediaSource
    public var kind: MediaKind
    public var headers: [(name: String, value: String)]
    public var playing: Bool
    public var looping: Bool
    public var muted: Bool
    public var volume: Float
    public var rate: Float
    public var seek: (time: Double, generation: UInt64)?
    public var seekExact: Bool
    public var outputDevice: String?

    public var description: String {
        let names = headers.map(\.name)
        return "MediaRequest(source: \(source), kind: \(kind), headers: \(names))"
    }

    public var debugDescription: String {
        description
    }

    public init(
        source: MediaSource,
        kind: MediaKind = .video,
        headers: [(name: String, value: String)] = [],
        playing: Bool = false,
        looping: Bool = false,
        muted: Bool? = nil,
        volume: Float = 1.0,
        rate: Float = 1.0,
        seek: (time: Double, generation: UInt64)? = nil,
        seekExact: Bool = true,
        outputDevice: String? = nil
    ) {
        self.source = source
        self.kind = kind
        self.headers = headers
        self.playing = playing
        self.looping = looping
        self.muted = muted ?? (kind == .video)
        self.volume = volume
        self.rate = rate
        self.seek = seek
        self.seekExact = seekExact
        self.outputDevice = outputDevice.flatMap { $0.isEmpty ? nil : $0 }
    }

    internal static func setHeader(_ headers: inout [(String, String)], _ name: String, _ value: String) {
        headers.removeAll { $0.0.caseInsensitiveCompare(name) == .orderedSame }
        headers.append((name, value))
    }

    internal static func setNamedHeader(_ headers: inout [(name: String, value: String)], _ name: String, _ value: String) {
        headers.removeAll { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        headers.append((name, value))
    }

    public func header(_ name: String, _ value: String) -> MediaRequest {
        var copy = self
        Self.setNamedHeader(&copy.headers, name, value)
        return copy
    }

    public func audio() -> Player {
        var copy = self
        copy.kind = .audio
        copy.muted = false
        return Player(copy)
    }

    public func video() -> Player {
        var copy = self
        copy.kind = .video
        copy.muted = true
        return Player(copy)
    }

    /// Starts a `ThumbnailRequest` for this source carrying the configured HTTP headers (`MediaRequest::thumbnails`).
    public func thumbnails() -> ThumbnailRequest {
        ThumbnailRequest(
            source: source,
            headers: headers.map { ($0.name, $0.value) },
            maxSize: THUMBNAIL_DEFAULT_MAX_SIZE,
            precision: .exact
        )
    }

    public static func == (lhs: MediaRequest, rhs: MediaRequest) -> Bool {
        lhs.source == rhs.source &&
        lhs.kind == rhs.kind &&
        lhs.headers.count == rhs.headers.count &&
        zip(lhs.headers, rhs.headers).allSatisfy { $0.name == $1.name && $0.value == $1.value } &&
        lhs.playing == rhs.playing &&
        lhs.looping == rhs.looping &&
        lhs.muted == rhs.muted &&
        lhs.volume == rhs.volume &&
        lhs.rate == rhs.rate &&
        lhs.seek?.time == rhs.seek?.time &&
        lhs.seek?.generation == rhs.seek?.generation &&
        lhs.seekExact == rhs.seekExact &&
        lhs.outputDevice == rhs.outputDevice
    }
}

/// Public playback lifecycle state (`rune::PlayerState`).
public enum PlayerState: Sendable, Equatable {
    case loading
    case ready
    case playing
    case ended
    case failed(String)

    public var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }
}

/// Media stream classification (`rune::video::Kind`).
public enum MediaKind: String, Sendable, Equatable {
    case video
    case audio
}

/// Discovered stream metadata (`rune::video::Meta`).
public struct VideoMeta: Sendable, Equatable {
    public var kind: MediaKind
    public var duration: Double?
    public var size: (UInt32, UInt32)?
    public var hasSound: Bool
    /// Nominal frame duration in seconds with `1/30` fallback for internal snapping.
    public var frameDuration: Double
    /// Nominal frame duration reported by the video stream, or `nil` for audio / unknown rate (`Meta::frame`).
    public var reportedFrameDuration: Double?

    public init(
        kind: MediaKind = .video,
        duration: Double? = nil,
        size: (UInt32, UInt32)? = nil,
        hasSound: Bool = false,
        frameDuration: Double = VIDEO_DEFAULT_FRAME,
        reportedFrameDuration: Double? = nil
    ) {
        self.kind = kind
        self.duration = duration
        self.size = size
        self.hasSound = hasSound
        let validReported = reportedFrameDuration.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        self.reportedFrameDuration = (kind == .video) ? validReported : nil
        let effective = validReported ?? ((frameDuration > 0 && frameDuration.isFinite) ? frameDuration : VIDEO_DEFAULT_FRAME)
        self.frameDuration = effective
    }

    public var frameStep: Double {
        reportedFrameDuration ?? (frameDuration.isFinite && frameDuration > 0 ? frameDuration : VIDEO_DEFAULT_FRAME)
    }

    public var frameCount: Int64 {
        guard let duration, duration > 0, frameStep.isFinite, frameStep > 0 else { return 1 }
        let count = (duration / frameStep).rounded()
        return count < Double(Int64.max) ? max(1, Int64(count)) : .max
    }

    public func frameIndex(at time: Double) -> Int64 {
        let last = frameCount - 1
        guard time.isFinite && time > 0, last > 0 else { return 0 }
        let raw = (time / frameStep + 1e-6).rounded(.down)
        return raw < Double(last) ? Int64(raw) : last
    }

    public func frameTime(for index: Int64) -> Double {
        let t = (Double(index) + 0.5) * frameStep
        return duration.map { min(t, $0) } ?? t
    }

    public func frameStart(for index: Int64) -> Double {
        let t = Double(index) * frameStep
        return duration.map { min(t, $0) } ?? t
    }

    /// Target frame index and clamped step delta from `base`, or `nil` when `frames == 0`
    /// or already at the clamped clip end (`Meta::step_from`, `#2051`).
    public func stepFrom(_ base: Double, frames: Int32) -> (next: Int64, delta: Int32)? {
        guard frames != 0 else { return nil }
        let cur = frameIndex(at: base)
        let last = frameCount - 1
        let sum = cur.addingReportingOverflow(Int64(frames))
        let rawNext = sum.overflow ? (frames > 0 ? Int64.max : Int64.min) : sum.partialValue
        let next = min(max(0, rawNext), last)
        guard next != cur else { return nil }
        let diff = next - cur
        let delta = Int32(clamping: diff)
        return (next, delta)
    }

    public static func == (lhs: VideoMeta, rhs: VideoMeta) -> Bool {
        lhs.kind == rhs.kind &&
        lhs.duration == rhs.duration &&
        lhs.size?.0 == rhs.size?.0 &&
        lhs.size?.1 == rhs.size?.1 &&
        lhs.hasSound == rhs.hasSound &&
        lhs.frameDuration == rhs.frameDuration &&
        lhs.reportedFrameDuration == rhs.reportedFrameDuration
    }
}

/// Thread-safe slot holding a single wake callback (`rune::video::WakerSlot`).
/// Replaced callbacks are dropped OUTSIDE the lock to prevent re-entrant lock deadlocks.
public final class WakerSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var waker: (@Sendable () -> Void)?
    private var lastGeneration: UInt64 = 0

    public init() {}

    public func set(_ callback: (@Sendable () -> Void)?) {
        // A replaced callback may touch the player in its deinitializer.
        withExtendedLifetime(replace(with: callback)) {}
    }

    internal func replace(with callback: (@Sendable () -> Void)?) -> (@Sendable () -> Void)? {
        lock.withLock {
            let previous = waker
            waker = callback
            lastGeneration = 0
            return previous
        }
    }

    internal var current: (@Sendable () -> Void)? {
        lock.withLock { waker }
    }

    public func wake() {
        current?()
    }

    /// Replacing the callback resets generation tracking. Always invoke clients after unlocking.
    internal func tell(_ generation: UInt64) {
        let callback = lock.withLock { () -> (@Sendable () -> Void)? in
            guard let waker, lastGeneration != generation else { return nil }
            lastGeneration = generation
            return waker
        }
        callback?()
    }

    internal var isLockFreeForTest: Bool {
        if lock.try() {
            lock.unlock()
            return true
        }
        return false
    }
}

internal protocol HeadlessVideoDriver: AnyObject {
    func advanceHeadless(to now: Double)
    func resetHeadlessClock()
}

/// A headless runtime on this thread drives the audio clips created here. Video is
/// advanced separately when its surface is drawn, as in upstream `video::headless_frame`.
public enum VideoHeadless {
    private static let playbackKey = "rune.video.headlessPlayback"

    private final class WeakDriver {
        weak var driver: HeadlessVideoDriver?
        init(_ driver: HeadlessVideoDriver) { self.driver = driver }
    }

    private final class Playback {
        var clock: Double = 0
        var clips: [WeakDriver] = []

        func liveDrivers() -> [HeadlessVideoDriver] {
            clips.removeAll { $0.driver == nil }
            return clips.compactMap(\.driver)
        }
    }

    private static var playback: Playback {
        let storage = RuneExecutionContext.locals
        if let existing = storage[playbackKey] as? Playback { return existing }
        let playback = Playback()
        storage[playbackKey] = playback
        return playback
    }

    public static var virtualClock: Double { playback.clock }

    internal static func registerAudio(_ driver: HeadlessVideoDriver) {
        let playback = Self.playback
        playback.clips.removeAll { $0.driver == nil }
        playback.clips.append(WeakDriver(driver))
    }

    public static func reset() {
        let playback = Self.playback
        playback.clock = 0
        for driver in playback.liveDrivers() {
            driver.resetHeadlessClock()
        }
    }

    public static func frame(at now: Double) {
        let playback = Self.playback
        playback.clock = now
        for driver in playback.liveDrivers() {
            driver.advanceHeadless(to: now)
        }
    }
}

/// Pushes a minimal opaque black 2x2 fallback frame onto `surface` so failed video elements still render cleanly.
public func pushVideoPlaceholder(onto surface: NativeSurface) {
    let bytes = Data([
        0, 0, 0, 255, 0, 0, 0, 255,
        0, 0, 0, 255, 0, 0, 0, 255
    ])
    if let frame = try? ByteFrame(width: 2, height: 2, format: .bgra, color: .srgb, planes: [bytes]) {
        try? surface.pushBytes(frame, frameId: 0)
    }
}

/// Signature folding helpers matching `video::fold` / `video::fold_unpulled`.
public enum VideoSignature {
    public static let wakeMinSeconds: Double = 0.002

    public static func fold(_ signature: UInt64, generation: UInt64, surfaceKey: UInt) -> UInt64 {
        // Sum contributions independently of draw order. A layer reordering
        // should not make a stable collection of players appear to reload.
        let key = UInt64(surfaceKey)
        let rotated = (key << 32) | (key >> 32)
        let value = (generation ^ rotated) &* 0x9E37_79B9_7F4A_7C15
        return signature &+ ((value << 31) | (value >> 33))
    }

    public static func foldUnpulled(_ signature: UInt64, surface: NativeSurface) -> UInt64 {
        guard let player = surface.videoAttachment as? VideoPresentationControl else { return signature }
        return fold(signature, generation: player.controlGeneration, surfaceKey: surface.key)
    }
}

/// Per-paint video clock and wake schedule, shared by the production and reference painters.
internal struct SurfaceVideoPaint {
    var signature: UInt64 = 0
    var snapshots: [String: VideoSnapshot] = [:]
    var nextWake: Double?
    var active = false

    mutating func snapshot(_ surface: NativeSurface, path: String) {
        if let snapshot = surface.videoSnapshot() { snapshots[path] = snapshot }
    }

    mutating func unpulled(_ surface: NativeSurface) {
        signature = VideoSignature.foldUnpulled(signature, surface: surface)
    }

    private(set) var decodeMs: Double = 0

    static func drawnPixelSize(width: Float, height: Float) -> SIMD2<UInt32>? {
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        return SIMD2(UInt32(min(16_384, width.rounded(.up))), UInt32(min(16_384, height.rounded(.up))))
    }

    mutating func pull(_ surface: NativeSurface, at clock: Double, wallTime: Double,
                       waker: Waker, drawnPixels: SIMD2<UInt32>? = nil) {
        guard let attachment = surface.videoAttachment else { return }
        let result: VideoPullResult
        if let player = attachment as? VideoPresentationControl {
            player.frameWaker.register(waker)
            result = player.pull(clock: clock, wake: nil, drawnPixels: drawnPixels)
            signature = VideoSignature.fold(signature, generation: result.generation, surfaceKey: surface.key)
        } else {
            result = attachment.pull(clock: clock, wake: { [weak waker] in waker?.wake() }, drawnPixels: drawnPixels)
        }
        if result.decode > .zero {
            let time = result.decode.components
            decodeMs += Double(time.seconds) * 1_000 + Double(time.attoseconds) * 1e-15
        }
        guard result.active else { return }
        if let due = result.due {
            let duration = ContinuousClock.now.duration(to: due).components
            let seconds = Double(duration.seconds) + Double(duration.attoseconds) * 1e-18
            if seconds > VideoSignature.wakeMinSeconds {
                let deadline = wallTime + seconds
                nextWake = min(nextWake ?? deadline, deadline)
                return
            }
        }
        active = true
    }
}

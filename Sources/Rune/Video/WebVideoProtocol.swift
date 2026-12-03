import Foundation

/// The browser side of web media playback (`crates/rune-media/src/video/web.rs`, upstream
/// `dad596564`), expressed as a wire protocol between Swift (`WebVideoBridgeHost`) and the page's
/// JavaScript host, which owns the detached `<video>` / `<audio>` elements.
///
/// - Swift → JS: `WebVideoCommand`s, taken from `WebVideoClip.takeCommands()` /
///   `WebVideoRegistry.takeCommands()` and applied **in order, before control returns to the event
///   that ran the turn** so `play()` still runs inside the user's click/key gesture stack.
/// - JS → Swift: one `WebVideoReport` per element after every listened DOM event, rVFC callback,
///   load timeout and applied command batch (`WebVideoRegistry.ingest`), plus
///   `WebVideoRegistry.playRejected` when a `play()` promise rejects.
public enum WebVideoElementConfig {
    /// `crossOrigin`, set before `src` so cross-origin media uses CORS instead of tainting
    /// WebGPU/WebGL2 texture copies.
    public static let crossOrigin = "anonymous"
    /// `preload`.
    public static let preload = "metadata"
    /// `<video>` also gets the `playsinline` attribute (iOS Safari would go fullscreen otherwise).
    public static let videoAttributes: [String] = ["playsinline"]
    /// The fallback `playbackRate` range when a browser throws for the requested rate.
    public static let playbackRateFallback: ClosedRange<Float> = 0.25...4.0
    /// A stalled load may emit no more events and audio has no surface to pull it, so the page
    /// sends one report after this long (`LOAD_PATIENCE` + 1 ms).
    public static var loadTimeoutMilliseconds: Int { Int(VideoPhases.loadPatienceSeconds * 1000) + 1 }

    /// DOM events the page listens to per element kind. `marksFrame` events bump the report's
    /// `eventToken` (a new decodable frame may be on the element).
    public static func events(for kind: MediaKind) -> [(name: String, marksFrame: Bool)] {
        switch kind {
        case .video:
            return [("loadedmetadata", false), ("durationchange", false), ("loadeddata", true),
                    ("canplay", false), ("seeked", true), ("resize", true), ("ended", false),
                    ("error", false), ("playing", false), ("pause", false)]
        case .audio:
            return [("loadedmetadata", false), ("durationchange", false), ("canplay", false),
                    ("seeked", false), ("ended", false), ("error", false), ("playing", false),
                    ("pause", false)]
        }
    }

    /// The `playbackRate` to retry with after the browser rejected `rate`.
    public static func fallbackRate(_ rate: Float) -> Float {
        min(max(rate, playbackRateFallback.lowerBound), playbackRateFallback.upperBound)
    }

    /// `HTMLMediaElement.volume` for a Rune volume.
    public static func elementVolume(_ volume: Float) -> Double {
        Double(min(max(volume.isNaN ? 0 : volume, 0.0), 1.0))
    }
}

/// One DOM operation on a media element, identified by `id` (`WebElement` / `DomMediaHost`).
///
/// JSON wire form: an object with `"op"` plus the case's fields, e.g.
/// `{"op":"create","id":1,"seq":1,"kind":"video","url":"clip.mp4","muted":true,"volume":1}`.
/// `seq` increases per element; the page echoes the last applied one in `WebVideoReport.commandSeq`.
public enum WebVideoCommand: Sendable, Equatable {
    /// `document.createElement(kind)`, then `crossOrigin`, `preload`, `muted`/`defaultMuted`,
    /// `volume`, `playsinline` (video), the `WebVideoElementConfig.events(for:)` listeners, `src`,
    /// and the load timeout.
    case create(id: UInt32, seq: UInt64, kind: MediaKind, url: String, muted: Bool, volume: Double)
    /// Releases the element: cancel rVFC and the load timeout, remove every listener, `pause()`,
    /// `removeAttribute("src")`, `load()` (`impl Drop for WebElement`).
    case remove(id: UInt32, seq: UInt64)
    case setMuted(id: UInt32, seq: UInt64, muted: Bool)
    /// Already clamped to 0...1.
    case setVolume(id: UInt32, seq: UInt64, volume: Double)
    /// `fast`: call `fastSeek(at)` when the element has metadata and the method exists; otherwise
    /// (and when it throws) assign `currentTime = at`.
    case seek(id: UInt32, seq: UInt64, at: Double, fast: Bool)
    /// Assign `playbackRate = rate`; if that throws, retry with `WebVideoElementConfig.fallbackRate`.
    case setRate(id: UInt32, seq: UInt64, rate: Float)
    /// `play()`; if its promise rejects, report `playRejected(id, playId, name, message)`.
    case play(id: UInt32, seq: UInt64, playId: UInt64)
    /// `pause()` when not already paused.
    case pause(id: UInt32, seq: UInt64)
    /// `currentTime = at` (a restart from 0).
    case setCurrentTime(id: UInt32, seq: UInt64, at: Double)
    /// `requestVideoFrameCallback` unless one is pending; its callback bumps `rvfcToken`, records
    /// `mediaTime`, and sends a report.
    case requestFrame(id: UInt32, seq: UInt64)
    /// `cancelVideoFrameCallback` for the pending callback, if any.
    case cancelFrame(id: UInt32, seq: UInt64)

    public var id: UInt32 {
        switch self {
        case .create(let id, _, _, _, _, _), .remove(let id, _), .setMuted(let id, _, _),
             .setVolume(let id, _, _), .seek(let id, _, _, _), .setRate(let id, _, _),
             .play(let id, _, _), .pause(let id, _), .setCurrentTime(let id, _, _),
             .requestFrame(let id, _), .cancelFrame(let id, _):
            return id
        }
    }

    public var seq: UInt64 {
        switch self {
        case .create(_, let seq, _, _, _, _), .remove(_, let seq), .setMuted(_, let seq, _),
             .setVolume(_, let seq, _), .seek(_, let seq, _, _), .setRate(_, let seq, _),
             .play(_, let seq, _), .pause(_, let seq), .setCurrentTime(_, let seq, _),
             .requestFrame(_, let seq), .cancelFrame(_, let seq):
            return seq
        }
    }

    /// The wire name in `"op"`.
    public var op: String {
        switch self {
        case .create: return "create"
        case .remove: return "remove"
        case .setMuted: return "muted"
        case .setVolume: return "volume"
        case .seek: return "seek"
        case .setRate: return "rate"
        case .play: return "play"
        case .pause: return "pause"
        case .setCurrentTime: return "currentTime"
        case .requestFrame: return "requestFrame"
        case .cancelFrame: return "cancelFrame"
        }
    }
}

extension WebVideoCommand: Codable {
    private enum Keys: String, CodingKey {
        case op, id, seq, kind, url, muted, volume, at, fast, rate, playId
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(op, forKey: .op)
        try c.encode(id, forKey: .id)
        try c.encode(seq, forKey: .seq)
        switch self {
        case .create(_, _, let kind, let url, let muted, let volume):
            try c.encode(kind.rawValue, forKey: .kind)
            try c.encode(url, forKey: .url)
            try c.encode(muted, forKey: .muted)
            try c.encode(volume, forKey: .volume)
        case .setMuted(_, _, let muted):
            try c.encode(muted, forKey: .muted)
        case .setVolume(_, _, let volume):
            try c.encode(volume, forKey: .volume)
        case .seek(_, _, let at, let fast):
            try c.encode(at, forKey: .at)
            try c.encode(fast, forKey: .fast)
        case .setRate(_, _, let rate):
            try c.encode(rate, forKey: .rate)
        case .play(_, _, let playId):
            try c.encode(playId, forKey: .playId)
        case .setCurrentTime(_, _, let at):
            try c.encode(at, forKey: .at)
        case .remove, .pause, .requestFrame, .cancelFrame:
            break
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let op = try c.decode(String.self, forKey: .op)
        let id = try c.decode(UInt32.self, forKey: .id)
        let seq = try c.decode(UInt64.self, forKey: .seq)
        switch op {
        case "create":
            let raw = try c.decode(String.self, forKey: .kind)
            guard let kind = MediaKind(rawValue: raw) else {
                throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "unknown media kind \(raw)")
            }
            self = .create(id: id, seq: seq, kind: kind, url: try c.decode(String.self, forKey: .url),
                           muted: try c.decode(Bool.self, forKey: .muted), volume: try c.decode(Double.self, forKey: .volume))
        case "remove": self = .remove(id: id, seq: seq)
        case "muted": self = .setMuted(id: id, seq: seq, muted: try c.decode(Bool.self, forKey: .muted))
        case "volume": self = .setVolume(id: id, seq: seq, volume: try c.decode(Double.self, forKey: .volume))
        case "seek": self = .seek(id: id, seq: seq, at: try c.decode(Double.self, forKey: .at), fast: try c.decode(Bool.self, forKey: .fast))
        case "rate": self = .setRate(id: id, seq: seq, rate: try c.decode(Float.self, forKey: .rate))
        case "play": self = .play(id: id, seq: seq, playId: try c.decode(UInt64.self, forKey: .playId))
        case "pause": self = .pause(id: id, seq: seq)
        case "currentTime": self = .setCurrentTime(id: id, seq: seq, at: try c.decode(Double.self, forKey: .at))
        case "requestFrame": self = .requestFrame(id: id, seq: seq)
        case "cancelFrame": self = .cancelFrame(id: id, seq: seq)
        default:
            throw DecodingError.dataCorruptedError(forKey: .op, in: c, debugDescription: "unknown web media op \(op)")
        }
    }
}

/// A snapshot of one media element's DOM state, sent by the page (`DomMediaHost` reads).
///
/// Wire form: `WebVideoReport.fieldCount` little-endian `Float64`s in `Field` order (so `NaN`
/// durations and `+Infinity` live streams survive), plus the `MediaError.message` string when
/// `errorCode != 0`.
public struct WebVideoReport: Sendable, Equatable {
    public enum Field: Int, CaseIterable {
        case id, commandSeq, readyState, duration, videoWidth, videoHeight, currentTime
        case flags, errorCode, rvfcToken, rvfcMediaTime, eventToken
    }

    /// Bits of `Field.flags`.
    public struct Flags: OptionSet, Sendable, Equatable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }
        public static let seeking = Flags(rawValue: 1 << 0)
        public static let ended = Flags(rawValue: 1 << 1)
        public static let paused = Flags(rawValue: 1 << 2)
    }

    public static var fieldCount: Int { Field.allCases.count }

    public var id: UInt32
    /// The last `WebVideoCommand.seq` the page applied to this element.
    public var commandSeq: UInt64 = 0
    public var readyState: UInt16 = 0
    /// `HTMLMediaElement.duration` (`NaN` until known, `+Infinity` for live streams).
    public var duration: Double = .nan
    public var videoWidth: UInt32 = 0
    public var videoHeight: UInt32 = 0
    public var currentTime: Double = 0
    public var seeking = false
    public var ended = false
    public var paused = true
    /// `MediaError.code` (1...4), or nil without an error.
    public var error: (code: UInt16, message: String)? = nil
    /// rVFC callbacks delivered so far.
    public var rvfcToken: UInt64 = 0
    /// `mediaTime` of the latest rVFC callback.
    public var rvfcMediaTime: Double? = nil
    /// `marksFrame` events delivered so far.
    public var eventToken: UInt64 = 0

    public init(id: UInt32) { self.id = id }

    public static func == (a: WebVideoReport, b: WebVideoReport) -> Bool {
        a.fields.elementsEqual(b.fields) { $0 == $1 || ($0.isNaN && $1.isNaN) }
            && a.error?.message == b.error?.message
    }

    /// Decodes the `Float64` wire form; nil when `fields` is short.
    public init?(fields: [Double], errorMessage: String = "") {
        guard fields.count >= Self.fieldCount else { return nil }
        func u64(_ f: Field) -> UInt64 {
            let v = fields[f.rawValue]
            return v.isFinite && v > 0 ? UInt64(min(v, 9_007_199_254_740_992)) : 0
        }
        id = UInt32(truncatingIfNeeded: u64(.id))
        commandSeq = u64(.commandSeq)
        readyState = UInt16(truncatingIfNeeded: u64(.readyState))
        duration = fields[Field.duration.rawValue]
        videoWidth = UInt32(truncatingIfNeeded: u64(.videoWidth))
        videoHeight = UInt32(truncatingIfNeeded: u64(.videoHeight))
        currentTime = fields[Field.currentTime.rawValue]
        let flags = Flags(rawValue: UInt32(truncatingIfNeeded: u64(.flags)))
        seeking = flags.contains(.seeking)
        ended = flags.contains(.ended)
        paused = flags.contains(.paused)
        let code = UInt16(truncatingIfNeeded: u64(.errorCode))
        error = code == 0 ? nil : (code, errorMessage)
        rvfcToken = u64(.rvfcToken)
        let mediaTime = fields[Field.rvfcMediaTime.rawValue]
        rvfcMediaTime = mediaTime.isNaN ? nil : mediaTime
        eventToken = u64(.eventToken)
    }

    /// The `Float64` wire form.
    public var fields: [Double] {
        var flags: Flags = []
        if seeking { flags.insert(.seeking) }
        if ended { flags.insert(.ended) }
        if paused { flags.insert(.paused) }
        return [Double(id), Double(commandSeq), Double(readyState), duration, Double(videoWidth),
                Double(videoHeight), currentTime, Double(flags.rawValue), Double(error?.code ?? 0),
                Double(rvfcToken), rvfcMediaTime ?? .nan, Double(eventToken)]
    }
}

/// A browser `<video>` element's current decoded frame, copied into a pooled `Rgba8Unorm` texture
/// when the page's renderer imports the surface (`WebVideoFrame`, `NativeSurface::push_web_video`).
///
/// The page copies with `copyExternalImageToTexture` (WebGPU; the texture needs
/// `COPY_DST | RENDER_ATTACHMENT`, `flipY: false`, sRGB, not premultiplied) or `texImage2D`
/// (WebGL2), reusing the surface's previous web-video texture of the same size unless that texture
/// was exported to a compositor, and fails the import while `readyState < HAVE_CURRENT_DATA` or the
/// element's intrinsic size no longer matches `width`×`height`.
public struct WebVideoFrame: Sendable, Equatable, Hashable {
    public let elementID: UInt32
    public let width: UInt32
    public let height: UInt32

    /// The largest side `push_web_video` accepts.
    public static let maxSide: UInt32 = 16_384

    /// Validates the size (`video size must be 1..16384`).
    public static func make(elementID: UInt32, width: UInt32, height: UInt32) -> Result<WebVideoFrame, PhaseErrorMessage> {
        guard width > 0, height > 0, width <= maxSide, height <= maxSide else {
            return .failure(PhaseErrorMessage("video size must be 1..16384"))
        }
        return .success(WebVideoFrame(elementID: elementID, width: width, height: height))
    }

    private init(elementID: UInt32, width: UInt32, height: UInt32) {
        self.elementID = elementID
        self.width = width
        self.height = height
    }
}

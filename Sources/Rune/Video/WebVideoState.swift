import Foundation

/// Browser (`<video>` / `<audio>`) media playback, driven through `VideoPhases.phaseStep`
/// (`crates/rune-media/src/video/web.rs` + `web/state.rs`, upstream `dad596564`).
///
/// Video draws into a pooled `Rgba8Unorm` GPU texture copied from the element
/// (`copyExternalImageToTexture` on WebGPU, `texImage2D` on WebGL2), uploading only when
/// `requestVideoFrameCallback` or a media frame event (`loadeddata`, `seeked`, `resize`) reports
/// a new frame. Paused and off-screen clips re-arm no callbacks and upload nothing.
///
/// Everything in this file is pure and portable: validation, error mapping, metadata parsing,
/// frame-upload deduplication and turn driving compile and test on every platform. The DOM side
/// lives behind `WebMediaHost` (`WebVideoBridgeHost` in `WebVideoBridge.swift` speaks the
/// command/report protocol of `WebVideoProtocol.swift` to the browser host).
public enum WebVideo {
    /// Safety heartbeat while playing with `requestVideoFrameCallback` (or waiting on a paused
    /// seek): rVFC and DOM events (`seeked`, `ended`, `error`) wake immediately, while this keeps
    /// `time` and timeouts advancing without spinning 120 Hz rAF (`HEARTBEAT`).
    public static let heartbeatSeconds: Double = 0.25

    /// Minimum `HTMLMediaElement.readyState` for metadata (`HAVE_METADATA`).
    public static let haveMetadata: UInt16 = 1
    /// Minimum `HTMLMediaElement.readyState` for a decodable current video frame (`HAVE_CURRENT_DATA`).
    public static let haveCurrentData: UInt16 = 2

    // MARK: - Source validation

    static let headerError =
        "HTTP request headers aren't supported for web media playback (HTML media elements cannot send custom headers)"

    /// Validates a clip URL for web playback, returning the string to assign to
    /// `HTMLMediaElement.src` (`validate_source`, `MediaSource::Url`).
    ///
    /// Custom HTTP request headers fail loudly (their values never appear in the error) because
    /// `<video>` and `<audio>` elements cannot send request headers; `file://` URLs are rejected.
    public static func validateSource(url: String, headers: [(name: String, value: String)]) -> Result<String, PhaseErrorMessage> {
        if !headers.isEmpty { return .failure(PhaseErrorMessage(headerError)) }
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .failure(PhaseErrorMessage("media URL is empty")) }
        if trimmed.utf8.count >= 5, trimmed.prefix(5).lowercased() == "file:" {
            return .failure(PhaseErrorMessage("local file:// URLs aren't supported on web"))
        }
        return .success(trimmed)
    }

    /// Validates a clip path for web playback (`validate_source`, `MediaSource::File`). Relative
    /// asset paths (such as `Player.audio("sounds/tap.m4a")`) and root-relative paths resolve
    /// against the document base URL; Windows drive and backslash paths are rejected.
    public static func validateSource(path: String, headers: [(name: String, value: String)]) -> Result<String, PhaseErrorMessage> {
        if !headers.isEmpty { return .failure(PhaseErrorMessage(headerError)) }
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .failure(PhaseErrorMessage("media path is empty")) }
        let bytes = Array(trimmed.utf8)
        let hasWindowsDrive = bytes.count >= 2 && bytes[1] == UInt8(ascii: ":")
            && ((bytes[0] >= 0x41 && bytes[0] <= 0x5A) || (bytes[0] >= 0x61 && bytes[0] <= 0x7A))
        if hasWindowsDrive || trimmed.contains("\\") {
            return .failure(PhaseErrorMessage(
                "local filesystem paths aren't supported on web; pass an http(s) or relative URL"))
        }
        return .success(trimmed)
    }

    /// Validates a `MediaSource` for web playback. `.file` keeps its relative path as written
    /// (`URL(fileURLWithPath:)` resolves against the working directory natively, but the browser
    /// resolves it against the document base URL).
    public static func validateSource(_ source: MediaSource, headers: [(name: String, value: String)]) -> Result<String, PhaseErrorMessage> {
        switch source {
        case .stream(let stream):
            return validateSource(url: stream.url.absoluteString, headers: headers)
        case .url(let url):
            return validateSource(url: url.absoluteString, headers: headers)
        case .file(let url):
            return validateSource(path: url.isFileURL ? url.relativePath : url.absoluteString, headers: headers)
        }
    }

    // MARK: - DOM state mapping

    /// Maps an HTML `MediaError` code (1...4) and optional browser diagnostic message to a clear
    /// user-facing error string (`map_media_error`).
    public static func mapMediaError(code: UInt16, message: String) -> String {
        let base: String
        switch code {
        case 1: base = "media loading aborted"
        case 2: base = "network error while loading media"
        case 3: base = "media decoding failed"
        case 4: base = "media source or format is not supported (or blocked by CORS)"
        default: base = "media playback failed"
        }
        let detail = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return detail.isEmpty ? base : "\(base): \(detail)"
    }

    /// Parses `HTMLMediaElement` metadata into a `PhaseMeta`, returning nil until required facts
    /// (valid duration and, for video, non-zero intrinsic dimensions) are available
    /// (`parse_metadata`). Live streams report `+Infinity` duration. Browsers expose no frame
    /// rate, so `frame` is `VIDEO_DEFAULT_FRAME` (Rust `frame: None`).
    public static func parseMetadata(duration: Double, width: UInt32, height: UInt32, kind: MediaKind) -> VideoPhases.PhaseMeta? {
        if duration.isNaN || duration < 0.0 { return nil }
        switch kind {
        case .video:
            if width == 0 || height == 0 { return nil }
            return VideoPhases.PhaseMeta(duration: duration, size: (width, height), frame: VIDEO_DEFAULT_FRAME, sound: true)
        case .audio:
            return VideoPhases.PhaseMeta(duration: duration, size: nil, frame: VIDEO_DEFAULT_FRAME, sound: true)
        }
    }

    /// Maps DOM media element state into a `PhaseItem` report (`item_from_dom`).
    public static func itemFromDom(
        error: (code: UInt16, message: String)?,
        readyState: UInt16,
        duration: Double,
        width: UInt32,
        height: UInt32,
        kind: MediaKind
    ) -> VideoPhases.PhaseItem {
        if let error {
            return .failed(.custom(mapMediaError(code: error.code, message: error.message)))
        }
        if readyState >= haveMetadata && parseMetadata(duration: duration, width: width, height: height, kind: kind) != nil {
            return .ready
        }
        return .loading
    }

    // MARK: - play() rejection

    /// How to respond when `HTMLMediaElement.play()` rejects its promise (`PlayErrorAction`).
    public enum PlayErrorAction: Sendable, Equatable {
        /// Normal interruption (e.g. `pause()` or `load()` superseded `play()`).
        case ignore
        /// Browser autoplay policy blocked playback: revert to paused so a later user gesture works.
        case pause
        /// Unrecoverable source/codec failure.
        case fail(String)
    }

    /// Classifies a rejected `play()` DOMException by its `name` and `message` (`classify_play_error`).
    public static func classifyPlayError(name: String, message: String) -> PlayErrorAction {
        switch name {
        case "AbortError": return .ignore
        case "NotAllowedError": return .pause
        case "NotSupportedError":
            let detail = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return .fail(detail.isEmpty
                ? "media format is not supported by this browser"
                : "media format is not supported: \(detail)")
        default: return .ignore
        }
    }

    /// Applies a rejected `play()` outcome to `c`, guarded by `playing` (`apply_play_error`).
    /// Returns true if state changed and callers should settle/wake listeners.
    @discardableResult
    public static func applyPlayError(_ c: inout VideoPhases.PhaseControl, _ action: PlayErrorAction) -> Bool {
        switch action {
        case .ignore:
            return false
        case .pause:
            guard case .playing = c.run else { return false }
            c.run = .paused
            if case .ready(let created, let muted, let volume, _, let settle, let shown) = c.stage {
                c.stage = .ready(created: created, muted: muted, volume: volume, rate: 0.0, settle: settle, shown: shown)
            }
            c.generation &+= 1
            return true
        case .fail(let err):
            guard !c.isFailed else { return false }
            c.fail(.custom(err))
            return true
        }
    }

    // MARK: - Frame upload deduplication

    /// Snapshot of a `<video>` element's frame readiness and callback tokens (`FrameSample`).
    public struct FrameSample: Sendable, Equatable {
        public var readyState: UInt16
        public var width: UInt32
        public var height: UInt32
        public var rvfcToken: UInt64
        public var rvfcMediaTime: Double?
        public var eventToken: UInt64
        public var currentTime: Double

        public init(readyState: UInt16, width: UInt32, height: UInt32, rvfcToken: UInt64,
                    rvfcMediaTime: Double?, eventToken: UInt64, currentTime: Double) {
            self.readyState = readyState
            self.width = width
            self.height = height
            self.rvfcToken = rvfcToken
            self.rvfcMediaTime = rvfcMediaTime
            self.eventToken = eventToken
            self.currentTime = currentTime
        }
    }

    /// Tracks whether the current `<video>` frame differs from the last frame uploaded to the
    /// `NativeSurface`, avoiding redundant GPU texture copies while paused or between video frames
    /// (`FrameUploadTracker`).
    public struct FrameUploadTracker: Sendable, Equatable {
        public private(set) var rvfcSupported: Bool
        private var lastRvfcToken: UInt64 = 0
        private var lastEventToken: UInt64 = 0
        private var lastUploadedTime: Double? = nil
        private var uploadedOnce = false

        public init(rvfcSupported: Bool) {
            self.rvfcSupported = rvfcSupported
        }

        /// The pts to push when the current frame should be uploaded, or nil when the cached
        /// texture is still up to date (`should_upload`).
        public func shouldUpload(_ sample: FrameSample) -> Double? {
            if sample.readyState < WebVideo.haveCurrentData || sample.width == 0 || sample.height == 0 {
                return nil
            }
            let current = WebVideo.sanitizeTime(sample.currentTime)
            let rvfcNew = sample.rvfcToken > lastRvfcToken
            let eventNew = sample.eventToken > lastEventToken
            let timeMoved = !rvfcSupported && (lastUploadedTime.map { abs(current - $0) > 1e-6 } ?? true)
            guard !uploadedOnce || rvfcNew || eventNew || timeMoved else { return nil }
            if rvfcNew {
                return sample.rvfcMediaTime.map(WebVideo.sanitizeTime) ?? current
            }
            return current
        }

        /// Records that a frame was pushed to the `NativeSurface` (`mark_uploaded`).
        public mutating func markUploaded(rvfcToken: UInt64, eventToken: UInt64, pts: Double) {
            lastRvfcToken = rvfcToken
            lastEventToken = eventToken
            lastUploadedTime = WebVideo.sanitizeTime(pts)
            uploadedOnce = true
        }
    }

    /// Finite, non-negative media time; anything else reads as 0 (`sanitize_time`).
    public static func sanitizeTime(_ t: Double) -> Double {
        t.isFinite && t >= 0.0 ? t : 0.0
    }

    // MARK: - Turn driving

    /// Applies one batch of effects to `host`, recursively forwarding `snapForStep` as an
    /// exact-seek fallback (the web has no native frame-step API) (`carry_effects`).
    static func carryEffects<H: WebMediaHost>(_ c: inout VideoPhases.PhaseControl, _ host: inout H,
                                              _ effects: Effects<VideoPhases.PhaseEffect>) {
        for effect in effects {
            switch effect {
            case .placeholder, .askPoster, .showPoster, .orient, .setOutputDevice, .makePlayer:
                break
            case .dropPlayer:
                host.dropElement()
            case .readFacts:
                if let meta = host.meta(kind: c.kind) { c.open(.success(meta)) }
            case .setMuted(let muted):
                host.setMuted(muted)
            case .setVolume(let volume):
                host.setVolume(volume)
            case .seekTo(let at):
                host.seek(to: at, exact: true)
            case .seekFastTo(let at):
                host.seek(to: at, exact: false)
            case .snapForStep(let attempt, _):
                let next = VideoPhases.phaseStep(&c, .snapDone(attempt: attempt, finished: false))
                carryEffects(&c, &host, next)
            case .stepBy(_, let fallback):
                host.seek(to: fallback, exact: true)
            case .setRate(let rate):
                host.setRate(rate)
            case .restart(let rate):
                host.restart(rate: rate)
            }
        }
    }

    private static func send<H: WebMediaHost>(_ c: inout VideoPhases.PhaseControl, _ host: inout H,
                                              _ event: VideoPhases.PhaseEvent) {
        let effects = VideoPhases.phaseStep(&c, event)
        carryEffects(&c, &host, effects)
    }

    /// Runs one pull (video) or drive tick (audio) through `phaseStep` against `host`
    /// (`run_web_turn`). Returns true while the clip is still active (playing, seeking, loading).
    @discardableResult
    public static func runWebTurn<H: WebMediaHost>(
        _ c: inout VideoPhases.PhaseControl,
        source: MediaSource,
        headers: [(name: String, value: String)],
        host: inout H,
        now: Double,
        pushVideo: Bool
    ) -> Bool {
        runWebTurn(&c, validate: {
            let validated = validateSource(source, headers: headers)
            guard case .success = validated, case .stream(let stream) = source else { return validated }
            guard stream.length <= UInt64(Int.max / 4 * 3) else {
                return .failure(PhaseErrorMessage("Media byte stream too large for the browser bridge"))
            }
            // The web command bridge transfers a URL string. Materialize bytes only when
            // creating the element, avoiding additional reads for every playback tick.
            let hint = stream.mime.prefix(while: { $0 != ";" })
            let valid = (hint.hasPrefix("video/") || hint.hasPrefix("audio/"))
                && hint.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "/+.-".contains($0)) }
            let mime = valid ? String(hint) : "application/octet-stream"
            do {
                let bytes = try stream.readToEnd()
                return .success("data:\(mime);base64,\(bytes.base64EncodedString())")
            } catch {
                return .failure(PhaseErrorMessage("Failed to read media byte stream"))
            }
        }, host: &host, now: now, pushVideo: pushVideo)
    }

    /// `runWebTurn` with a pre-built validator, so callers holding a raw URL or path string
    /// (`validateSource(url:)` / `validateSource(path:)`) skip `URL` round-tripping.
    @discardableResult
    public static func runWebTurn<H: WebMediaHost>(
        _ c: inout VideoPhases.PhaseControl,
        validate: () -> Result<String, PhaseErrorMessage>,
        host: inout H,
        now: Double,
        pushVideo: Bool
    ) -> Bool {
        if c.isFailed {
            send(&c, &host, .release)
            if host.hasElement { host.dropElement() }
            return false
        }

        if !c.stage.hasPlayer || !host.hasElement {
            let url: String
            switch validate() {
            case .success(let u): url = u
            case .failure(let err):
                c.fail(.custom(err.message))
                return false
            }
            if case .failure(let err) = host.createElement(url: url, kind: c.kind, muted: c.muted, volume: c.volume) {
                c.fail(.custom(err.message))
                return false
            }
            send(&c, &host, .playerMade(created: now))
        }

        let item = host.item(kind: c.kind)
        send(&c, &host, .item(item, now: now))
        if !c.stage.hasPlayer || c.isFailed { return false }
        if c.stage.isReady, let meta = host.meta(kind: c.kind), c.meta != meta {
            c.open(.success(meta))
        }
        if !c.isPlaying { host.cancelPrimePlay() }

        send(&c, &host, .reconcile(now: now))

        // If the user already pressed play while metadata is still loading, prime `play()` right
        // now so it runs synchronously within the user gesture stack.
        if !c.stage.isReady {
            if c.isPlaying { host.primePlay(rate: c.rate) }
            return true
        }

        let seeking = host.seeking
        if c.kind == .video && pushVideo && !seeking {
            switch host.maybePushFrame(nextId: { c.nextFrameId() }) {
            case .success(let shown?):
                send(&c, &host, .framed(shown: shown))
            case .success(nil):
                break
            case .failure(let err):
                c.fail(.custom(err.message))
                send(&c, &host, .release)
                return false
            }
            if c.isPlaying { host.armVideoFrame() }
        }

        if !seeking {
            let current = sanitizeTime(host.currentTime)
            send(&c, &host, .webFollow(current: current, ended: host.ended, now: now))
        }

        send(&c, &host, .finish(now: now))
        return c.isActive && !c.isFailed
    }

    /// The next wake deadline for a web clip, so paused clips sleep indefinitely and rVFC-driven
    /// playing clips don't spin at 120 Hz (`next_due`).
    public static func nextDue(_ c: VideoPhases.PhaseControl, rvfcSupported: Bool, now: Double) -> Double? {
        if c.isFailed { return nil }
        switch c.stage {
        case .loading(let created, _, _):
            return created + VideoPhases.loadPatienceSeconds
        case .ready(_, _, _, _, let settle, _):
            if c.isPlaying { return rvfcSupported ? now + heartbeatSeconds : nil }
            return settle.isWaiting ? now + heartbeatSeconds : nil
        default:
            return nil
        }
    }
}

/// A web-playback error message (Rust's `Result<_, String>` error side).
public struct PhaseErrorMessage: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

/// Abstract host for one web media element (`<video>` or `<audio>`), implemented by
/// `WebVideoBridgeHost` (browser) and by fakes in tests (`WebMediaHost`).
public protocol WebMediaHost {
    var hasElement: Bool { get }
    mutating func createElement(url: String, kind: MediaKind, muted: Bool, volume: Float) -> Result<Void, PhaseErrorMessage>
    mutating func dropElement()
    mutating func item(kind: MediaKind) -> VideoPhases.PhaseItem
    func meta(kind: MediaKind) -> VideoPhases.PhaseMeta?
    mutating func setMuted(_ muted: Bool)
    mutating func setVolume(_ volume: Float)
    mutating func seek(to at: Double, exact: Bool)
    mutating func setRate(_ rate: Float)
    mutating func restart(rate: Float)
    /// Starts playback while still loading so `play()` runs synchronously inside a user gesture
    /// (browser autoplay policy).
    mutating func primePlay(rate: Float)
    mutating func cancelPrimePlay()
    var currentTime: Double { get }
    var seeking: Bool { get }
    var ended: Bool { get }
    /// Arms `requestVideoFrameCallback` when playing on screen; no-op for audio or when armed.
    mutating func armVideoFrame()
    /// Pushes the current `<video>` frame to the `NativeSurface` if a new frame is available,
    /// returning `.success(pts)` when pushed or `.success(nil)` when unchanged.
    mutating func maybePushFrame(nextId: () -> UInt64) -> Result<Double?, PhaseErrorMessage>
}

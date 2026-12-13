import Foundation

/// `WebMediaHost` over the `WebVideoCommand` / `WebVideoReport` protocol: the Swift half of
/// upstream's `DomMediaHost` + `WebElement` (`crates/rune-media/src/video/web.rs`, `dad596564`).
///
/// Commands queue in `commands` (drained by `takeCommands()`); the page answers with reports
/// (`ingest`). Until the page acknowledges a command (`WebVideoReport.commandSeq`), reads reflect
/// what the DOM call would have done synchronously: after a seek, `seeking` is true, `ended` false
/// and `currentTime` the target, exactly as `HTMLMediaElement` reports right after the assignment.
public struct WebVideoBridgeHost: WebMediaHost {
    struct Element {
        let kind: MediaKind
        let createSeq: UInt64
        var report: WebVideoReport
        var tracker: FrameUploadTracker
        var primedPlay = false
        /// Bumped by every `play()`, `pause` and teardown so a stale `play()` rejection is ignored.
        var playGen: UInt64 = 0
        var paused = true
        var pausedSeq: UInt64 = 0
        var seekSeq: UInt64 = 0
        var setTime: (seq: UInt64, at: Double)? = nil
        /// The rVFC token at arming, while a callback is pending.
        var rvfcArmedAt: UInt64? = nil
    }

    typealias FrameUploadTracker = WebVideo.FrameUploadTracker

    /// The element id the page keys its `<video>` / `<audio>` by.
    public let id: UInt32
    /// Whether this browser has `HTMLVideoElement.requestVideoFrameCallback` (audio never uses it).
    public internal(set) var rvfcSupported: Bool
    /// Pushes a frame to the clip's `NativeSurface` (`push_web_video`); nil while driving without
    /// a surface (audio, DOM events, `apply`).
    var surfacePush: ((WebVideoFrame, UInt64) -> Result<Void, PhaseErrorMessage>)? = nil
    private(set) var element: Element?
    public private(set) var commands: [WebVideoCommand] = []
    private var seq: UInt64 = 0

    public init(id: UInt32, rvfcSupported: Bool) {
        self.id = id
        self.rvfcSupported = rvfcSupported
    }

    /// Drains the queued commands, in order.
    public mutating func takeCommands() -> [WebVideoCommand] {
        defer { commands.removeAll(keepingCapacity: true) }
        return commands
    }

    /// Records the page's latest report for this element. Reports from before the current element
    /// was created (a dropped predecessor with the same id) are ignored. Returns whether it applied.
    @discardableResult
    public mutating func ingest(_ report: WebVideoReport) -> Bool {
        guard report.id == id, var el = element, report.commandSeq >= el.createSeq else { return false }
        el.report = report
        if report.commandSeq >= el.pausedSeq { el.paused = report.paused }
        if let armed = el.rvfcArmedAt, report.rvfcToken > armed { el.rvfcArmedAt = nil }
        element = el
        return true
    }

    /// Whether `playId` is the element's current `play()` (`start_play`'s generation guard).
    public func isCurrentPlay(_ playId: UInt64) -> Bool {
        element.map { $0.playGen == playId } ?? false
    }

    var isRvfcSupported: Bool { element.map { $0.tracker.rvfcSupported } ?? false }

    private mutating func next() -> UInt64 {
        seq &+= 1
        return seq
    }

    private mutating func startPlay() {
        guard var el = element else { return }
        el.playGen &+= 1
        let s = next()
        el.paused = false
        el.pausedSeq = s
        element = el
        commands.append(.play(id: id, seq: s, playId: el.playGen))
    }

    private mutating func pauseIfPlaying() {
        guard var el = element, !el.paused else { return }
        let s = next()
        el.paused = true
        el.pausedSeq = s
        element = el
        commands.append(.pause(id: id, seq: s))
    }

    private mutating func cancelFrame() {
        guard var el = element, el.rvfcArmedAt != nil else { return }
        el.rvfcArmedAt = nil
        element = el
        commands.append(.cancelFrame(id: id, seq: next()))
    }

    private func acked(_ s: UInt64) -> Bool {
        guard let el = element else { return true }
        return el.report.commandSeq >= s
    }

    // MARK: WebMediaHost

    public var hasElement: Bool { element != nil }

    public mutating func createElement(url: String, kind: MediaKind, muted: Bool, volume: Float) -> Result<Void, PhaseErrorMessage> {
        if element != nil { dropElement() }
        let s = next()
        var report = WebVideoReport(id: id)
        report.commandSeq = s
        element = Element(kind: kind, createSeq: s, report: report,
                          tracker: FrameUploadTracker(rvfcSupported: kind == .video && rvfcSupported))
        commands.append(.create(id: id, seq: s, kind: kind, url: url, muted: muted,
                                volume: WebVideoElementConfig.elementVolume(volume)))
        return .success(())
    }

    public mutating func dropElement() {
        guard element != nil else { return }
        commands.append(.remove(id: id, seq: next()))
        element = nil
    }

    public mutating func item(kind: MediaKind) -> VideoPhases.PhaseItem {
        guard let el = element else { return .loading }
        let r = el.report
        return WebVideo.itemFromDom(error: r.error, readyState: r.readyState, duration: r.duration,
                                    width: r.videoWidth, height: r.videoHeight, kind: kind)
    }

    public func meta(kind: MediaKind) -> VideoPhases.PhaseMeta? {
        guard let r = element?.report else { return nil }
        return WebVideo.parseMetadata(duration: r.duration, width: r.videoWidth, height: r.videoHeight, kind: kind)
    }

    public mutating func setMuted(_ muted: Bool) {
        guard element != nil else { return }
        commands.append(.setMuted(id: id, seq: next(), muted: muted))
    }

    public mutating func setVolume(_ volume: Float) {
        guard element != nil else { return }
        commands.append(.setVolume(id: id, seq: next(), volume: WebVideoElementConfig.elementVolume(volume)))
    }

    public mutating func seek(to at: Double, exact: Bool) {
        guard var el = element else { return }
        let at = WebVideo.sanitizeTime(at)
        let s = next()
        el.seekSeq = s
        el.setTime = (s, at)
        element = el
        commands.append(.seek(id: id, seq: s, at: at, fast: !exact))
    }

    public mutating func setRate(_ rate: Float) {
        guard element != nil else { return }
        if rate > 0.0 {
            commands.append(.setRate(id: id, seq: next(), rate: rate))
            if element?.paused == true { startPlay() }
            element?.primedPlay = false
        } else {
            element?.playGen &+= 1
            element?.primedPlay = false
            cancelFrame()
            pauseIfPlaying()
        }
    }

    public mutating func restart(rate: Float) {
        guard var el = element else { return }
        let s = next()
        el.setTime = (s, 0.0)
        element = el
        commands.append(.setCurrentTime(id: id, seq: s, at: 0.0))
        commands.append(.setRate(id: id, seq: next(), rate: rate))
        startPlay()
    }

    public mutating func primePlay(rate: Float) {
        guard let el = element, !el.primedPlay else { return }
        element?.primedPlay = true
        commands.append(.setRate(id: id, seq: next(), rate: rate))
        if element?.paused == true { startPlay() }
    }

    public mutating func cancelPrimePlay() {
        guard let el = element, el.primedPlay else { return }
        element?.primedPlay = false
        element?.playGen &+= 1
        pauseIfPlaying()
    }

    public var currentTime: Double {
        guard let el = element else { return 0.0 }
        if let set = el.setTime, !acked(set.seq) { return set.at }
        return WebVideo.sanitizeTime(el.report.currentTime)
    }

    public var seeking: Bool {
        guard let el = element else { return false }
        if el.seekSeq > 0, !acked(el.seekSeq) { return true }
        return el.report.seeking
    }

    public var ended: Bool {
        guard let el = element else { return false }
        if let set = el.setTime, !acked(set.seq) { return false }
        return el.report.ended
    }

    public mutating func armVideoFrame() {
        guard var el = element, el.kind == .video, el.tracker.rvfcSupported, el.rvfcArmedAt == nil else { return }
        el.rvfcArmedAt = el.report.rvfcToken
        element = el
        commands.append(.requestFrame(id: id, seq: next()))
    }

    public mutating func maybePushFrame(nextId: () -> UInt64) -> Result<Double?, PhaseErrorMessage> {
        guard var el = element, el.kind == .video, let push = surfacePush else { return .success(nil) }
        let r = el.report
        let sample = WebVideo.FrameSample(readyState: r.readyState, width: r.videoWidth, height: r.videoHeight,
                                          rvfcToken: r.rvfcToken, rvfcMediaTime: r.rvfcMediaTime,
                                          eventToken: r.eventToken, currentTime: r.currentTime)
        guard let pts = el.tracker.shouldUpload(sample) else { return .success(nil) }
        let frameId = nextId()
        let frame: WebVideoFrame
        switch WebVideoFrame.make(elementID: id, width: r.videoWidth, height: r.videoHeight) {
        case .success(let f): frame = f
        case .failure(let err): return .failure(err)
        }
        if case .failure(let err) = push(frame, frameId) { return .failure(err) }
        el.tracker.markUploaded(rvfcToken: r.rvfcToken, eventToken: r.eventToken, pts: pts)
        element = el
        return .success(pts)
    }
}

/// One browser-played clip: its phase control, source and `WebVideoBridgeHost` (upstream's
/// `Shared` + `Native` for the web backend: `created`, `apply`, `drive`, `pull`, `due`,
/// `is_seeking`, `presented_time`, `live_time`, `probe`, `decode`).
public final class WebVideoClip: @unchecked Sendable {
    private let lock = NSLock()
    public let kind: MediaKind
    private let source: MediaSource
    private let headers: [(name: String, value: String)]
    private var control: VideoPhases.PhaseControl
    private var host: WebVideoBridgeHost
    private var streamViaBlob = false
    /// Called after a DOM event or rVFC callback drove a video clip, so windows drawing it redraw
    /// (`shared.wake_windows()`).
    public var onWake: (@Sendable () -> Void)?

    public init(id: UInt32, source: MediaSource, headers: [(name: String, value: String)] = [],
                kind: MediaKind, control: VideoPhases.PhaseControl? = nil, rvfcSupported: Bool) {
        self.kind = kind
        self.source = source
        self.headers = headers
        self.control = control ?? VideoPhases.PhaseControl(kind: kind)
        self.host = WebVideoBridgeHost(id: id, rvfcSupported: rvfcSupported)
    }

    public var id: UInt32 { lock.withLock { host.id } }

    internal var hasElement: Bool { lock.withLock { host.hasElement } }

    /// A mounted browser host transfers byte streams in chunks directly
    /// into Blob parts. Standalone command clients retain data URL support.
    internal func configureDOM(rvfcSupported: Bool) {
        lock.withLock {
            streamViaBlob = true
            if !host.hasElement { host.rvfcSupported = rvfcSupported }
        }
    }

    private func driveLocked(now: Double, pushVideo: Bool) -> Bool {
        if streamViaBlob, case .stream = source {
            let source = self.source, headers = self.headers
            return WebVideo.runWebTurn(&control, validate: { WebVideo.validateSource(source, headers: headers) },
                                       host: &host, now: now, pushVideo: pushVideo)
        }
        return WebVideo.runWebTurn(&control, source: source, headers: headers,
                                   host: &host, now: now, pushVideo: pushVideo)
    }

    /// Validates the source up front so a header-carrying request fails before any element
    /// exists (`created`). Returns whether the clip is still viable.
    @discardableResult
    public func created() -> Bool {
        lock.withLock {
            if case .failure(let err) = WebVideo.validateSource(source, headers: headers) {
                control.fail(.custom(err.message))
                return false
            }
            return true
        }
    }

    /// Feeds a handle event (play, pause, seek, rate, ...) to the phase machine.
    public func send(_ event: VideoPhases.PhaseEvent) {
        lock.withLock { _ = VideoPhases.phaseStep(&control, event) }
    }

    /// Edits the control directly (muted, volume, looping), as the handle does.
    public func edit(_ body: (inout VideoPhases.PhaseControl) -> Void) {
        lock.withLock { body(&control) }
    }

    public var snapshot: VideoPhases.PhaseControl { lock.withLock { control } }
    public var state: PlayerState { lock.withLock { control.state } }
    public var isSeeking: Bool { lock.withLock { control.isSeeking } }
    public var presentedTime: Double? { lock.withLock { control.presented } }

    /// The element's live position while playing (`live_time`).
    public func liveTime(live: Bool) -> Double? {
        guard live else { return nil }
        return lock.withLock {
            guard host.hasElement else { return nil }
            return control.clampTime(host.currentTime)
        }
    }

    /// Runs one turn without a surface (DOM event, audio tick) (`drive`).
    @discardableResult
    public func drive(now: Double) -> Bool {
        lock.withLock {
            host.surfacePush = nil
            return driveLocked(now: now, pushVideo: false)
        }
    }

    /// Reconciles handle edits right away so `play()` runs inside the user's gesture (`apply`).
    @discardableResult
    public func apply(now: Double, playbackEnabled: Bool = MediaPlaybackGate.isEnabled) -> Bool {
        guard playbackEnabled else { return false }
        let should = lock.withLock { kind == .audio || host.hasElement || control.isPlaying }
        return should ? drive(now: now) : false
    }

    /// Runs one video pull, pushing a new frame through `push` when the element has one (`pull`).
    @discardableResult
    public func pull(now: Double, push: @escaping (WebVideoFrame, UInt64) -> Result<Void, PhaseErrorMessage>) -> Bool {
        lock.withLock {
            host.surfacePush = push
            defer { host.surfacePush = nil }
            return driveLocked(now: now, pushVideo: true)
        }
    }

    /// The next wake deadline (`due`).
    public func due(now: Double) -> Double? {
        lock.withLock { WebVideo.nextDue(control, rvfcSupported: host.isRvfcSupported, now: now) }
    }

    /// Records the page's report for this clip's element.
    @discardableResult
    public func ingest(_ report: WebVideoReport) -> Bool {
        lock.withLock { host.ingest(report) }
    }

    /// Applies a rejected `play()` promise (`start_play`'s rejection branch). Returns true when the
    /// clip changed and should be driven.
    @discardableResult
    public func playRejected(playId: UInt64, name: String, message: String) -> Bool {
        lock.withLock {
            guard host.isCurrentPlay(playId) else { return false }
            return WebVideo.applyPlayError(&control, WebVideo.classifyPlayError(name: name, message: message))
        }
    }

    /// Drains queued DOM commands for the page.
    public func takeCommands() -> [WebVideoCommand] {
        lock.withLock { host.takeCommands() }
    }

    /// Headless metadata probing isn't available in a browser (`probe`).
    public static func probe(_ source: MediaSource, headers: [(name: String, value: String)]) -> Result<VideoPhases.PhaseMeta, PhaseErrorMessage> {
        if case .failure(let err) = WebVideo.validateSource(source, headers: headers) { return .failure(err) }
        return .failure(PhaseErrorMessage("headless media probing isn't supported on web"))
    }

    /// Headless frame decoding isn't available in a browser (`decode`).
    public static func decode(_ source: MediaSource, headers: [(name: String, value: String)]) -> Result<ByteFrame, PhaseErrorMessage> {
        if case .failure(let err) = WebVideo.validateSource(source, headers: headers) { return .failure(err) }
        return .failure(PhaseErrorMessage("headless video decoding isn't supported on web"))
    }
}

/// Routes page reports to clips by element id and keeps the audio clips that playback
/// enablement must start (`AUDIO`, `created`, `enable`).
public enum WebVideoRegistry {
    private final class Weak: @unchecked Sendable {
        weak var clip: WebVideoClip?
        init(_ clip: WebVideoClip) { self.clip = clip }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var clips: [UInt32: Weak] = [:]
    nonisolated(unsafe) private static var lastID: UInt32 = 0

    /// A fresh element id.
    public static func nextID() -> UInt32 {
        lock.withLock {
            repeat { lastID &+= 1 } while lastID == 0 || clips[lastID]?.clip != nil
            return lastID
        }
    }

    /// Registers a clip and validates its source; audio clips start at once when playback is enabled.
    public static func register(_ clip: WebVideoClip, now: Double, playbackEnabled: Bool = MediaPlaybackGate.isEnabled) {
        lock.withLock {
            clips = clips.filter { $0.value.clip != nil }
            clips[clip.id] = Weak(clip)
        }
        guard clip.created() else { return }
        if clip.kind == .audio && playbackEnabled { clip.drive(now: now) }
    }

    public static func clip(_ id: UInt32) -> WebVideoClip? {
        lock.withLock { clips[id]?.clip }
    }

    private static func live() -> [WebVideoClip] {
        lock.withLock { clips.keys.sorted().compactMap { clips[$0]?.clip } }
    }

    /// Playback became allowed: drive every registered audio clip (`enable`).
    public static func enable(now: Double) {
        for clip in live() where clip.kind == .audio { clip.drive(now: now) }
    }

    /// A page report: record it, drive the clip and wake windows drawing video (the DOM listener).
    @discardableResult
    public static func ingest(_ report: WebVideoReport, now: Double) -> Bool {
        guard let clip = clip(report.id), clip.ingest(report) else { return false }
        clip.drive(now: now)
        if clip.kind == .video { clip.onWake?() }
        return true
    }

    /// A rejected `play()` promise for element `id`.
    @discardableResult
    public static func playRejected(id: UInt32, playId: UInt64, name: String, message: String, now: Double) -> Bool {
        guard let clip = clip(id), clip.playRejected(playId: playId, name: name, message: message) else { return false }
        clip.drive(now: now)
        return true
    }

    /// Every live clip's queued commands, by element id.
    public static func takeCommands() -> [WebVideoCommand] {
        live().flatMap { $0.takeCommands() }
    }

    /// Forgets every clip (host teardown, tests).
    public static func reset() {
        lock.withLock { clips.removeAll() }
    }
}

#if os(WASI)
extension NativeSurface {
    /// Shows the current decoded frame of a browser `<video>` element, copied into a pooled
    /// `Rgba8Unorm` texture when the page imports it (`push_web_video`).
    public func pushWebVideo(_ frame: WebVideoFrame, frameId: UInt64) {
        replaceFrame(NativeSurfaceVideoFrame(
            id: frameId, size: (frame.width, frame.height), format: .rgba, color: .srgb,
            orient: .up, source: .webVideo(frame)))
    }
}

extension WebVideoClip {
    /// `pull` into a `NativeSurface`.
    @discardableResult
    public func pull(now: Double, surface: NativeSurface) -> Bool {
        pull(now: now) { [weak surface] frame, frameId in
            surface?.pushWebVideo(frame, frameId: frameId)
            return .success(())
        }
    }
}
#endif

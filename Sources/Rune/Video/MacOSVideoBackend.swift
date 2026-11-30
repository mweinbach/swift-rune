import Foundation
#if canImport(AVFoundation) && !os(watchOS)
@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
#endif

/// Native video/audio player driving a `NativeSurface` (`rune::Player`).
public final class Player: @unchecked Sendable, SurfaceVideoAttachment, CustomStringConvertible, CustomDebugStringConvertible {
    public static let parkedPlayerLimit: Int = 4
    public static let posterMaxDimension: CGFloat = 1920.0
    public static let maxPosterWorkers: Int = 2
    public static let audioTickSeconds: Double = 0.05

    #if !os(WASI)
    // A known file error must reach a sleeping window even when the global worker pool is busy.
    private static let fileProbeQueue = DispatchQueue(label: "Rune.media.fileProbe", qos: .userInitiated)
    // Bounded worker semaphore for poster/metadata background decodes (`MAX_POSTER_WORKERS = 2`, `r456`).
    private static let posterWorkerGate = DispatchSemaphore(value: maxPosterWorkers)
    #endif

    private final class Inner: @unchecked Sendable, SurfaceVideoAttachment, HeadlessVideoDriver {
        let lock = NSLock()
        let key: UInt64
        let inferAudio: Bool
        weak var surface: NativeSurface?
        var request: MediaRequest
        var meta: VideoMeta
        var orient: Orient = .up
        var state: PlayerState = .loading
        var currentTime: Double = 0.0
        /// Media presentation timestamp of the picture currently shown on `surface` (`Player::presented_time`, `#2051`).
        var presentedTime: Double? = nil
        var lastHeadlessClock: Double? = nil
        var nextFrameId: UInt64 = 1
        var seekGen: UInt64 = 0
        var generation: UInt64 = 0
        var lastDecodedTime: Double? = nil
        var waker: WakerSlot = WakerSlot()
        var machine: VideoPhases.Machine
        var turnState: VideoTurnState = VideoTurnState()
        var lastTurnSeekGen: UInt64 = 0
        var hasLoadedMeta: Bool = false
        var missingFileError: String?
        var didAttemptHeadlessAudioProbe: Bool = false
        var lastNotifiedState: PlayerState? = .loading
        var placeholderPushed: Bool = false
        var cursor: VideoPhases.FrameCursor = .offBoundary
        var snapAttemptSeq: UInt64 = 0

        #if canImport(AVFoundation) && !os(watchOS)
        weak var player: Player?
        var asset: AVURLAsset?
        var avPlayer: AVPlayer?
        var avItem: AVPlayerItem?
        var videoOutput: AVPlayerItemVideoOutput?
        var statusObs: NSKeyValueObservation?
        var endObserver: NSObjectProtocol?
        var audioTimer: DispatchSourceTimer?
        var heldImageGenerator: AVAssetImageGenerator?
        var isParked: Bool = false
        var lastParkedUsedAt: ContinuousClock.Instant = .now
        var shownCM: CMTime? = nil
        var suppressCM: CMTime? = nil
        #elseif canImport(CRuneMedia)
        var decoder: DesktopMediaDecoder?
        var mediaTimer: DispatchSourceTimer?
        #if os(Windows)
        // Ordinary playback publishes at the next draw. One queued picture is enough
        // to wake a visible window and bounds the work of clips that leave its viewport.
        var pendingPicture: (frame: NativeSurfaceVideoFrame, time: Double, ready: ContinuousClock.Instant)?
        var pendingVideoEnd: (time: Double, ready: ContinuousClock.Instant)?
        var pictureDue: ContinuousClock.Instant?
        var lastVideoPull: ContinuousClock.Instant?
        var waitingForPull = false
        var resumingVideo = false
        var openRequested = false
        var checkParkScheduled = false
        #endif
        let frameWaker = WakerSlot()
        let transportLock = NSRecursiveLock()
        let mediaQueue = DispatchQueue(label: "Rune.media.playback", qos: .userInitiated)
        #endif

        var videoKey: UInt64 { key }

        init(key: UInt64, request: MediaRequest, inferAudio: Bool) {
            self.key = key
            self.inferAudio = inferAudio
            self.request = request
            self.meta = VideoMeta(kind: request.kind, duration: nil, size: nil, hasSound: false)
            self.machine = VideoPhases.Machine(
                isAudio: request.kind == .audio,
                playing: request.playing,
                looping: request.looping,
                muted: request.muted,
                volume: request.volume,
                rate: request.rate
            )
            if let seek = request.seek {
                self.currentTime = max(0.0, seek.time)
                self.seekGen = seek.generation
            }
        }

        deinit {
            #if canImport(AVFoundation) && !os(watchOS)
            lock.lock()
            let timer = audioTimer
            audioTimer = nil
            statusObs = nil
            let obs = endObserver
            endObserver = nil
            let avp = avPlayer
            avPlayer = nil
            lock.unlock()
            timer?.cancel()
            if let obs { NotificationCenter.default.removeObserver(obs) }
            avp?.pause()
            #elseif canImport(CRuneMedia)
            mediaTimer?.cancel()
            #endif
        }

        func failWhileLocked(_ message: String) {
            guard !state.isFailed else { return }
            // A backend step can record its error before returning the effect that publishes it.
            let reason = machine.failed ?? message
            state = .failed(reason)
            request.playing = false
            machine.failed = reason
            presentedTime = nil
            generation &+= 1
        }

        func finishMissingFileProbeWhileLocked() -> Bool {
            guard let message = missingFileError else { return false }
            missingFileError = nil
            guard !hasLoadedMeta, machine.failed == nil else { return false }
            failWhileLocked(message)
            return true
        }

        func snapshot() -> VideoSnapshot {
            lock.lock()
            defer { lock.unlock() }
            return VideoSnapshot(
                kind: meta.kind == .audio ? .audio : .video,
                state: state,
                time: currentTime,
                duration: meta.duration,
                size: meta.size,
                rate: request.rate,
                looping: request.looping,
                muted: request.muted
            )
        }

        func pull(clock: Double, wake: (@Sendable () -> Void)?) -> VideoPullResult {
            #if canImport(AVFoundation) && !os(watchOS)
            if MediaPlaybackGate.isEnabled, let player {
                return player.pull(clock: clock, wake: wake)
            }
            #endif
            return Player.pullInner(self, surface: surface, clock: clock, wake: wake)
        }

        func advanceHeadless(to now: Double) {
            Player.advanceHeadlessInner(self, surface: surface, to: now)
        }

        func resetHeadlessClock() {
            lock.lock()
            if lastHeadlessClock != nil {
                lastHeadlessClock = 0.0
            }
            lock.unlock()
        }
    }

    private let inner: Inner
    public let surface: NativeSurface

    public var videoKey: UInt64 { inner.key }

    /// The media source configured for this player (`Player::source`).
    public var source: MediaSource {
        inner.lock.lock()
        defer { inner.lock.unlock() }
        return inner.request.source
    }

    public var description: String {
        inner.lock.lock()
        let kind = inner.meta.kind
        let src = inner.request.source
        let st = inner.state
        let t = inner.currentTime
        let headerNames = inner.request.headers.map(\.name)
        inner.lock.unlock()
        return "Player(kind: \(kind), source: \(src), state: \(st), time: \(t), headers: \(headerNames))"
    }

    public var debugDescription: String {
        description
    }

    // Global LRU registry for parked players so memory stays bounded (`PARKED_PLAYERS = 4`).
    private static let parkedLock = NSLock()
    private nonisolated(unsafe) static var parkedPlayers: [ObjectIdentifier: WeakPlayer] = [:]
    private static let heldScratchThreadKey = "rune.video.parkedHeldScratch"
    private static let keptHookThreadKey = "rune.video.parkedKeptHook"
    private final class HeldScratch {
        var players: [Player] = []
    }
    private final class WeakPlayer {
        weak var player: Player?
        var touchedAt: ContinuousClock.Instant
        init(_ player: Player) {
            self.player = player
            self.touchedAt = .now
        }
    }

    public convenience init(_ request: MediaRequest) {
        self.init(request, inferAudio: false)
    }

    private init(_ request: MediaRequest, inferAudio: Bool) {
        let key = UInt64.random(in: 1...UInt64.max)
        self.inner = Inner(key: key, request: request, inferAudio: inferAudio)
        self.surface = NativeSurface(id: key)
        self.inner.surface = self.surface
        #if canImport(AVFoundation) && !os(watchOS)
        self.inner.player = self
        #endif
        self.surface.withVideo(self.inner)
        #if canImport(CRuneMedia)
        if !MediaPlaybackGate.isEnabled {
            Self.pendingDesktopLock.withLock {
                Self.pendingDesktopPlayers.removeAll { $0.inner == nil }
                Self.pendingDesktopPlayers.append(WeakDesktopPlayer(inner))
            }
        }
        #endif
        if request.kind == .audio && !MediaPlaybackGate.isEnabled {
            VideoHeadless.registerAudio(inner)
        }
        #if canImport(AVFoundation) && !os(watchOS)
        Self.pendingAppleLock.withLock {
            if !MediaPlaybackGate.isEnabled {
                Self.pendingApplePlayers.removeAll { $0.player == nil }
                Self.pendingApplePlayers.append(WeakPlayer(self))
            }
        }
        #endif
        probeAndInitialize()
    }

    public convenience init(
        source: MediaSource,
        playing: Bool = false,
        looping: Bool = false,
        muted: Bool = true,
        volume: Float = 1.0,
        rate: Float = 1.0
    ) {
        self.init(MediaRequest(
            source: source,
            kind: .video,
            playing: playing,
            looping: looping,
            muted: muted,
            volume: volume,
            rate: rate
        ), inferAudio: true)
    }

    public static func file(
        _ path: String,
        playing: Bool = false,
        looping: Bool = false,
        muted: Bool = true,
        volume: Float = 1.0,
        rate: Float = 1.0
    ) -> Player {
        Player(MediaRequest(
            source: .file(URL(fileURLWithPath: path)),
            playing: playing,
            looping: looping,
            muted: muted,
            volume: volume,
            rate: rate
        ))
    }

    public static func url(
        _ urlString: String,
        playing: Bool = false,
        looping: Bool = false,
        muted: Bool = true,
        volume: Float = 1.0,
        rate: Float = 1.0
    ) -> Player {
        let url = URL(string: urlString) ?? URL(fileURLWithPath: urlString)
        return Player(MediaRequest(
            source: .url(url),
            playing: playing,
            looping: looping,
            muted: muted,
            volume: volume,
            rate: rate
        ))
    }

    /// Audio-only player starting unmuted (`Player::audio`).
    public static func audio(
        _ source: MediaSource,
        playing: Bool = false,
        looping: Bool = false,
        muted: Bool = false,
        volume: Float = 1.0,
        rate: Float = 1.0
    ) -> Player {
        Player(MediaRequest(
            source: source,
            kind: .audio,
            playing: playing,
            looping: looping,
            muted: muted,
            volume: volume,
            rate: rate
        ))
    }

    /// Audio-only player parsed from file path or URL (`Player::audio`).
    public static func audio(
        _ pathOrUrl: String,
        playing: Bool = false,
        looping: Bool = false,
        muted: Bool = false,
        volume: Float = 1.0,
        rate: Float = 1.0
    ) -> Player {
        audio(MediaSource.parse(pathOrUrl), playing: playing, looping: looping, muted: muted, volume: volume, rate: rate)
    }

    /// Builds a `MediaRequest` with optional HTTP headers (`Player::request`).
    public static func request(_ urlString: String) -> MediaRequest {
        let url = URL(string: urlString) ?? URL(fileURLWithPath: urlString)
        return MediaRequest(source: .url(url), kind: .video)
    }

    // MARK: - Playback Controls

    public func play() {
        var needsAttach = false
        inner.lock.lock()
        if case .failed = inner.state {
            inner.lock.unlock()
            return
        }
        inner.request.playing = true
        if case .ended = inner.state {
            inner.currentTime = 0.0
            inner.seekGen &+= 1
            inner.request.seek = (0.0, inner.seekGen)
        }
        let playEffects = inner.machine.apply(.play, at: currentClockLocked())
        if inner.state == .ready || inner.state == .ended {
            inner.state = .playing
        }
        if !MediaPlaybackGate.isEnabled {
            inner.lastHeadlessClock = VideoHeadless.virtualClock
        } else {
            needsAttach = true
        }
        inner.generation &+= 1
        inner.lock.unlock()

        applyMachineEffects(playEffects)
        if needsAttach {
            schedulePlaybackWork { [weak self] in
                self?.synchronizePlayback()
            }
        }
        settleStateWaker()
    }

    public func pause() {
        var needsSync = false
        inner.lock.lock()
        if case .failed = inner.state {
            inner.lock.unlock()
            return
        }
        inner.request.playing = false
        let pauseEffects = inner.machine.apply(.pause, at: currentClockLocked())
        if case .playing = inner.state {
            inner.state = .ready
        }
        inner.lastHeadlessClock = nil
        needsSync = MediaPlaybackGate.isEnabled
        inner.generation &+= 1
        inner.lock.unlock()

        applyMachineEffects(pauseEffects)
        if needsSync {
            schedulePlaybackWork { [weak self] in
                self?.synchronizePlayback()
            }
        }
        settleStateWaker()
    }

    public func toggle() {
        if isPlaying { pause() } else { play() }
    }

    public func seek(to seconds: Double) {
        performSeek(to: seconds, exact: true)
    }

    /// Keyframe-only fast seek for responsive scrubbing (`Player::seek_fast`, `#1940`).
    ///
    /// On macOS (`AVPlayer`) seeks with infinite tolerances (`CMTime.positiveInfinity`).
    /// Headless runs treat it identically to `seek(to:)`. Keeps playing if it was playing.
    public func seekFast(to seconds: Double) {
        performSeek(to: seconds, exact: false)
    }

    private func performSeek(to seconds: Double, exact: Bool) {
        let clampedInput = seconds.isFinite ? max(0.0, seconds) : 0.0
        var shouldDecodeHeadless = false
        inner.lock.lock()
        if case .failed = inner.state {
            inner.lock.unlock()
            return
        }
        let target: Double
        if let dur = inner.meta.duration {
            target = min(clampedInput, max(0.0, dur))
        } else {
            target = clampedInput
        }
        inner.currentTime = target
        inner.seekGen &+= 1
        inner.request.seek = (target, inner.seekGen)
        inner.request.seekExact = exact
        inner.cursor = .offBoundary
        let seekEffects = inner.machine.apply(exact ? .seek(target) : .seekFast(target), at: currentClockLocked())
        if case .ended = inner.state {
            inner.state = inner.request.playing ? .playing : .ready
        }
        inner.lastDecodedTime = nil
        #if os(Windows) && canImport(CRuneMedia)
        inner.pendingPicture = nil
        inner.pendingVideoEnd = nil
        inner.waitingForPull = false
        #endif
        shouldDecodeHeadless = !MediaPlaybackGate.isEnabled && (inner.meta.kind == .video)
        inner.generation &+= 1
        inner.lock.unlock()

        applyMachineEffects(seekEffects)
        if shouldDecodeHeadless {
            decodeHeadlessFrame(at: target)
        } else if MediaPlaybackGate.isEnabled {
            schedulePlaybackWork { [weak self] in
                #if canImport(CRuneMedia)
                // The serial transport queue consumes the newest pending seek generation.
                self?.synchronizePlayback()
                #else
                self?.synchronizePlayback(seekTo: target, exact: exact)
                #endif
            }
        }
        settleStateWaker()
    }

    /// Pauses playback and steps by `frames` video pictures (positive forward, negative backward),
    /// clamped to the clip's first and last frames (`Player::step`, `#2051`, `#2286`).
    ///
    /// Stepping by `0` pauses without seeking. No-op for audio clips or failed clips.
    public func step(by frames: Int32) {
        inner.lock.lock()
        if inner.meta.kind == .audio || inner.state.isFailed {
            inner.lock.unlock()
            return
        }
        let wasPlaying = inner.request.playing || inner.state == .playing
        if inner.request.playing || inner.state == .playing || inner.state == .ended {
            inner.request.playing = false
            inner.state = inner.hasLoadedMeta ? .ready : inner.state
            inner.machine.playing = false
            inner.machine.ended = false
            inner.lastHeadlessClock = nil
        }
        guard frames != 0 else {
            inner.generation &+= 1
            inner.lock.unlock()
            if MediaPlaybackGate.isEnabled {
                schedulePlaybackWork { [weak self] in self?.synchronizePlayback() }
            }
            settleStateWaker()
            return
        }

        let base = inner.machine.settle.isWaiting ? inner.currentTime : (inner.presentedTime ?? inner.currentTime)
        let target: Double
        let clampedDelta: Int32
        if inner.hasLoadedMeta {
            guard let (nextIdx, delta) = inner.meta.stepFrom(base, frames: frames) else {
                // Already at the clamped clip end while paused -> no-op (never enters isSeeking).
                inner.lock.unlock()
                if wasPlaying && MediaPlaybackGate.isEnabled {
                    schedulePlaybackWork { [weak self] in self?.synchronizePlayback() }
                }
                return
            }
            target = inner.meta.frameTime(for: nextIdx)
            clampedDelta = delta
        } else {
            target = max(0.0, base + Double(frames) * VIDEO_DEFAULT_FRAME)
            clampedDelta = frames
        }

        inner.currentTime = target
        inner.seekGen &+= 1
        inner.request.seek = (target, inner.seekGen)
        inner.request.seekExact = true
        inner.lastDecodedTime = nil
        inner.machine.time = target
        if MediaPlaybackGate.isEnabled {
            inner.machine.settle.seek(to: target, exact: true, now: currentClockLocked())
        }
        let shouldDecodeHeadless = !MediaPlaybackGate.isEnabled
        inner.generation &+= 1
        inner.lock.unlock()

        if shouldDecodeHeadless {
            decodeHeadlessFrame(at: target)
        } else {
            schedulePlaybackWork { [weak self] in
                self?.performLiveStep(frames: clampedDelta, fallbackTarget: target)
            }
        }
        settleStateWaker()
    }

    /// Routes sound to the platform audio output device UID (`Player::set_output_device`, `#1896`).
    /// `nil` or empty string follows the system output.
    public func setOutputDevice(_ uid: String?) {
        let normalized = uid.flatMap { $0.isEmpty ? nil : $0 }
        let changed: Bool = inner.lock.withLock {
            guard inner.request.outputDevice != normalized else { return false }
            inner.request.outputDevice = normalized
            inner.generation &+= 1
            return true
        }
        guard changed else { return }
        if MediaPlaybackGate.isEnabled {
            schedulePlaybackWork { [weak self] in
                self?.synchronizePlayback()
            }
        }
    }

    public func setLooping(_ looping: Bool) {
        var restartNeeded = false
        inner.lock.lock()
        inner.request.looping = looping
        let effects = inner.machine.apply(.setLooping(looping), at: currentClockLocked())
        if case .ended = inner.state, looping {
            inner.state = .playing
            inner.request.playing = true
            inner.currentTime = 0.0
            inner.lastDecodedTime = nil
            if !MediaPlaybackGate.isEnabled {
                inner.lastHeadlessClock = VideoHeadless.virtualClock
            }
            restartNeeded = true
        }
        if effects.contains(where: { if case .restart = $0 { return true }; return false }) {
            restartNeeded = true
        }
        inner.generation &+= 1
        inner.lock.unlock()

        if restartNeeded {
            if MediaPlaybackGate.isEnabled {
                schedulePlaybackWork { [weak self] in
                    self?.synchronizePlayback(seekTo: 0.0)
                }
            } else if inner.meta.kind == .video {
                decodeHeadlessFrame(at: 0.0)
            }
        }
        inner.waker.wake()
    }

    public func setMuted(_ muted: Bool) {
        inner.lock.lock()
        inner.request.muted = muted
        let muteEffects = inner.machine.apply(.setMuted(muted), at: currentClockLocked())
        inner.generation &+= 1
        inner.lock.unlock()
        applyMachineEffects(muteEffects)
        if MediaPlaybackGate.isEnabled {
            schedulePlaybackWork { [weak self] in
                self?.synchronizePlayback()
            }
        }
    }

    /// Registers a state-change waker (`Player::set_waker`). Fires immediately once if already loaded or failed.
    public func setWaker(_ callback: (@Sendable () -> Void)?) {
        let (previous, notify) = inner.lock.withLock {
            let previous = inner.waker.replace(with: callback)
            inner.lastNotifiedState = inner.state
            return (previous, inner.state != .loading)
        }
        withExtendedLifetime(previous) {}
        if notify { callback?() }
    }

    internal func settleStateWaker() {
        Self.settleStateWakerInner(inner)
    }

    private static func settleStateWakerInner(_ inner: Inner) {
        let callback: (@Sendable () -> Void)? = inner.lock.withLock {
            guard inner.state != inner.lastNotifiedState else { return nil }
            inner.lastNotifiedState = inner.state
            return inner.waker.current
        }
        callback?()
    }

    public func setVolume(_ volume: Float) {
        guard volume.isFinite else { return }
        let clamped = min(max(0.0, volume), 1.0)
        inner.lock.lock()
        inner.request.volume = clamped
        let effects = inner.machine.apply(.setVolume(clamped), at: currentClockLocked())
        inner.generation &+= 1
        inner.lock.unlock()
        applyMachineEffects(effects)
        if MediaPlaybackGate.isEnabled {
            schedulePlaybackWork { [weak self] in
                self?.synchronizePlayback()
            }
        }
    }

    public func setRate(_ rate: Float) {
        guard rate.isFinite && rate > 0.0 else { return }
        let clamped = min(max(rate, 0.01), 64.0)
        inner.lock.lock()
        inner.request.rate = clamped
        let effects = inner.machine.apply(.setRate(clamped), at: currentClockLocked())
        inner.generation &+= 1
        inner.lock.unlock()
        applyMachineEffects(effects)
        if MediaPlaybackGate.isEnabled {
            schedulePlaybackWork { [weak self] in
                self?.synchronizePlayback()
            }
        }
    }

    /// Preloads the first frame off the main thread in windowed mode (`Player::preload`).
    public func preload() {
        #if canImport(AVFoundation) && !os(watchOS)
        guard MediaPlaybackGate.isEnabled else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            Self.posterWorkerGate.wait()
            defer { Self.posterWorkerGate.signal() }
            guard let self else { return }
            self.inner.lock.lock()
            let t = self.inner.currentTime
            let needDecode = self.inner.meta.kind == .video && self.surface.currentFrame() == nil
            self.inner.lock.unlock()
            if needDecode {
                self.decodeHeadlessFrame(at: t)
            }
        }
        #elseif canImport(CRuneMedia)
        guard MediaPlaybackGate.isEnabled else { return }
        inner.mediaQueue.async { [inner] in
            guard let surface = inner.surface, surface.currentFrame() == nil else { return }
            #if os(Windows)
            Self.openDesktop(inner)
            #endif
            Self.synchronizeDesktop(inner, seek: nil)
        }
        #endif
    }

    /// True if this is an audio-only player (`Player::is_audio`).
    public var isAudio: Bool {
        inner.lock.lock()
        defer { inner.lock.unlock() }
        return inner.meta.kind == .audio
    }

    /// Whether the loaded clip has an audio track (`Player::has_sound`), or `nil` while loading.
    public var hasSound: Bool? {
        openHeadlessAudioIfNeeded()
        inner.lock.lock()
        defer { inner.lock.unlock() }
        return inner.hasLoadedMeta ? inner.meta.hasSound : nil
    }

    // MARK: - Inspection

    public var state: PlayerState {
        openHeadlessAudioIfNeeded()
        inner.lock.lock()
        defer { inner.lock.unlock() }
        return inner.state
    }

    /// Whether a `seek`, `seekFast`, or `step` is still waiting for its picture to land (`Player::is_seeking`, `#1940`).
    /// Returns `false` in headless runs, on failed clips, or once the picture has landed.
    public var isSeeking: Bool {
        guard MediaPlaybackGate.isEnabled else { return false }
        inner.lock.lock()
        defer { inner.lock.unlock() }
        guard !inner.state.isFailed else { return false }
        return inner.machine.settle.isWaiting
    }

    public var time: Double {
        openHeadlessAudioIfNeeded()
        inner.lock.lock()
        defer { inner.lock.unlock() }
        return inner.currentTime
    }

    /// Media presentation timestamp (in seconds) of the video picture currently shown on `surface`
    /// (`Player::presented_time`, `#2051`). `nil` before any picture lands, for audio, or on failed clips.
    public var presentedTime: Double? {
        inner.lock.lock()
        defer { inner.lock.unlock() }
        guard inner.meta.kind == .video, !inner.state.isFailed else { return nil }
        return inner.presentedTime
    }

    public var duration: Double? {
        openHeadlessAudioIfNeeded()
        inner.lock.lock()
        defer { inner.lock.unlock() }
        return inner.meta.duration
    }

    /// Nominal duration of one video frame in seconds, once loaded (`Player::frame_duration`, `#2051`).
    /// `nil` before loading, for audio clips, or when the video stream reports no valid positive frame rate.
    public var frameDuration: Double? {
        inner.lock.lock()
        defer { inner.lock.unlock() }
        guard inner.meta.kind == .video, inner.hasLoadedMeta else { return nil }
        return inner.meta.reportedFrameDuration
    }

    public var size: (UInt32, UInt32)? {
        inner.lock.lock()
        defer { inner.lock.unlock() }
        return inner.meta.size
    }

    /// Display size in pixels with orientation applied (`Player::natural_size`).
    public var naturalSize: (UInt32, UInt32)? { size }

    /// The audio output device UID last set, or `nil` when following the system output (`Player::output_device`, `#1896`).
    public var outputDevice: String? {
        inner.lock.lock()
        defer { inner.lock.unlock() }
        return inner.request.outputDevice
    }

    public var orient: Orient {
        inner.lock.lock()
        defer { inner.lock.unlock() }
        return inner.orient
    }

    public var isPlaying: Bool {
        inner.lock.lock()
        defer { inner.lock.unlock() }
        switch inner.state {
        case .failed, .ended:
            return false
        case .playing:
            return true
        case .loading, .ready:
            return inner.request.playing
        }
    }

    public var isLooping: Bool {
        inner.lock.lock()
        defer { inner.lock.unlock() }
        return inner.request.looping
    }

    public var isMuted: Bool {
        inner.lock.lock()
        defer { inner.lock.unlock() }
        return inner.request.muted
    }

    public var volume: Float {
        inner.lock.lock()
        defer { inner.lock.unlock() }
        return inner.request.volume
    }

    public var rate: Float {
        inner.lock.lock()
        defer { inner.lock.unlock() }
        return inner.request.rate
    }

    public var meta: VideoMeta {
        inner.lock.lock()
        defer { inner.lock.unlock() }
        return inner.meta
    }

    public func snapshot() -> VideoSnapshot {
        openHeadlessAudioIfNeeded()
        return inner.snapshot()
    }

    // MARK: - `SurfaceVideoAttachment` & Pull

    public func pull(clock: Double, wake: (@Sendable () -> Void)?) -> VideoPullResult {
        #if canImport(AVFoundation) && !os(watchOS)
        if MediaPlaybackGate.isEnabled {
            if let wake { inner.waker.set(wake) }
            driveLiveOnPull()
            return Self.finalizePull(inner, surface: surface)
        }
        #endif
        return Self.pullInner(inner, surface: surface, clock: clock, wake: wake)
    }

    private static func pullInner(
        _ inner: Inner,
        surface: NativeSurface?,
        clock: Double,
        wake: (@Sendable () -> Void)?
    ) -> VideoPullResult {
        if let wake {
            inner.waker.set(wake)
            #if canImport(CRuneMedia)
            if MediaPlaybackGate.isEnabled { inner.frameWaker.set(wake) }
            #endif
        }

        if !MediaPlaybackGate.isEnabled {
            advanceHeadlessInner(inner, surface: surface, to: clock)
        }
        #if os(Windows) && canImport(CRuneMedia)
        if MediaPlaybackGate.isEnabled, let surface { takeWindowsPicture(inner, surface: surface) }
        #endif

        return finalizePull(inner, surface: surface, canWaitForWake: wake != nil)
    }

    private static func finalizePull(_ inner: Inner, surface: NativeSurface?, canWaitForWake: Bool = false) -> VideoPullResult {
        var needPlaceholder = false
        inner.lock.lock()
        let active: Bool
        switch inner.state {
        case .playing, .loading:
            active = true
        case .failed:
            active = false
            if !inner.placeholderPushed && (surface?.currentFrame() == nil) {
                inner.placeholderPushed = true
                needPlaceholder = true
            }
        case .ready, .ended:
            active = inner.machine.settle.isWaiting
        }
        let gen = inner.generation &+ (surface?.generation ?? 0)
        #if os(Windows) && canImport(CRuneMedia)
        let live = MediaPlaybackGate.isEnabled
        let playing = inner.state == .playing
        let waitingForPicture = active && live && (playing || inner.state == .loading)
        let due = waitingForPicture ? inner.pictureDue : nil
        #endif
        inner.lock.unlock()

        if needPlaceholder, let surface {
            pushVideoPlaceholder(onto: surface)
        }
        #if os(Windows) && canImport(CRuneMedia)
        if waitingForPicture {
            if playing, surface?.windowsVideoLayers?.isPresenting == true {
                return VideoPullResult(active: false, generation: gen)
            }
            // Loading and already-due samples wake the UI after decode. A
            // future sample can arm the host at its own presentation deadline.
            let pending = due.flatMap { $0 > .now ? $0 : nil }
            return VideoPullResult(active: pending != nil || !canWaitForWake, generation: gen, due: pending)
        }
        #endif
        return VideoPullResult(active: active, generation: gen, due: nil)
    }

    // MARK: - Probing, Format Rules, and Headless Advancement

    /// Extracts lowercase extension strictly from the final path segment (ignoring host, query, fragment, trailing `.`).
    public static func extensionFromLastSegment(of source: MediaSource) -> String? {
        let raw: String
        switch source {
        case .file(let u):
            raw = u.path
        case .url(let u):
            guard let comps = URLComponents(url: u, resolvingAgainstBaseURL: false) else {
                return nil
            }
            // Reject bare host URLs with no path component (`https://host.ogg`)
            if comps.host != nil && (comps.path.isEmpty || comps.path == "/") {
                return nil
            }
            raw = comps.path
        }
        let segment = raw.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        guard !segment.isEmpty, let dot = segment.lastIndex(of: ".") else { return nil }
        let afterDot = segment.index(after: dot)
        guard afterDot < segment.endIndex else { return nil }
        let ext = String(segment[afterDot...]).lowercased()
        return ext.isEmpty ? nil : ext
    }

    /// Rejects unsupported formats matching `video/macos.rs` / `video/foreign.rs` parity rules.
    public static func unsupportedFormatReason(for source: MediaSource, oggAudioEnabled: Bool = false) -> String? {
        if let ext = extensionFromLastSegment(of: source) {
            if ext == "ogv" {
                return "unsupported video container .ogv (Ogg Theora)"
            }
            if (ext == "ogg" || ext == "webm") && !oggAudioEnabled {
                return "unsupported audio container .\(ext) (ogg-audio feature disabled)"
            }
        }
        let url = source.locationURL
        if url.isFileURL,
           FileManager.default.fileExists(atPath: url.path),
           let fh = try? FileHandle(forReadingFrom: url) {
            let head = (try? fh.read(upToCount: 4)) ?? Data()
            try? fh.close()
            if head.count >= 4 {
                let bytes = [UInt8](head)
                // "OggS" or EBML/WebM 0x1A 0x45 0xDF 0xA3
                if (bytes == [0x4F, 0x67, 0x67, 0x53] || bytes == [0x1A, 0x45, 0xDF, 0xA3]) && !oggAudioEnabled {
                    return "unsupported Ogg/WebM stream (ogg-audio feature disabled)"
                }
            }
        }
        return nil
    }

    private func probeAndInitialize() {
        let source: MediaSource
        let headers: [(name: String, value: String)]
        let kind: MediaKind
        inner.lock.lock()
        source = inner.request.source
        headers = inner.request.headers
        kind = inner.request.kind
        inner.lock.unlock()
        let url = source.locationURL

        if let reason = Self.unsupportedFormatReason(for: source) {
            markFailed(reason)
            return
        }

        if source.isFile && url.isFileURL && !FileManager.default.fileExists(atPath: url.path) {
            inner.lock.withLock { inner.missingFileError = "media file not found: \(url.path)" }
            let finishProbe: @Sendable () -> Void = { [weak inner] in
                guard let inner, inner.lock.withLock({ inner.finishMissingFileProbeWhileLocked() }) else { return }
                Self.settleStateWakerInner(inner)
            }
            #if os(WASI)
            WASIEventLoop.schedule(after: 0.02, finishProbe)
            #else
            Self.fileProbeQueue.asyncAfter(deadline: .now() + 0.02, execute: finishProbe)
            #endif
            return
        }

        #if canImport(AVFoundation) && !os(watchOS)
        if url.isFileURL, let host = url.host, !host.isEmpty, host.lowercased() != "localhost" {
            markFailed("unsupported file URL host: \(url.absoluteString)")
            return
        }
        var assetOptions: [String: Any] = [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        if source.isFile || url.isFileURL {
            // Restrict local media files to self-contained container data (`#1307`).
            assetOptions[AVURLAssetReferenceRestrictionsKey] = AVAssetReferenceRestrictions.forbidAll.rawValue
            #if os(macOS)
            assetOptions[AVURLAssetShouldSupportAliasDataReferencesKey] = false
            #endif
        } else if !headers.isEmpty {
            var headerDict: [String: String] = [:]
            for h in headers { headerDict[h.name] = h.value }
            assetOptions["AVURLAssetHTTPHeaderFieldsKey"] = headerDict
        }
        let asset = AVURLAsset(url: url, options: assetOptions)
        // Probe synchronously for local files so tests & initial layout see exact metadata/errors cleanly.
        if url.isFileURL {
            do {
                try loadAssetMetadataSynchronously(asset, requestedKind: kind)
            } catch {
                markFailed("\(error)")
                return
            }
        } else {
            inner.lock.lock()
            inner.asset = asset
            inner.lock.unlock()
            if MediaPlaybackGate.isEnabled {
                schedulePlaybackWork { [weak self] in
                    self?.synchronizePlayback()
                }
            }
        }
        #elseif canImport(CRuneMedia)
        if MediaPlaybackGate.isEnabled {
            #if os(Windows)
            // A window drawing the video (or an explicit preload) opens its live reader.
            if kind == .video { return }
            #endif
            // Native demuxer discovery may wait for a remote stream or device.
            inner.mediaQueue.async { [inner] in Self.openDesktop(inner) }
        } else if url.isFileURL {
            Self.openDesktop(inner)
        }
        #else
        markFailed("This build has no media playback backend for this platform")
        #endif
    }

    #if canImport(AVFoundation) && !os(watchOS)
    private func loadAssetMetadataSynchronously(_ asset: AVURLAsset, requestedKind: MediaKind) throws {
        let inferAudio = inner.inferAudio
        // Local metadata must be available synchronously for first-frame layout.
        final class Box: @unchecked Sendable {
            var error: Error?
            var duration: Double?
            var videoTrack: AVAssetTrack?
            var hasAudio: Bool = false
            var naturalSize: CGSize = .zero
            var preferredTransform: CGAffineTransform = .identity
            var reportedFrameDuration: Double? = nil
        }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                let isPlayable = try await asset.load(.isPlayable)
                guard isPlayable else {
                    throw NativeSurfaceError.importFailed("asset is not playable")
                }
                let cmDur = try await asset.load(.duration)
                if cmDur.isNumeric && !cmDur.isIndefinite {
                    box.duration = max(0.0, CMTimeGetSeconds(cmDur))
                }
                let vTracks = try await asset.loadTracks(withMediaType: .video)
                let aTracks = try await asset.loadTracks(withMediaType: .audio)
                box.hasAudio = !aTracks.isEmpty
                if requestedKind == .audio && aTracks.isEmpty {
                    throw NativeSurfaceError.importFailed("media has no playable audio track")
                }
                if requestedKind == .video && vTracks.isEmpty && (!inferAudio || aTracks.isEmpty) {
                    throw NativeSurfaceError.importFailed("media has no playable video track")
                }
                if let vt = vTracks.first {
                    box.videoTrack = vt
                    box.naturalSize = try await vt.load(.naturalSize)
                    box.preferredTransform = try await vt.load(.preferredTransform)
                    let minFD = try await vt.load(.minFrameDuration)
                    let minSec = CMTimeGetSeconds(minFD)
                    if minSec.isFinite && minSec > 0 {
                        box.reportedFrameDuration = minSec
                    } else {
                        let nominal = Double(try await vt.load(.nominalFrameRate))
                        if nominal.isFinite && nominal > 0 {
                            box.reportedFrameDuration = 1.0 / nominal
                        }
                    }
                }
            } catch {
                box.error = error
            }
            sem.signal()
        }
        sem.wait()
        if let err = box.error {
            throw err
        }

        let orient: Orient
        let uprightSize: (UInt32, UInt32)?
        let kind: MediaKind
        if requestedKind == .video, box.videoTrack != nil {
            kind = .video
            orient = Orient.fromTransform(box.preferredTransform)
            let w = UInt32(max(1, Int(abs(box.naturalSize.width).rounded())))
            let h = UInt32(max(1, Int(abs(box.naturalSize.height).rounded())))
            uprightSize = orient.upright(width: w, height: h)
        } else {
            kind = .audio
            orient = .up
            uprightSize = nil
        }

        let meta = VideoMeta(
            kind: kind,
            duration: box.duration,
            size: uprightSize,
            hasSound: box.hasAudio || kind == .audio,
            reportedFrameDuration: kind == .video ? box.reportedFrameDuration : nil
        )
        let (initialTime, shouldDecodePoster) = Self.commitLoadedMetadata(inner, meta: meta, orient: orient) { inner.asset = asset }

        if !MediaPlaybackGate.isEnabled {
            if shouldDecodePoster {
                decodeHeadlessFrame(at: initialTime)
            }
        } else {
            schedulePlaybackWork { [weak self] in
                self?.synchronizePlayback()
            }
        }
    }

    #endif

    private static func commitLoadedMetadata(_ inner: Inner, meta: VideoMeta, orient: Orient, attach: () -> Void) -> (Double, Bool) {
        inner.lock.lock()
        attach()
        inner.orient = orient
        inner.meta = meta
        inner.hasLoadedMeta = true
        inner.machine.isAudio = (meta.kind == .audio)
        inner.machine.duration = meta.duration
        inner.machine.run = .ready(duration: meta.duration)
        if let seek = inner.request.seek {
            let clamped = meta.duration.map { min(max(0.0, seek.time), max(0.0, $0)) } ?? max(0.0, seek.time)
            inner.currentTime = clamped
            inner.request.seek = (clamped, seek.generation)
            inner.machine.time = clamped
        }
        inner.state = inner.request.playing ? .playing : .ready
        let initialTime = inner.currentTime
        let shouldDecodePoster = (meta.kind == .video)
        inner.generation &+= 1
        inner.lock.unlock()
        settleStateWakerInner(inner)
        return (initialTime, shouldDecodePoster)
    }

    private func openHeadlessAudioIfNeeded() {
        #if canImport(AVFoundation) && !os(watchOS)
        guard !MediaPlaybackGate.isEnabled else { return }
        inner.lock.lock()
        let shouldProbe = (inner.meta.kind == .audio)
            && !inner.hasLoadedMeta
            && inner.machine.failed == nil
            && !inner.didAttemptHeadlessAudioProbe
            && !inner.request.source.isFile
        let asset = inner.asset
        if shouldProbe {
            inner.didAttemptHeadlessAudioProbe = true
        }
        inner.lock.unlock()
        guard shouldProbe, let asset else { return }
        do {
            try loadAssetMetadataSynchronously(asset, requestedKind: .audio)
        } catch {
            markFailed("\(error)")
        }
        #elseif canImport(CRuneMedia)
        guard !MediaPlaybackGate.isEnabled else { return }
        let needsOpen = inner.lock.withLock {
            guard inner.meta.kind == .audio, !inner.request.source.isFile, !inner.hasLoadedMeta, inner.machine.failed == nil,
                  !inner.didAttemptHeadlessAudioProbe else { return false }
            inner.didAttemptHeadlessAudioProbe = true
            return true
        }
        if needsOpen { Self.openDesktop(inner) }
        #endif
    }

    // MARK: - Test & State Helpers

    internal var sharedTokenForTest: AnyObject { inner }

    internal func setEndedForTest(at timeSeconds: Double) {
        inner.lock.lock()
        inner.currentTime = timeSeconds
        inner.state = .ended
        inner.request.playing = false
        inner.machine.time = timeSeconds
        inner.machine.ended = true
        inner.machine.playing = false
        inner.generation &+= 1
        inner.lock.unlock()
        settleStateWaker()
    }

    internal func clearSurfaceForPreloadTest() {
        inner.lock.lock()
        inner.lastDecodedTime = nil
        inner.lock.unlock()
        surface.clear()
    }

    internal func preloadPosterDirectForTest() {
        #if canImport(AVFoundation) && !os(watchOS) || canImport(CRuneMedia)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            self.inner.lock.lock()
            let t = self.inner.currentTime
            let needDecode = self.inner.meta.kind == .video && self.surface.currentFrame() == nil
            self.inner.lock.unlock()
            if needDecode {
                self.decodeHeadlessFrame(at: t)
            }
        }
        #endif
    }

    internal static func parkedLockFreeForTest() -> Bool {
        if parkedLock.try() {
            parkedLock.unlock()
            return true
        }
        return false
    }

    internal static func onKeptForTest(_ hook: (@Sendable () -> Void)?) {
        if let hook {
            RuneExecutionContext.locals[keptHookThreadKey] = hook
        } else {
            RuneExecutionContext.locals.removeObject(forKey: keptHookThreadKey)
        }
    }

    internal static func heldCapacityForTest() -> Int {
        (RuneExecutionContext.locals[heldScratchThreadKey] as? HeldScratch)?.players.capacity ?? 0
    }

    internal static func resetParkedForTest() {
        parkedLock.lock()
        parkedPlayers.removeAll()
        parkedLock.unlock()
        RuneExecutionContext.locals.removeObject(forKey: heldScratchThreadKey)
        RuneExecutionContext.locals.removeObject(forKey: keptHookThreadKey)
    }

    internal func openMetadataForTest(_ meta: VideoMeta) {
        inner.lock.lock()
        inner.meta = meta
        inner.hasLoadedMeta = true
        inner.machine.isAudio = (meta.kind == .audio)
        inner.machine.duration = meta.duration
        inner.machine.run = .ready(duration: meta.duration)
        if let seek = inner.request.seek {
            let clamped = meta.duration.map { min(max(0.0, seek.time), max(0.0, $0)) } ?? max(0.0, seek.time)
            inner.currentTime = clamped
            inner.request.seek = (clamped, seek.generation)
            inner.machine.time = clamped
        }
        if !inner.state.isFailed {
            inner.state = inner.request.playing ? .playing : .ready
        }
        inner.generation &+= 1
        inner.lock.unlock()
        settleStateWaker()
    }

    internal func failForTest(_ message: String) {
        markFailed(message)
    }

    internal func testFramesForTest(at timeSeconds: Double) -> (upright: ByteFrame, raw: ByteFrame, orient: Orient)? {
        #if canImport(AVFoundation) && !os(watchOS)
        inner.lock.lock()
        let asset = inner.asset
        let orient = inner.orient
        inner.lock.unlock()
        guard let asset else { return nil }
        guard let up = generateCGImageFrame(from: asset, at: timeSeconds, applyTransform: true),
              let raw = generateCGImageFrame(from: asset, at: timeSeconds, applyTransform: false) else {
            return nil
        }
        return (up, raw, orient)
        #else
        return nil
        #endif
    }

    internal static func parkedWithForTest(_ player: Player) -> [Player] {
        #if canImport(AVFoundation) && !os(watchOS)
        return parkPlayerReturningEvicted(player)
        #else
        return []
        #endif
    }

    internal func advanceHeadless(to now: Double) {
        Self.advanceHeadlessInner(inner, surface: surface, to: now)
    }

    private static func advanceHeadlessInner(_ inner: Inner, surface: NativeSurface?, to now: Double) {
        var decodeAt: Double? = nil
        var shouldSettleWaker = false

        #if canImport(CRuneMedia)
        let pendingRemote = inner.lock.withLock {
            !inner.hasLoadedMeta && !inner.request.source.isFile && !inner.state.isFailed
        }
        if pendingRemote { openDesktop(inner) }
        #endif
        inner.lock.lock()
        // Headless playback opens the clip synchronously on its first pull.
        if inner.finishMissingFileProbeWhileLocked() {
            inner.lock.unlock()
            settleStateWakerInner(inner)
            return
        }
        if case .failed = inner.state {
            inner.lock.unlock()
            return
        }
        if inner.request.playing {
            if case .ready = inner.state {
                inner.state = .playing
                shouldSettleWaker = true
            }
            let prevClock: Double
            if let prev = inner.lastHeadlessClock {
                prevClock = prev > now ? 0.0 : prev
            } else {
                prevClock = now
            }
            inner.lastHeadlessClock = now
            let dt = max(0.0, now - prevClock)
            var nextTime = inner.currentTime + dt * Double(inner.request.rate)
            if let dur = inner.meta.duration, dur > 0 {
                if nextTime >= dur - 1e-6 {
                    if inner.request.looping {
                        nextTime = nextTime.truncatingRemainder(dividingBy: dur)
                    } else {
                        nextTime = dur
                        inner.currentTime = dur
                        inner.state = .ended
                        inner.request.playing = false
                        inner.machine.ended = true
                        inner.machine.playing = false
                        shouldSettleWaker = true
                    }
                }
            }
            if case .playing = inner.state {
                inner.currentTime = nextTime
            }
            if inner.meta.kind == .video {
                let t = inner.currentTime
                if inner.lastDecodedTime == nil || abs(t - (inner.lastDecodedTime ?? -1)) >= (1.0 / 120.0) {
                    decodeAt = t
                }
            }
        } else {
            inner.lastHeadlessClock = nil
            if inner.meta.kind == .video && (surface?.currentFrame() == nil) && inner.lastDecodedTime == nil {
                decodeAt = inner.currentTime
            }
        }
        inner.lock.unlock()

        if let t = decodeAt, let surface {
            decodeHeadlessFrameInner(inner, surface: surface, at: t)
        }
        if shouldSettleWaker {
            settleStateWakerInner(inner)
        }
    }

    private func decodeHeadlessFrame(at timeSeconds: Double) {
        Self.decodeHeadlessFrameInner(inner, surface: surface, at: timeSeconds)
    }

    private static func decodeHeadlessFrameInner(_ inner: Inner, surface: NativeSurface, at timeSeconds: Double) {
        #if canImport(AVFoundation) && !os(watchOS)
        inner.lock.lock()
        guard let asset = inner.asset, inner.meta.kind == .video else {
            inner.lock.unlock()
            return
        }
        let orient = inner.orient
        let frameId = inner.nextFrameId
        inner.nextFrameId &+= 1
        inner.lastDecodedTime = timeSeconds
        inner.lock.unlock()

        // Decode real CVPixelBuffer via AVAssetReaderTrackOutput (preserving buffer layout + Orient)
        // at requested timestamp, falling back cleanly to AVAssetImageGenerator if needed.
        if let (pb, pts) = readCVPixelBufferWithPTS(from: asset, at: timeSeconds) {
            if (try? surface.pushOriented(CoreVideoPixelBuffer.fromRaw(pb), orient: orient, frameId: frameId)) != nil {
                inner.lock.withLock {
                    if !inner.state.isFailed {
                        let clamped = inner.meta.duration.map { min(max(0.0, pts), $0) } ?? max(0.0, pts)
                        inner.presentedTime = clamped
                        inner.machine.settle.framed()
                    }
                }
            }
            return
        }
        if let bgraFrame = generateCGImageFrame(from: asset, at: timeSeconds) {
            if (try? surface.pushBytesOriented(bgraFrame, orient: orient, frameId: frameId)) != nil {
                inner.lock.withLock {
                    if !inner.state.isFailed {
                        let clamped = inner.meta.duration.map { min(max(0.0, timeSeconds), $0) } ?? max(0.0, timeSeconds)
                        inner.presentedTime = clamped
                        inner.machine.settle.framed()
                    }
                }
            }
        }
        #elseif canImport(CRuneMedia)
        let (decoder, lastTime, generation) = inner.lock.withLock { (inner.decoder, inner.lastDecodedTime, inner.seekGen) }
        guard let decoder, decoder.meta.kind == .video else { return }
        do {
            #if os(Windows)
            // The still reader selects by the sample PTS with a half-frame tolerance,
            // including variable-rate clips whose next PTS is off the nominal grid.
            if lastTime == timeSeconds, surface.currentFrame() != nil { return }
            let sample = max(0, timeSeconds)
            #else
            if let lastTime, surface.currentFrame() != nil,
               floor(timeSeconds / decoder.meta.frameDuration) == floor(lastTime / decoder.meta.frameDuration) { return }
            let sample = decoder.meta.duration == nil
                ? max(0, timeSeconds)
                : decoder.meta.frameTime(for: decoder.meta.frameIndex(at: timeSeconds))
            #endif
            if let frame = try decoder.frame(at: sample, retaining: surface.currentFrame() == nil ? nil : lastTime) {
                try publishDesktopFrame(frame, decoder: decoder, inner: inner, surface: surface, time: timeSeconds, seekGen: generation)
            }
        } catch {
            failDesktop(inner, error)
        }
        #endif
    }

    #if canImport(AVFoundation) && !os(watchOS)
    private static func readCVPixelBufferWithPTS(from asset: AVURLAsset, at timeSeconds: Double) -> (CVPixelBuffer, Double)? {
        guard let reader = try? AVAssetReader(asset: asset) else { return nil }
        // Load tracks safely via blocking helper or cached track
        final class TrackBox: @unchecked Sendable { var track: AVAssetTrack? }
        let tb = TrackBox()
        let sem = DispatchSemaphore(value: 0)
        Task.detached {
            tb.track = try? await asset.loadTracks(withMediaType: .video).first
            sem.signal()
        }
        sem.wait()
        guard let track = tb.track else { return nil }

        let target = CMTime(seconds: max(0.0, timeSeconds), preferredTimescale: 600)
        let window = CMTimeRange(start: target, duration: CMTime(seconds: 2.0, preferredTimescale: 600))
        reader.timeRange = window

        let settings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }

        var chosen: (CVPixelBuffer, Double)?
        while let sample = output.copyNextSampleBuffer() {
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            if let pb = CMSampleBufferGetImageBuffer(sample) {
                let sec = CMTimeGetSeconds(pts)
                let resolvedPts = sec.isFinite ? max(0.0, sec) : max(0.0, timeSeconds)
                chosen = (pb, resolvedPts)
                if resolvedPts >= timeSeconds - 0.015 {
                    break
                }
            }
        }
        reader.cancelReading()
        return chosen
    }

    private func generateCGImageFrame(from asset: AVURLAsset, at timeSeconds: Double, applyTransform: Bool = false) -> ByteFrame? {
        Self.generateCGImageFrame(from: asset, at: timeSeconds, applyTransform: applyTransform)
    }

    private static func generateCGImageFrame(from asset: AVURLAsset, at timeSeconds: Double, applyTransform: Bool = false) -> ByteFrame? {
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = applyTransform
        gen.requestedTimeToleranceBefore = CMTime(seconds: 0.05, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 0.05, preferredTimescale: 600)
        let target = CMTime(seconds: max(0.0, timeSeconds), preferredTimescale: 600)
        final class ImageResult: @unchecked Sendable { var image: CGImage? }
        let result = ImageResult()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            result.image = try? await gen.image(at: target).image
            done.signal()
        }
        done.wait()
        guard let cgImg = result.image else { return nil }
        let w = cgImg.width
        let h = cgImg.height
        guard w > 0 && h > 0 else { return nil }
        var data = Data(count: w * h * 4)
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard let ptr = raw.baseAddress,
                  let cs = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(
                    data: ptr,
                    width: w,
                    height: h,
                    bitsPerComponent: 8,
                    bytesPerRow: w * 4,
                    space: cs,
                    bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
                  ) else { return false }
            ctx.draw(cgImg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        return try? ByteFrame(width: UInt32(w), height: UInt32(h), format: .bgra, color: .srgb, planes: [data])
    }
    #endif

    // MARK: - Live AVPlayer Driver & VideoPhases/VideoTurn Wiring

    private func schedulePlaybackWork(_ block: @escaping @Sendable () -> Void) {
        #if os(WASI)
        block()
        #elseif canImport(CRuneMedia)
        inner.mediaQueue.async(execute: block)
        #else
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
        #endif
    }

    private func applyMachineEffects(_ effects: [VideoPhases.Effect]) {
        guard !effects.isEmpty else { return }
        for effect in effects {
            switch effect {
            case .requestPoster(let time, let gen):
                if !MediaPlaybackGate.isEnabled {
                    decodeHeadlessFrame(at: time)
                    inner.lock.lock()
                    if !inner.machine.posterOvertaken(seq: gen) {
                        inner.machine.poster = .ready
                    }
                    inner.lock.unlock()
                }
            case .fail(let msg):
                markFailed(msg)
            case .dropPlayer:
                #if canImport(AVFoundation) && !os(watchOS)
                schedulePlaybackWork { [weak self] in self?.dropAVPlayer() }
                #endif
            case .park:
                #if canImport(AVFoundation) && !os(watchOS)
                _ = Self.parkPlayerReturningEvicted(self)
                #endif
            case .unpark:
                #if canImport(AVFoundation) && !os(watchOS)
                Self.unparkPlayer(self)
                #endif
            case .ensurePlayer, .setRate, .seek, .restart, .setOutputDevice, .stepBy:
                break
            }
        }
    }

    #if canImport(AVFoundation) && !os(watchOS)
    private static let pendingAppleLock = NSLock()
    private nonisolated(unsafe) static var pendingApplePlayers: [WeakPlayer] = []

    internal static func startPreexistingApplePlayers() {
        let players = pendingAppleLock.withLock {
            let players = pendingApplePlayers.compactMap(\.player)
            pendingApplePlayers.removeAll()
            return players
        }
        for player in players {
            player.schedulePlaybackWork { [weak player] in player?.synchronizePlayback() }
        }
    }

    private struct PlayerVideoPort: VideoPort {
        weak var owner: Player?
        let player: AVPlayer

        func playerReady() -> Bool {
            player.currentItem?.status == .readyToPlay
        }
        func playerHasFrame() -> Bool {
            owner?.surface.currentFrame() != nil
        }
        func apply(request: MediaRequest) {
            player.isMuted = request.muted
            player.volume = request.volume
            #if os(macOS)
            if player.audioOutputDeviceUniqueID != request.outputDevice {
                player.audioOutputDeviceUniqueID = request.outputDevice
            }
            #endif
        }
        func play() {
            guard let owner else { return }
            owner.inner.lock.lock()
            let r = owner.inner.request.rate
            owner.inner.suppressCM = nil
            owner.inner.cursor = .offBoundary
            owner.inner.lock.unlock()
            player.rate = r
        }
        func seek(to time: Double) {
            seek(to: time, exact: true)
        }
        func seek(to time: Double, exact: Bool) {
            owner?.inner.lock.withLock {
                owner?.inner.suppressCM = nil
                owner?.inner.cursor = .offBoundary
            }
            let cm = CMTime(seconds: max(0.0, time), preferredTimescale: 600_000)
            let tol: CMTime = exact ? .zero : .positiveInfinity
            player.seek(to: cm, toleranceBefore: tol, toleranceAfter: tol)
        }
        func seekAndPlay(to time: Double) {
            seekAndPlay(to: time, exact: true)
        }
        func seekAndPlay(to time: Double, exact: Bool) {
            guard let owner else { return }
            owner.inner.lock.lock()
            let r = owner.inner.request.rate
            owner.inner.suppressCM = nil
            owner.inner.cursor = .offBoundary
            owner.inner.lock.unlock()
            let cm = CMTime(seconds: max(0.0, time), preferredTimescale: 600_000)
            let tol: CMTime = exact ? .zero : .positiveInfinity
            player.seek(to: cm, toleranceBefore: tol, toleranceAfter: tol) { _ in
                player.rate = r
            }
        }
        func setRate(_ rate: Float) {
            if rate > 0 {
                owner?.inner.lock.withLock {
                    owner?.inner.suppressCM = nil
                    owner?.inner.cursor = .offBoundary
                }
            }
            player.rate = rate
        }
        func pause() {
            player.rate = 0.0
        }
        func requestPoster(at time: Double) {
            owner?.decodeHeadlessFrame(at: time)
        }
        func releasePlayer() {
            owner?.dropAVPlayer()
        }
        func fail(_ message: String) {
            owner?.markFailed(message)
        }
    }

    private func synchronizePlayback(seekTo: Double? = nil, exact: Bool = true) {
        inner.lock.lock()
        if case .failed = inner.state {
            inner.lock.unlock()
            return
        }
        guard let asset = inner.asset else {
            inner.lock.unlock()
            return
        }
        let wantsPlay = inner.request.playing
        let req = inner.request
        let targetSeek = seekTo
        let isExactSeek = exact && req.seekExact

        if inner.avPlayer == nil {
            if !wantsPlay && inner.meta.kind == .video {
                // Keep paused video parked using poster image until played.
                let t = targetSeek ?? inner.currentTime
                inner.lock.unlock()
                decodeHeadlessFrame(at: t)
                return
            }
            let item = AVPlayerItem(asset: asset)
            let output: AVPlayerItemVideoOutput?
            if inner.meta.kind == .video {
                output = Self.makeVideoOutput()
                if let out = output { item.add(out) }
            } else {
                output = nil
            }
            let player = AVPlayer(playerItem: item)
            player.actionAtItemEnd = .pause
            inner.avPlayer = player
            inner.avItem = item
            inner.videoOutput = output
            inner.machine.hasPlayer = true
            inner.isParked = false

            inner.statusObs = item.observe(\.status, options: [.new]) { [weak self] it, _ in
                if it.status == .failed {
                    self?.markFailed(it.error?.localizedDescription ?? "AVPlayerItem failed")
                } else if it.status == .readyToPlay {
                    self?.inner.waker.wake()
                }
            }
            inner.endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] _ in
                self?.handleItemEnded()
            }
            ensureAudioTimerIfNeededLocked()
        }

        guard let player = inner.avPlayer else {
            inner.lock.unlock()
            return
        }
        let wasPlaying = inner.turnState.playing
        var requestWithSeek = req
        if let targetSeek {
            inner.seekGen &+= 1
            requestWithSeek.seek = (targetSeek, inner.seekGen)
        }
        let seekRequested = VideoTurn.carry(from: requestWithSeek, into: &inner.turnState, lastSeekGen: &inner.lastTurnSeekGen)
        let turnSnapshot = inner.turnState
        inner.isParked = !req.playing
        inner.lock.unlock()

        let port = PlayerVideoPort(owner: self, player: player)
        port.apply(request: req)
        if seekRequested && !isExactSeek {
            if turnSnapshot.playing {
                port.seekAndPlay(to: turnSnapshot.time, exact: false)
            } else {
                port.seek(to: turnSnapshot.time, exact: false)
                port.pause()
            }
        } else {
            VideoTurn.reconcile(turn: turnSnapshot, seekRequested: seekRequested, wasPlaying: wasPlaying, port: port)
        }
        if req.playing {
            Self.unparkPlayer(self)
        } else {
            _ = Self.parkPlayerReturningEvicted(self)
        }
    }

    /// Steps a live `AVPlayer` by `frames`, snapping an off-boundary player back to `shownCM`
    /// with zero tolerance before calling `AVPlayerItem.step(byCount:)` (`#2286`).
    private func performLiveStep(frames: Int32, fallbackTarget: Double) {
        inner.lock.lock()
        guard !inner.state.isFailed else {
            inner.lock.unlock()
            return
        }
        guard let player = inner.avPlayer, let item = inner.avItem, item.status == .readyToPlay else {
            inner.lock.unlock()
            synchronizePlayback(seekTo: fallbackTarget, exact: true)
            return
        }
        let canNativeStep = frames > 0 ? item.canStepForward : item.canStepBackward
        let cursor = inner.cursor
        let shownCM = inner.shownCM
        inner.snapAttemptSeq &+= 1
        let attempt = inner.snapAttemptSeq
        if canNativeStep && cursor == .offBoundary, let targetCM = shownCM {
            inner.suppressCM = targetCM
        }
        inner.lock.unlock()

        player.pause()
        guard canNativeStep else {
            synchronizePlayback(seekTo: fallbackTarget, exact: true)
            return
        }
        if cursor == .aligned {
            item.step(byCount: Int(frames))
            inner.lock.withLock { inner.cursor = .aligned }
            return
        }
        guard let targetCM = shownCM else {
            synchronizePlayback(seekTo: fallbackTarget, exact: true)
            return
        }
        player.seek(to: targetCM, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            DispatchQueue.main.async {
                guard let self else { return }
                let stillCurrent: Bool = self.inner.lock.withLock {
                    self.inner.snapAttemptSeq == attempt && !self.inner.state.isFailed
                }
                guard stillCurrent else { return }
                if finished, let currentItem = self.inner.lock.withLock({ self.inner.avItem }),
                   (frames > 0 ? currentItem.canStepForward : currentItem.canStepBackward) {
                    currentItem.step(byCount: Int(frames))
                    self.inner.lock.withLock { self.inner.cursor = .aligned }
                } else {
                    self.synchronizePlayback(seekTo: fallbackTarget, exact: true)
                }
            }
        }
    }

    private static func makeVideoOutput() -> AVPlayerItemVideoOutput {
        let emptyProps: [String: Bool] = [:]
        let attrs: [String: any Sendable] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey as String: emptyProps,
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        return AVPlayerItemVideoOutput(pixelBufferAttributes: attrs)
    }

    private func ensureAudioTimerIfNeededLocked() {
        guard inner.meta.kind == .audio && inner.audioTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + Self.audioTickSeconds, repeating: Self.audioTickSeconds)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.driveLiveOnPull()
            self.inner.waker.wake()
        }
        timer.resume()
        inner.audioTimer = timer
    }

    private func handleItemEnded() {
        var shouldSeekZero = false
        inner.lock.lock()
        if inner.request.looping {
            inner.currentTime = 0.0
            shouldSeekZero = true
        } else {
            inner.state = .ended
            inner.request.playing = false
            inner.currentTime = inner.meta.duration ?? inner.currentTime
            inner.machine.ended = true
            inner.machine.playing = false
        }
        inner.generation &+= 1
        let avp = inner.avPlayer
        let r = inner.request.rate
        inner.lock.unlock()

        if shouldSeekZero, let avp {
            avp.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                avp.rate = r
            }
        }
        inner.waker.wake()
    }

    private func driveLiveOnPull() {
        guard Thread.isMainThread else {
            schedulePlaybackWork { [weak self] in self?.driveLiveOnPull() }
            return
        }
        inner.lock.lock()
        guard let avp = inner.avPlayer else {
            inner.lock.unlock()
            return
        }
        let output = inner.videoOutput
        let orient = inner.orient
        let t = CMTimeGetSeconds(avp.currentTime())
        let itemStatus: VideoPhases.ItemStatus
        switch avp.currentItem?.status {
        case .readyToPlay: itemStatus = .ready(duration: inner.meta.duration)
        case .failed: itemStatus = .failed(avp.currentItem?.error?.localizedDescription ?? "AVPlayerItem failed")
        default: itemStatus = .loading
        }
        let playerRate = avp.rate
        let nowClock = currentClockLocked()
        inner.lock.unlock()

        var frameTime: Double? = nil
        if let output {
            let itemTime = output.itemTime(forHostTime: CACurrentMediaTime())
            var dispTime = CMTime.invalid
            if output.hasNewPixelBuffer(forItemTime: itemTime),
               let pb = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: &dispTime) {
                let effectiveCM = dispTime.isValid ? dispTime : itemTime
                let suppressed: Bool = inner.lock.withLock {
                    guard let prev = inner.suppressCM else { return false }
                    return CMTimeCompare(effectiveCM, prev) == 0
                }
                if !suppressed {
                    let ft = CMTimeGetSeconds(effectiveCM)
                    if ft.isFinite && ft >= 0 { frameTime = ft }
                    let fid: UInt64 = inner.lock.withLock {
                        inner.suppressCM = nil
                        inner.shownCM = effectiveCM
                        if let ft = frameTime {
                            inner.presentedTime = inner.meta.duration.map { min(ft, $0) } ?? ft
                        }
                        let id = inner.nextFrameId
                        inner.nextFrameId &+= 1
                        inner.generation &+= 1
                        return id
                    }
                    try? surface.pushOriented(CoreVideoPixelBuffer.fromRaw(pb), orient: orient, frameId: fid)
                }
            }
        }

        inner.lock.lock()
        let item = VideoPhases.Item(
            generation: inner.generation,
            status: itemStatus,
            currentTime: t.isFinite && t >= 0 ? t : 0.0,
            playerRate: playerRate,
            frameTime: frameTime
        )
        let (_, effects) = inner.machine.step(item: item, onMain: true, at: nowClock)
        if t.isFinite && t >= 0 {
            inner.currentTime = t
        }
        inner.lock.unlock()

        let port = PlayerVideoPort(owner: self, player: avp)
        for eff in effects {
            switch eff {
            case .setRate(let r): port.setRate(r)
            case .seek(let s, let exact): port.seek(to: s, exact: exact)
            case .restart(let r): port.seekAndPlay(to: 0.0); _ = r
            case .dropPlayer: port.releasePlayer()
            case .fail(let msg): port.fail(msg)
            case .park: _ = Self.parkPlayerReturningEvicted(self)
            case .unpark: Self.unparkPlayer(self)
            case .setOutputDevice(let uid):
                #if os(macOS)
                avp.audioOutputDeviceUniqueID = uid
                #else
                _ = uid
                #endif
            case .stepBy(let frames, let fallback):
                performLiveStep(frames: frames, fallbackTarget: fallback)
            case .ensurePlayer, .requestPoster: break
            }
        }
    }

    @discardableResult
    private static func parkPlayerReturningEvicted(_ player: Player) -> [Player] {
        let heldScratch: HeldScratch
        if let existingScratch = RuneExecutionContext.locals[heldScratchThreadKey] as? HeldScratch {
            heldScratch = existingScratch
        } else {
            let fresh = HeldScratch()
            RuneExecutionContext.locals[heldScratchThreadKey] = fresh
            heldScratch = fresh
        }
        heldScratch.players.removeAll(keepingCapacity: true)

        let keptHook = RuneExecutionContext.locals[keptHookThreadKey] as? (@Sendable () -> Void)
        if keptHook != nil {
            RuneExecutionContext.locals.removeObject(forKey: keptHookThreadKey)
        }

        var evicted: [Player] = []
        parkedLock.lock()
        var deadKeys: [ObjectIdentifier] = []
        var livePaused: [(ObjectIdentifier, Player, ContinuousClock.Instant)] = []
        for (k, box) in parkedPlayers {
            if let p = box.player {
                heldScratch.players.append(p)
                if !p.isPlaying {
                    livePaused.append((k, p, box.touchedAt))
                }
            } else {
                deadKeys.append(k)
            }
        }
        for k in deadKeys {
            parkedPlayers.removeValue(forKey: k)
        }
        keptHook?()

        let playerId = ObjectIdentifier(player)
        let nowInstant = ContinuousClock.Instant.now
        if let existing = parkedPlayers[playerId] {
            existing.touchedAt = nowInstant
            if let idx = livePaused.firstIndex(where: { $0.0 == playerId }) {
                livePaused[idx].2 = nowInstant
            }
        } else {
            parkedPlayers[playerId] = WeakPlayer(player)
            heldScratch.players.append(player)
            if !player.isPlaying {
                livePaused.append((playerId, player, nowInstant))
            }
        }

        if livePaused.count > parkedPlayerLimit {
            livePaused.sort { $0.2 < $1.2 }
            let overflow = livePaused.count - parkedPlayerLimit
            for i in 0..<overflow {
                let (k, p, _) = livePaused[i]
                evicted.append(p)
                parkedPlayers.removeValue(forKey: k)
            }
        }
        parkedLock.unlock()

        // Drop upgraded strong references OUTSIDE `parkedLock` while keeping capacity warm.
        livePaused.removeAll(keepingCapacity: false)
        heldScratch.players.removeAll(keepingCapacity: true)

        for p in evicted {
            p.dropAVPlayer()
        }
        return evicted
    }

    private static func unparkPlayer(_ player: Player) {
        parkedLock.lock()
        parkedPlayers.removeValue(forKey: ObjectIdentifier(player))
        parkedLock.unlock()
    }

    private func dropAVPlayer() {
        inner.lock.lock()
        let avp = inner.avPlayer
        inner.avPlayer = nil
        inner.avItem = nil
        inner.videoOutput = nil
        inner.machine.hasPlayer = false
        inner.statusObs = nil
        let obs = inner.endObserver
        inner.endObserver = nil
        inner.isParked = false
        inner.lock.unlock()

        if let obs { NotificationCenter.default.removeObserver(obs) }
        avp?.pause()
    }
    #elseif canImport(CRuneMedia)
    private final class WeakDesktopPlayer: @unchecked Sendable {
        weak var inner: Inner?
        init(_ inner: Inner) { self.inner = inner }
    }
    private static let pendingDesktopLock = NSLock()
    private nonisolated(unsafe) static var pendingDesktopPlayers: [WeakDesktopPlayer] = []

    /// An application can construct a Player in its initial state before starting the window loop.
    internal static func startPreexistingDesktopPlayers() {
        let pending = pendingDesktopLock.withLock {
            let entries = pendingDesktopPlayers
            pendingDesktopPlayers.removeAll()
            return entries
        }
        for entry in pending {
            guard let inner = entry.inner else { continue }
            #if os(Windows)
            if inner.lock.withLock({ inner.meta.kind == .video }) {
                // Keep its headless poster while the new host waits for a visible placement.
                inner.mediaQueue.async {
                    inner.transportLock.withLock {
                        inner.lock.withLock {
                            if inner.decoder?.headless == true { inner.decoder = nil }
                        }
                    }
                }
                continue
            }
            #endif
            inner.mediaQueue.async { openDesktop(inner) }
        }
    }

    private static func openDesktop(_ inner: Inner) {
        inner.transportLock.withLock {
            let live = MediaPlaybackGate.isEnabled
            let (request, existing, failed) = inner.lock.withLock {
                (inner.request, inner.decoder, inner.state.isFailed)
            }
            guard !failed, existing == nil || (live && existing?.headless == true) else { return }
            do {
                let source = try existing?.source ?? DesktopMediaSource(request: request)
                let decoder = try DesktopMediaDecoder(source: source, kind: request.kind, headless: !live, inferAudio: inner.inferAudio)
                let (time, wantsPoster) = commitLoadedMetadata(inner, meta: decoder.meta, orient: decoder.orient) {
                    inner.decoder = decoder
                }
                #if os(Windows)
                if live && decoder.meta.kind == .video {
                    inner.lock.withLock {
                        if inner.lastVideoPull == nil { inner.lastVideoPull = .now }
                    }
                    scheduleWindowsPark(inner)
                }
                #endif
                if live {
                    synchronizeDesktop(inner, seek: time > 0 ? time : nil)
                } else if wantsPoster, let surface = inner.surface {
                    decodeHeadlessFrameInner(inner, surface: surface, at: time)
                }
            } catch {
                failDesktop(inner, error)
            }
        }
    }

    private func synchronizePlayback(seekTo: Double? = nil, exact _: Bool = true) {
        Self.synchronizeDesktop(inner, seek: seekTo)
    }

    private func performLiveStep(frames _: Int32, fallbackTarget: Double) {
        Self.synchronizeDesktop(inner, seek: fallbackTarget)
    }

    private static func synchronizeDesktop(_ inner: Inner, seek requestedSeek: Double?) {
        inner.transportLock.withLock {
            let (decoder, request, seek, failed, generation) = inner.lock.withLock {
                var seek = requestedSeek
                if let pending = inner.request.seek, pending.generation != inner.lastTurnSeekGen {
                    seek = pending.time
                    #if os(Windows)
                    if inner.decoder?.headless == false {
                        inner.lastTurnSeekGen = pending.generation
                        // Once applied, a subsequent reopen resumes at the displayed picture.
                        inner.request.seek = nil
                    }
                    #else
                    inner.lastTurnSeekGen = pending.generation
                    #endif
                }
                #if os(Windows)
                if seek == nil, !inner.request.playing, inner.mediaTimer != nil, inner.meta.kind == .video,
                   inner.request.muted || !inner.meta.hasSound || inner.request.volume == 0 {
                    seek = inner.lastDecodedTime
                }
                if seek != nil || !inner.request.playing {
                    inner.pendingPicture = nil
                    inner.pendingVideoEnd = nil
                    inner.waitingForPull = false
                }
                #endif
                return (inner.decoder, inner.request, seek, inner.state.isFailed, inner.seekGen)
            }
            #if os(Windows)
            if !failed, seek != nil, decoder == nil, MediaPlaybackGate.isEnabled {
                // A paused visible control can seek after its decoder was released.
                openDesktop(inner)
                return
            }
            #endif
            guard !failed, let decoder, !decoder.headless else { return }
            do {
                try decoder.setTransport(request, seek: seek)
                inner.lock.withLock {
                    if request.playing {
                        inner.state = .playing
                    } else if inner.state != .ended || seek != nil {
                        inner.state = .ready
                    }
                    if request.playing && inner.mediaTimer == nil {
                        // Audio-only applications also need EOS/loop callbacks when no view is drawing.
                        let timer = DispatchSource.makeTimerSource(queue: inner.mediaQueue)
                        let interval = decoder.meta.kind == .audio ? audioTickSeconds : decoder.meta.frameDuration
                        #if os(Windows)
                        if decoder.meta.kind == .audio {
                            timer.schedule(deadline: .now(), repeating: interval)
                        }
                        #else
                        timer.schedule(deadline: .now(), repeating: min(0.1, max(1.0 / 120.0, interval)))
                        #endif
                        timer.setEventHandler { [weak inner] in
                            if let inner { pollDesktop(inner) }
                        }
                        inner.mediaTimer = timer
                        timer.resume()
                    } else if !request.playing {
                        inner.mediaTimer?.cancel()
                        inner.mediaTimer = nil
                    }
                    #if os(Windows)
                    inner.pictureDue = nil
                    if request.playing && decoder.meta.kind == .video {
                        // A seek or rate change invalidates the previously armed media deadline.
                        inner.mediaTimer?.schedule(deadline: .now())
                    }
                    #endif
                }
                if !request.playing, decoder.meta.kind == .video, let surface = inner.surface,
                   seek != nil || surface.currentFrame() == nil,
                   let frame = try decoder.frame(at: nil) {
                    let time = seek ?? inner.lock.withLock { inner.currentTime }
                    try publishDesktopFrame(frame, decoder: decoder, inner: inner, surface: surface, time: time, seekGen: generation)
                }
                settleStateWakerInner(inner)
            } catch {
                failDesktop(inner, error)
            }
        }
    }

    private static func pollDesktop(_ inner: Inner) {
        inner.transportLock.withLock {
            let (decoder, playing, previous, generation, previousTime) = inner.lock.withLock {
                (inner.decoder, inner.request.playing && inner.state == .playing, inner.lastDecodedTime, inner.seekGen, inner.currentTime)
            }
            guard playing, let decoder, !decoder.headless else { return }
            #if os(Windows)
            let independentlyPlaying = inner.surface?.windowsVideoLayers?.isPresenting == true
            let (needsPicture, audible) = inner.lock.withLock {
                ((inner.pendingPicture == nil && inner.pendingVideoEnd == nil) || independentlyPlaying,
                 inner.meta.hasSound && !inner.request.muted && inner.request.volume > 0)
            }
            if decoder.meta.kind == .video && !needsPicture && !audible { return }
            #else
            let needsPicture = true
            #endif
            do {
                let status = try decoder.status()
                #if os(Windows)
                if decoder.meta.kind == .video, status.ended, !independentlyPlaying, !audible {
                    // An unseen muted clip stays at its displayed sample, even when that was the
                    // last sample in the clip. Finish or loop on the draw that observes its end.
                    let notify = inner.lock.withLock {
                        guard inner.seekGen == generation, inner.request.playing, inner.pendingVideoEnd == nil else { return false }
                        inner.pendingVideoEnd = (status.time, .now)
                        inner.pictureDue = nil
                        return true
                    }
                    if notify { inner.frameWaker.wake() }
                    return
                }
                #endif
                let next = inner.lock.withLock { () -> (restart: Bool, ended: Bool)? in
                    guard inner.seekGen == generation, inner.request.playing else { return nil }
                    let restart = inner.machine.observe(time: status.time, atEnd: status.ended)
                    #if os(Windows)
                    if decoder.meta.kind == .audio || audible || independentlyPlaying || inner.machine.ended {
                        inner.currentTime = inner.machine.time
                    }
                    #else
                    inner.currentTime = inner.machine.time
                    #endif
                    if inner.machine.ended {
                        inner.state = .ended
                        inner.request.playing = false
                        inner.mediaTimer?.cancel()
                        inner.mediaTimer = nil
                        inner.generation &+= 1
                    }
                    return (restart, inner.machine.ended)
                }
                if let next {
                    if next.restart { synchronizeDesktop(inner, seek: 0) }
                    else if next.ended { settleStateWakerInner(inner) }
                    else if decoder.meta.kind == .audio, status.time != previousTime { inner.waker.wake() }
                    else if needsPicture, let surface = inner.surface, decoder.meta.kind == .video,
                            decoder.isFrameDue(previousTime: previous, currentTime: status.time),
                            let frame = try decoder.frame(at: nil) {
                        try publishDesktopFrame(frame, decoder: decoder, inner: inner, surface: surface, time: status.time, seekGen: generation)
                    }
                    #if os(Windows)
                    if !next.ended, !next.restart, decoder.meta.kind == .video {
                        let delay = decoder.nextVideoDelay()
                        inner.lock.withLock {
                            guard inner.seekGen == generation, inner.request.playing else { return }
                            inner.pictureDue = .now.advanced(by: .seconds(delay))
                            inner.waitingForPull = inner.pendingPicture != nil
                            if !inner.waitingForPull {
                                inner.mediaTimer?.schedule(deadline: .now() + delay)
                            } else if audible {
                                inner.mediaTimer?.schedule(deadline: .now() + audioTickSeconds)
                            }
                        }
                    }
                    #endif
                }
            } catch {
                failDesktop(inner, error)
            }
        }
    }

    private static func publishDesktopFrame(_ frame: DesktopMediaFrame, decoder: DesktopMediaDecoder,
                                            inner: Inner, surface: NativeSurface, time: Double, seekGen: UInt64) throws {
        try inner.transportLock.withLock {
            #if os(Windows)
            let shownTime = decoder.lastPictureTime ?? time
            if !decoder.headless && surface.windowsVideoLayers?.wantsPictures != true {
                let staged = inner.lock.withLock {
                    guard inner.decoder === decoder, inner.seekGen == seekGen, inner.request.playing,
                          !inner.resumingVideo, inner.pendingPicture == nil else { return false }
                    let id = inner.nextFrameId
                    inner.nextFrameId &+= 1
                    let picture: NativeSurfaceVideoFrame
                    switch frame {
                    case .bytes(let bytes):
                        picture = NativeSurfaceVideoFrame(id: id, size: (bytes.width, bytes.height), format: bytes.format,
                                                          color: bytes.color, orient: decoder.orient, source: .bytes(bytes))
                    case .texture(let texture):
                        picture = NativeSurfaceVideoFrame(id: id, size: (texture.width, texture.height), format: texture.format,
                                                          color: texture.color, orient: decoder.orient, source: .decoded(texture))
                    }
                    inner.pendingPicture = (picture, shownTime, .now)
                    return true
                }
                if staged { inner.frameWaker.wake(); return }
                if inner.lock.withLock({ inner.request.playing }) { return }
            }
            #else
            let shownTime = time
            #endif
            let id = inner.lock.withLock { () -> UInt64? in
                guard inner.decoder === decoder, inner.seekGen == seekGen else { return nil }
                inner.lastDecodedTime = shownTime
                let id = inner.nextFrameId
                inner.nextFrameId &+= 1
                return id
            }
            guard let id else { return }
            let independentlyPresented = try frame.publish(to: surface, orient: decoder.orient, id: id)
            if !decoder.headless && !independentlyPresented { inner.frameWaker.wake() }
        }
    }

    #if os(Windows)
    private static func takeWindowsPicture(_ inner: Inner, surface: NativeSurface) {
        let now = ContinuousClock.now
        let independent = surface.windowsVideoLayers?.isPresenting == true
        inner.lock.lock()
        guard inner.meta.kind == .video, !inner.state.isFailed else { inner.lock.unlock(); return }
        let lastPull = inner.lastVideoPull
        inner.lastVideoPull = now
        if inner.decoder == nil || inner.decoder?.headless == true {
            let wantOpen = !inner.openRequested && (inner.request.playing || inner.lastDecodedTime == nil || inner.request.seek != nil)
            if wantOpen { inner.openRequested = true }
            inner.lock.unlock()
            if wantOpen {
                inner.mediaQueue.async { [weak inner] in
                    guard let inner else { return }
                    openDesktop(inner)
                    inner.lock.withLock { inner.openRequested = false }
                }
            }
            return
        }
        let pending = inner.pendingPicture
        let end = inner.pendingVideoEnd
        guard let ready = pending?.ready ?? end?.ready else { inner.lock.unlock(); return }
        inner.pendingPicture = nil
        inner.pendingVideoEnd = nil
        let silent = inner.request.muted || !inner.meta.hasSound || inner.request.volume == 0
        if inner.request.playing, silent, !independent, let shown = inner.lastDecodedTime,
           let lastPull, lastPull.duration(to: now) > .milliseconds(250),
           ready.duration(to: now) > .milliseconds(20) {
            // The decoder clock ran while nobody drew this clip. Keep the picture
            // already on glass and rebase the clock on its actual sample time.
            inner.resumingVideo = true
            let generation = inner.seekGen
            inner.lock.unlock()
            inner.mediaQueue.async { [weak inner] in
                guard let inner else { return }
                let resume = inner.lock.withLock {
                    inner.resumingVideo = false
                    return inner.seekGen == generation && inner.request.playing
                }
                if resume { synchronizeDesktop(inner, seek: shown) }
            }
            return
        }
        if let end {
            let restart = inner.machine.observe(time: end.time, atEnd: true)
            inner.currentTime = inner.machine.time
            if inner.machine.ended {
                inner.state = .ended
                inner.request.playing = false
                inner.mediaTimer?.cancel()
                inner.mediaTimer = nil
                inner.generation &+= 1
            }
            inner.lock.unlock()
            if restart {
                inner.mediaQueue.async { [weak inner] in
                    if let inner { synchronizeDesktop(inner, seek: 0) }
                }
            } else { settleStateWakerInner(inner) }
            return
        }
        guard let pending else { inner.lock.unlock(); return }
        inner.lastDecodedTime = pending.time
        inner.currentTime = pending.time
        surface.replaceFrame(pending.frame, wake: false)
        if inner.waitingForPull, inner.request.playing {
            inner.waitingForPull = false
            let wait = inner.pictureDue.map { max(.zero, now.duration(to: $0)) } ?? .zero
            let parts = wait.components
            let seconds = Double(parts.seconds) + Double(parts.attoseconds) * 1e-18
            inner.mediaTimer?.schedule(deadline: .now() + seconds)
        }
        inner.lock.unlock()
    }

    private static func scheduleWindowsPark(_ inner: Inner) {
        let delay: Double? = inner.lock.withLock {
            guard !inner.checkParkScheduled, let last = inner.lastVideoPull else { return nil }
            inner.checkParkScheduled = true
            let age = last.duration(to: .now).components
            return max(0.05, 3 - Double(age.seconds) - Double(age.attoseconds) * 1e-18)
        }
        guard let delay else { return }
        inner.mediaQueue.asyncAfter(deadline: .now() + delay) { [weak inner] in
            guard let inner else { return }
            inner.transportLock.withLock {
                let independent = inner.surface?.windowsVideoLayers?.isPresenting == true
                inner.lock.lock()
                inner.checkParkScheduled = false
                guard let decoder = inner.decoder, !decoder.headless, decoder.meta.kind == .video else {
                    inner.lock.unlock()
                    return
                }
                let sounding = inner.request.playing && inner.meta.hasSound && !inner.request.muted && inner.request.volume > 0
                if sounding || independent { inner.lastVideoPull = .now }
                guard let last = inner.lastVideoPull, last.duration(to: .now) >= .seconds(3) else {
                    inner.lock.unlock()
                    scheduleWindowsPark(inner)
                    return
                }
                inner.decoder = nil
                inner.pendingPicture = nil
                inner.pendingVideoEnd = nil
                inner.pictureDue = nil
                inner.waitingForPull = false
                inner.mediaTimer?.cancel()
                inner.mediaTimer = nil
                inner.lock.unlock()
                withExtendedLifetime(decoder) {}
            }
        }
    }
    #endif

    private static func failDesktop(_ inner: Inner, _ error: any Error) {
        let message = String(describing: error)
        let expired = inner.lock.withLock {
            inner.mediaTimer?.cancel()
            inner.mediaTimer = nil
            let decoder = inner.decoder
            inner.decoder = nil
            inner.state = .failed(message)
            inner.request.playing = false
            inner.machine.failed = message
            inner.generation &+= 1
            return decoder
        }
        withExtendedLifetime(expired) {}
        settleStateWakerInner(inner)
    }
    #else
    private func synchronizePlayback(seekTo: Double? = nil, exact _: Bool = true) {}
    private func performLiveStep(frames _: Int32, fallbackTarget _: Double) {}
    #endif

    private func markFailed(_ message: String) {
        inner.lock.withLock { inner.failWhileLocked(message) }
        settleStateWaker()
    }

    private func currentClockLocked() -> Double {
        MediaPlaybackGate.isEnabled ? ProcessInfo.processInfo.systemUptime : VideoHeadless.virtualClock
    }
}

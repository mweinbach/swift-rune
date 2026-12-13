import Foundation
#if canImport(AVFoundation) && !os(watchOS)
@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import QuartzCore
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
    #endif

    private final class Inner: @unchecked Sendable, VideoPresentationControl, HeadlessVideoDriver {
        let lock = NSLock()
        let key: UInt64
        let inferAudio: Bool
        let openVideoOnPull: Bool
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
        var lastDecodedTime: Double? {
            didSet { if lastDecodedTime == nil { virtualFrame = nil } }
        }
        // Nominal playback frame and the largest resolution it satisfies.
        // Its actual sample PTS may differ on VFR material and stays public.
        var virtualFrame: (index: Int64, maxSide: UInt32)?
        let waker = WakerSlot()
        let frameWaker = VideoWindowWakes()
        var lastWindowGeneration: UInt64 = 0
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
        #if os(WASI)
        let transport: WebVideoPlayback?
        #elseif os(Android)
        let transport: AndroidVideoPlayback?
        #endif

        #if canImport(AVFoundation) && !os(watchOS)
        weak var player: Player?
        var asset: AVURLAsset?
        let virtualReader = AppleVirtualVideo()
        var avPlayer: AVPlayer?
        var appleSession = AppleVideoSession()
        let pipSlot = ApplePiP.Slot()
        #if os(macOS) && canImport(AVKit)
        var pipController: ApplePictureInPicture?
        #endif
        var avItem: AVPlayerItem?
        var videoOutput: AVPlayerItemVideoOutput?
        var statusObs: NSKeyValueObservation?
        var endObserver: NSObjectProtocol?
        var audioTimer: DispatchSourceTimer?
        var posters = ApplePosterSlot()
        var isParked: Bool = false
        var lastParkedUsedAt: ContinuousClock.Instant = .now
        var shownCM: CMTime? = nil
        var suppressCM: CMTime? = nil
        #elseif canImport(CRuneMedia)
        var decoder: DesktopMediaDecoder?
        var mediaTimer: DispatchSourceTimer?
        var pausedSeekPoll: UInt64?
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
        let transportLock = NSRecursiveLock()
        let mediaQueue = DispatchQueue(label: "Rune.media.playback", qos: .userInitiated)
        #endif

        var videoKey: UInt64 { key }
        var controlGeneration: UInt64 {
            #if os(WASI) || os(Android)
            if let transport { return transport.state.generation }
            #endif
            return lock.withLock { generation }
        }

        init(key: UInt64, request: MediaRequest, inferAudio: Bool, openVideoOnPull: Bool) {
            self.key = key
            self.inferAudio = inferAudio
            self.openVideoOnPull = openVideoOnPull
            #if os(WASI)
            self.transport = WebVideoRuntime.shared.enabled ? WebVideoPlayback(request: request, waker: waker, frameWaker: frameWaker) : nil
            #elseif os(Android)
            self.transport = AndroidVideoPlayback(request: request, waker: waker, frameWaker: frameWaker)
            #endif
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
            let status = statusObs
            statusObs = nil
            let obs = endObserver
            endObserver = nil
            let avp = avPlayer
            avPlayer = nil
            #if os(macOS) && canImport(AVKit)
            let controller = pipController
            pipController = nil
            #endif
            lock.unlock()
            timer?.cancel()
            status?.invalidate()
            if let obs { NotificationCenter.default.removeObserver(obs) }
            if let avp {
                DispatchQueue.main.async {
                    #if os(macOS) && canImport(AVKit)
                    controller?.detach()
                    #endif
                    avp.pause()
                    avp.cancelPendingPrerolls()
                    avp.currentItem?.cancelPendingSeeks()
                    avp.replaceCurrentItem(with: nil)
                }
            }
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
            #if os(WASI) || os(Android)
            if let transport { return transport.snapshot() }
            #endif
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
            pull(clock: clock, wake: wake, drawnPixels: nil)
        }

        func pull(clock: Double, wake: (@Sendable () -> Void)?, drawnPixels: SIMD2<UInt32>?) -> VideoPullResult {
            #if canImport(AVFoundation) && !os(watchOS)
            if MediaPlaybackGate.isEnabled, let player {
                return player.pull(clock: clock, wake: wake)
            }
            #endif
            return Player.pullInner(self, surface: surface, clock: clock, wake: wake, drawnPixels: drawnPixels)
        }

        func advanceHeadless(to now: Double) {
            #if os(Android)
            if let transport {
                _ = transport.virtualPull(clock: now, surface: surface)
                return
            }
            #endif
            Player.advanceHeadlessInner(self, surface: surface, to: now)
        }

        func resetHeadlessClock() {
            #if os(Android)
            if let transport { transport.resetHeadlessClock(); return }
            #endif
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

    internal var webPlayback: WebVideoPlayback? {
        #if os(WASI)
        inner.transport
        #else
        nil
        #endif
    }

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

    /// Like Rune's Player::new, a headless video opens when its surface first
    /// requests a picture. The Swift file, URL and request constructors keep
    /// synchronous metadata for callers that size their first layout from it.
    public static func new(_ source: MediaSource) -> Player {
        Player(MediaRequest(source: source), inferAudio: false, openVideoOnPull: true)
    }

    private init(_ request: MediaRequest, inferAudio: Bool, openVideoOnPull: Bool = false) {
        let key = UInt64.random(in: 1...UInt64.max)
        self.inner = Inner(key: key, request: request, inferAudio: inferAudio, openVideoOnPull: openVideoOnPull)
        self.surface = NativeSurface(id: key)
        self.inner.surface = self.surface
        #if canImport(AVFoundation) && !os(watchOS)
        self.inner.player = self
        #endif
        self.surface.withVideo(self.inner)
        #if os(WASI)
        if inner.transport != nil { return }
        #elseif os(Android)
        if let transport = inner.transport {
            if request.kind == .audio && !MediaPlaybackGate.isEnabled { VideoHeadless.registerAudio(inner) }
            transport.enable()
            return
        }
        #endif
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
            source: .file(URL(fileURLWithPath: path, isDirectory: false)),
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
        let url = URL(string: urlString) ?? URL(fileURLWithPath: urlString, isDirectory: false)
        return Player(MediaRequest(
            source: .url(url),
            playing: playing,
            looping: looping,
            muted: muted,
            volume: volume,
            rate: rate
        ))
    }

    /// A video backed by random-access media bytes, muted by default.
    public static func stream(
        _ stream: MediaStream,
        playing: Bool = false,
        looping: Bool = false,
        muted: Bool = true,
        volume: Float = 1.0,
        rate: Float = 1.0
    ) -> Player {
        Player(MediaRequest(source: .stream(stream), playing: playing, looping: looping, muted: muted,
                            volume: volume, rate: rate))
    }

    public static func audioStream(
        _ stream: MediaStream,
        playing: Bool = false,
        looping: Bool = false,
        muted: Bool = false,
        volume: Float = 1.0,
        rate: Float = 1.0
    ) -> Player {
        audio(.stream(stream), playing: playing, looping: looping, muted: muted, volume: volume, rate: rate)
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
        let url = URL(string: urlString) ?? URL(fileURLWithPath: urlString, isDirectory: false)
        return MediaRequest(source: .url(url), kind: .video)
    }

    // MARK: - Playback Controls

    public func play() {
        #if os(WASI) || os(Android)
        if let transport = inner.transport { transport.send(.play); return }
        #endif
        var needsAttach = false
        inner.lock.lock()
        if case .failed = inner.state {
            inner.lock.unlock()
            return
        }
        let changed = !inner.request.playing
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
            inner.lastHeadlessClock = inner.meta.kind == .audio ? VideoHeadless.virtualClock : nil
        } else {
            needsAttach = true
        }
        if changed { inner.generation &+= 1 }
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
        #if os(WASI) || os(Android)
        if let transport = inner.transport { transport.send(.pause); return }
        #endif
        var needsSync = false
        inner.lock.lock()
        if case .failed = inner.state {
            inner.lock.unlock()
            return
        }
        let changed = inner.request.playing
        inner.request.playing = false
        let pauseEffects = inner.machine.apply(.pause, at: currentClockLocked())
        if case .playing = inner.state {
            inner.state = .ready
        }
        inner.lastHeadlessClock = nil
        needsSync = MediaPlaybackGate.isEnabled
        if changed { inner.generation &+= 1 }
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
        #if os(WASI) || os(Android)
        if let transport = inner.transport { transport.send(exact ? .seek(seconds) : .seekFast(seconds)); return }
        #endif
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
        if inner.meta.kind == .video { inner.lastHeadlessClock = nil }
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
            let requestedPoster = seekEffects.contains { effect in
                if case .requestPoster = effect { return true }
                return false
            }
            if !requestedPoster { decodeHeadlessFrame(at: target) }
        } else if MediaPlaybackGate.isEnabled {
            schedulePlaybackWork { [weak self] in
                // A queued control can be overtaken by another seek before it reaches the transport.
                self?.synchronizePlayback()
            }
        }
        settleStateWaker()
    }

    /// Pauses playback and steps by `frames` video pictures (positive forward, negative backward),
    /// clamped to the clip's first and last frames (`Player::step`, `#2051`, `#2286`).
    ///
    /// Stepping by `0` pauses without seeking. No-op for audio clips or failed clips.
    public func step(by frames: Int32) {
        #if os(WASI) || os(Android)
        if let transport = inner.transport { transport.send(.step(frames)); return }
        #endif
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
            #if os(Windows) && canImport(CRuneMedia)
            // Media Foundation seeks to the nearest sample. Step to its
            // start so nominal midpoint rounding cannot skip an index.
            target = MediaPlaybackGate.isEnabled
                ? inner.meta.frameStart(for: nextIdx) : inner.meta.frameTime(for: nextIdx)
            #else
            target = inner.meta.frameTime(for: nextIdx)
            #endif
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
        let stepGeneration = inner.seekGen
        inner.generation &+= 1
        inner.lock.unlock()

        if shouldDecodeHeadless {
            decodeHeadlessFrame(at: target)
        } else {
            schedulePlaybackWork { [weak self] in
                guard let self, inner.lock.withLock({ inner.seekGen == stepGeneration && !inner.request.playing }) else { return }
                performLiveStep(frames: clampedDelta, fallbackTarget: target)
            }
        }
        settleStateWaker()
    }

    /// Routes sound to the platform audio output device UID (`Player::set_output_device`, `#1896`).
    /// `nil` or empty string follows the system output.
    public func setOutputDevice(_ uid: String?) {
        #if os(WASI) || os(Android)
        if let transport = inner.transport { transport.edit { $0.setOutputDevice(uid) }; return }
        #endif
        let normalized = uid.flatMap { $0.isEmpty ? nil : $0 }
        let changed: Bool = inner.lock.withLock {
            guard inner.request.outputDevice != normalized else { return false }
            inner.request.outputDevice = normalized
            inner.generation &+= 1
            return true
        }
        guard changed else { return }
        settleStateWaker()
        if MediaPlaybackGate.isEnabled {
            schedulePlaybackWork { [weak self] in
                self?.synchronizePlayback()
            }
        }
    }

    public func setLooping(_ looping: Bool) {
        #if os(WASI) || os(Android)
        if let transport = inner.transport {
            transport.edit { c in
                c.looping = looping
                if looping, c.state == .ended { _ = VideoPhases.phaseStep(&c, .play) }
            }
            return
        }
        #endif
        var restartNeeded = false
        inner.lock.lock()
        guard inner.request.looping != looping || (looping && inner.state == .ended) else {
            inner.lock.unlock()
            return
        }
        inner.request.looping = looping
        let effects = inner.machine.apply(.setLooping(looping), at: currentClockLocked())
        if case .ended = inner.state, looping {
            inner.state = .playing
            inner.request.playing = true
            inner.currentTime = 0.0
            inner.lastDecodedTime = nil
            if !MediaPlaybackGate.isEnabled {
                inner.lastHeadlessClock = inner.meta.kind == .audio ? VideoHeadless.virtualClock : nil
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
        settleStateWaker()
    }

    public func setMuted(_ muted: Bool) {
        #if os(WASI) || os(Android)
        if let transport = inner.transport { transport.edit { $0.muted = muted }; return }
        #endif
        inner.lock.lock()
        guard inner.request.muted != muted else { inner.lock.unlock(); return }
        inner.request.muted = muted
        let muteEffects = inner.machine.apply(.setMuted(muted), at: currentClockLocked())
        inner.generation &+= 1
        inner.lock.unlock()
        applyMachineEffects(muteEffects)
        settleStateWaker()
        if MediaPlaybackGate.isEnabled {
            schedulePlaybackWork { [weak self] in
                self?.synchronizePlayback()
            }
        }
    }

    /// Registers a state-change waker (`Player::set_waker`). Fires immediately once if already loaded or failed.
    public func setWaker(_ callback: (@Sendable () -> Void)?) {
        #if os(WASI) || os(Android)
        if let transport = inner.transport {
            inner.waker.set(callback)
            inner.waker.tell(transport.state.generation)
            return
        }
        #endif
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
        let (callback, notifyWindows) = inner.lock.withLock {
            let changed = inner.generation != inner.lastWindowGeneration
            inner.lastWindowGeneration = inner.generation
            let callback = inner.state == inner.lastNotifiedState ? nil : inner.waker.current
            inner.lastNotifiedState = inner.state
            return (callback, changed)
        }
        callback?()
        if notifyWindows { inner.frameWaker.wake() }
    }

    public func setVolume(_ volume: Float) {
        guard volume.isFinite else { return }
        let clamped = min(max(0.0, volume), 1.0)
        #if os(WASI) || os(Android)
        if let transport = inner.transport { transport.edit { $0.volume = clamped }; return }
        #endif
        inner.lock.lock()
        guard inner.request.volume != clamped else { inner.lock.unlock(); return }
        inner.request.volume = clamped
        let effects = inner.machine.apply(.setVolume(clamped), at: currentClockLocked())
        inner.generation &+= 1
        inner.lock.unlock()
        applyMachineEffects(effects)
        settleStateWaker()
        if MediaPlaybackGate.isEnabled {
            schedulePlaybackWork { [weak self] in
                self?.synchronizePlayback()
            }
        }
    }

    public func setRate(_ rate: Float) {
        guard rate.isFinite && rate > 0.0 else { return }
        let clamped = min(max(rate, 0.01), 64.0)
        #if os(WASI) || os(Android)
        if let transport = inner.transport { transport.send(.rate(clamped)); return }
        #endif
        inner.lock.lock()
        guard inner.request.rate != clamped else { inner.lock.unlock(); return }
        inner.request.rate = clamped
        if inner.meta.kind == .video { inner.lastHeadlessClock = nil }
        let effects = inner.machine.apply(.setRate(clamped), at: currentClockLocked())
        inner.generation &+= 1
        inner.lock.unlock()
        applyMachineEffects(effects)
        settleStateWaker()
        if MediaPlaybackGate.isEnabled {
            schedulePlaybackWork { [weak self] in
                self?.synchronizePlayback()
            }
        }
    }

    /// Preloads the first frame off the main thread in windowed mode (`Player::preload`).
    public func preload() {
        #if os(WASI)
        if let transport = inner.transport { transport.createElement(); return }
        #elseif os(Android)
        if let transport = inner.transport {
            if !isAudio { transport.drive() }
            return
        }
        #endif
        #if canImport(AVFoundation) && !os(watchOS)
        guard MediaPlaybackGate.isEnabled else { return }
        if !isAudio && Thread.isMainThread { Self.releaseOtherAppleVideos(for: self, keepActive: true) }
        requestApplePoster()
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
        #if os(WASI) || os(Android)
        if let transport = inner.transport { return transport.state.meta?.sound }
        #endif
        openHeadlessAudioIfNeeded()
        inner.lock.lock()
        defer { inner.lock.unlock() }
        return inner.hasLoadedMeta ? inner.meta.hasSound : nil
    }

    // MARK: - Inspection

    public var state: PlayerState {
        #if os(WASI)
        if let transport = inner.transport { return transport.clip.state }
        #elseif os(Android)
        if let transport = inner.transport { return transport.state.state }
        #endif
        openHeadlessAudioIfNeeded()
        inner.lock.lock()
        defer { inner.lock.unlock() }
        return inner.state
    }

    /// Whether a `seek`, `seekFast`, or `step` is still waiting for its picture to land (`Player::is_seeking`, `#1940`).
    /// Returns `false` in headless runs, on failed clips, or once the picture has landed.
    public var isSeeking: Bool {
        #if os(WASI)
        if let transport = inner.transport { return transport.clip.isSeeking }
        #elseif os(Android)
        if let transport = inner.transport { return transport.isSeeking }
        #endif
        guard MediaPlaybackGate.isEnabled else { return false }
        inner.lock.lock()
        defer { inner.lock.unlock() }
        guard !inner.state.isFailed else { return false }
        #if os(Windows) && canImport(CRuneMedia)
        if inner.request.seek != nil || inner.decoder?.isSeeking == true { return true }
        #elseif canImport(AVFoundation) && !os(watchOS)
        if inner.request.seek != nil || inner.appleSession.pendingSeek != nil { return true }
        #endif
        return inner.machine.settle.isWaiting
    }

    public var time: Double {
        #if os(WASI)
        if let transport = inner.transport {
            let c = transport.state
            return transport.clip.liveTime(live: c.isLive) ?? c.time
        }
        #elseif os(Android)
        if let transport = inner.transport { return transport.time }
        #endif
        openHeadlessAudioIfNeeded()
        #if canImport(AVFoundation) && !os(watchOS)
        if Thread.isMainThread, let live = appleLiveTime() { return live }
        #endif
        inner.lock.lock()
        defer { inner.lock.unlock() }
        #if os(Windows) && canImport(CRuneMedia)
        if inner.state == .playing, inner.request.seek == nil, !inner.machine.settle.isWaiting,
           inner.meta.kind == .audio || inner.surface?.windowsVideoLayers?.isPresenting == true,
           let live = inner.decoder?.liveTime { return live }
        #endif
        return inner.currentTime
    }

    /// Media presentation timestamp (in seconds) of the video picture currently shown on `surface`
    /// (`Player::presented_time`, `#2051`). `nil` before any picture lands, for audio, or on failed clips.
    public var presentedTime: Double? {
        #if os(WASI)
        if let transport = inner.transport { return transport.clip.presentedTime }
        #elseif os(Android)
        if let transport = inner.transport { return transport.state.presented }
        #endif
        inner.lock.lock()
        defer { inner.lock.unlock() }
        guard inner.meta.kind == .video, !inner.state.isFailed else { return nil }
        return inner.presentedTime
    }

    public var duration: Double? {
        #if os(WASI) || os(Android)
        if let transport = inner.transport { return transport.state.duration }
        #endif
        openHeadlessAudioIfNeeded()
        inner.lock.lock()
        defer { inner.lock.unlock() }
        return inner.meta.duration
    }

    /// Nominal duration of one video frame in seconds, once loaded (`Player::frame_duration`, `#2051`).
    /// `nil` before loading, for audio clips, or when the video stream reports no valid positive frame rate.
    public var frameDuration: Double? {
        #if os(WASI) || os(Android)
        if let transport = inner.transport { return transport.meta.reportedFrameDuration }
        #endif
        inner.lock.lock()
        defer { inner.lock.unlock() }
        guard inner.meta.kind == .video, inner.hasLoadedMeta else { return nil }
        return inner.meta.reportedFrameDuration
    }

    public var size: (UInt32, UInt32)? {
        #if os(WASI) || os(Android)
        if let transport = inner.transport { return transport.state.size }
        #endif
        inner.lock.lock()
        defer { inner.lock.unlock() }
        return inner.meta.size
    }

    /// Display size in pixels with orientation applied (`Player::natural_size`).
    public var naturalSize: (UInt32, UInt32)? { size }

    /// The audio output device UID last set, or `nil` when following the system output (`Player::output_device`, `#1896`).
    public var outputDevice: String? {
        #if os(WASI) || os(Android)
        if let transport = inner.transport { return transport.state.outputDevice }
        #endif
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
        #if os(WASI) || os(Android)
        if let transport = inner.transport { return transport.state.isPlaying }
        #endif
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
        #if os(WASI) || os(Android)
        if let transport = inner.transport { return transport.state.looping }
        #endif
        inner.lock.lock()
        defer { inner.lock.unlock() }
        return inner.request.looping
    }

    public var isMuted: Bool {
        #if os(WASI) || os(Android)
        if let transport = inner.transport { return transport.state.muted }
        #endif
        inner.lock.lock()
        defer { inner.lock.unlock() }
        return inner.request.muted
    }

    public var volume: Float {
        #if os(WASI) || os(Android)
        if let transport = inner.transport { return transport.state.volume }
        #endif
        inner.lock.lock()
        defer { inner.lock.unlock() }
        return inner.request.volume
    }

    public var rate: Float {
        #if os(WASI) || os(Android)
        if let transport = inner.transport { return transport.state.rate }
        #endif
        inner.lock.lock()
        defer { inner.lock.unlock() }
        return inner.request.rate
    }

    public var meta: VideoMeta {
        #if os(WASI) || os(Android)
        if let transport = inner.transport { return transport.meta }
        #endif
        inner.lock.lock()
        defer { inner.lock.unlock() }
        return inner.meta
    }

    public func snapshot() -> VideoSnapshot {
        #if os(WASI) || os(Android)
        if let transport = inner.transport { return transport.snapshot() }
        #endif
        openHeadlessAudioIfNeeded()
        return inner.snapshot()
    }

    // MARK: - `SurfaceVideoAttachment` & Pull

    public func pull(clock: Double, wake: (@Sendable () -> Void)?) -> VideoPullResult {
        pull(clock: clock, wake: wake, drawnPixels: nil)
    }

    public func pull(clock: Double, wake: (@Sendable () -> Void)?, drawnPixels: SIMD2<UInt32>?) -> VideoPullResult {
        #if canImport(AVFoundation) && !os(watchOS)
        if MediaPlaybackGate.isEnabled {
            if let wake { inner.frameWaker.set(wake) }
            driveLiveOnPull()
            return Self.finalizePull(inner, surface: surface)
        }
        #endif
        return Self.pullInner(inner, surface: surface, clock: clock, wake: wake, drawnPixels: drawnPixels)
    }

    private static func pullInner(
        _ inner: Inner,
        surface: NativeSurface?,
        clock: Double,
        wake: (@Sendable () -> Void)?,
        drawnPixels: SIMD2<UInt32>?
    ) -> VideoPullResult {
        #if os(WASI)
        if let transport = inner.transport {
            return transport.pull(wake: wake) { [weak surface] frame, id in
                surface?.pushWebVideo(frame, frameId: id)
                return .success(())
            }
        }
        #elseif os(Android)
        if let transport = inner.transport { return transport.pull(clock: clock, surface: surface, wake: wake) }
        #endif
        if let wake { inner.frameWaker.set(wake) }

        if !MediaPlaybackGate.isEnabled {
            let decode = advanceHeadlessInner(inner, surface: surface, to: clock, drawnPixels: drawnPixels)
            let result = finalizePull(inner, surface: surface)
            return VideoPullResult(active: result.active, generation: result.generation, due: result.due, decode: decode)
        }
        #if os(Windows) && canImport(CRuneMedia)
        if MediaPlaybackGate.isEnabled, let surface { takeWindowsPicture(inner, surface: surface) }
        #endif

        return finalizePull(inner, surface: surface, canWaitForWake: inner.frameWaker.canWait)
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
        let gen = inner.generation
        let audio = inner.meta.kind == .audio
        #if os(Linux) && canImport(CRuneMedia)
        let loading = inner.state == .loading
        #endif
        #if os(Windows) && canImport(CRuneMedia)
        let live = MediaPlaybackGate.isEnabled
        let playing = inner.state == .playing
        let waitingForPicture = active && live && (playing || inner.state == .loading)
        let due = waitingForPicture ? inner.pictureDue : nil
        #endif
        inner.lock.unlock()

        if audio { return VideoPullResult(active: false, generation: gen) }
        if needPlaceholder, let surface {
            pushVideoPlaceholder(onto: surface)
        }
        #if os(Linux) && canImport(CRuneMedia)
        if active && canWaitForWake && MediaPlaybackGate.isEnabled {
            let heartbeat = loading ? VideoPhases.loadPatienceSeconds : 0.25
            return VideoPullResult(active: true, generation: gen, due: .now.advanced(by: .seconds(heartbeat)))
        }
        #endif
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
        case .stream(let stream):
            return stream.ext.isEmpty ? nil : stream.ext.lowercased()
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
            if ext == "spx" {
                return "unsupported audio container .spx (Speex)"
            }
            if ["ogg", "oga", "opus", "webm", "mka", "mkv"].contains(ext) && !oggAudioEnabled {
                return "unsupported audio or video container .\(ext) (ogg-audio feature disabled)"
            }
        }
        let url = source.locationURL
        if url.isFileURL,
           !url.path.utf8.contains(0),
           (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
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

        #if canImport(AVFoundation) && !os(watchOS)
        do { try source.validateAppleAsset(headers: headers, allowMissing: true) }
        catch { markFailed(String(describing: error)); return }
        #elseif os(Linux) && canImport(CRuneMedia)
        do { try LinuxMediaSource.validate(inner.lock.withLock { inner.request }) }
        catch { markFailed(String(describing: error)); return }
        #elseif os(Windows) && canImport(CRuneMedia)
        do { try WindowsMediaSource.validate(inner.lock.withLock { inner.request }) }
        catch { markFailed(String(describing: error)); return }
        #endif
        #if canImport(CRuneMedia)
        // Explicit desktop players delegate codec discovery to GStreamer
        // or Media Foundation. Preserve eager format errors when a file
        // cannot be opened or when using the legacy inferred-kind initializer.
        let reportUnsupported = inner.inferAudio ||
            (url.isFileURL && !FileManager.default.fileExists(atPath: url.path))
        #else
        let reportUnsupported = true
        #endif
        #if OggAudio && canImport(CRuneForeignAudio) && os(macOS)
        let oggAudio = kind == .audio
        #else
        let oggAudio = false
        #endif
        if reportUnsupported, let reason = Self.unsupportedFormatReason(for: source, oggAudioEnabled: oggAudio) {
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
        let asset = source.makeAVAsset(url: url, headers: headers, precise: true)
        if MediaPlaybackGate.isEnabled {
            let openNow = inner.lock.withLock {
                inner.asset = asset
                return kind == .audio || inner.request.playing
            }
            if openNow { requestApplePoster() }
        } else if !inner.openVideoOnPull && (url.isFileURL || source.isStream) {
            // Preserve synchronous first-frame layout in headless Swift hosts.
            do { try loadAssetMetadataSynchronously(asset, requestedKind: kind) }
            catch { markFailed(String(describing: error)) }
        } else {
            inner.lock.withLock { inner.asset = asset }
        }
        #elseif canImport(CRuneMedia)
        if MediaPlaybackGate.isEnabled {
            #if os(Windows)
            // A window drawing the video (or an explicit preload) opens its live reader.
            if kind == .video { return }
            #endif
            // Native demuxer discovery may wait for a remote stream or device.
            inner.mediaQueue.async { [inner] in Self.openDesktop(inner) }
        } else if !inner.openVideoOnPull && (url.isFileURL || source.isStream) {
            Self.openDesktop(inner)
        }
        #else
        markFailed(kind == .audio ? "audio playback isn't supported on this platform yet"
                                  : "video playback isn't supported on this platform yet")
        #endif
    }

    #if canImport(AVFoundation) && !os(watchOS)
    internal static func readAssetMetadata(
        _ asset: AVURLAsset,
        requestedKind: MediaKind,
        inferAudio: Bool,
        inspectDisplay: Bool = false
    ) throws -> (VideoMeta, Orient, ColorGamut) {
        // Headless hosts consume the result synchronously. Live decoding uses bounded workers.
        final class Box: @unchecked Sendable {
            var error: Error?
            var duration: Double?
            var videoTrack: AVAssetTrack?
            var hasAudio: Bool = false
            var naturalSize: CGSize = .zero
            var gamut: ColorGamut = .srgb
            var preferredTransform: CGAffineTransform = .identity
            var reportedFrameDuration: Double? = nil
        }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        let task = Task.detached {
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
                    if inspectDisplay, let formats = try? await vt.load(.formatDescriptions), let format = formats.first {
                        let size = CMVideoFormatDescriptionGetPresentationDimensions(
                            format, usePixelAspectRatio: true, useCleanAperture: true
                        )
                        if size.width > 0, size.height > 0 { box.naturalSize = size }
                        for description in formats {
                            guard let primaries = CMFormatDescriptionGetExtension(
                                description, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries
                            ) as? String else { continue }
                            if [kCMFormatDescriptionColorPrimaries_P3_D65 as String,
                                kCMFormatDescriptionColorPrimaries_DCI_P3 as String,
                                kCMFormatDescriptionColorPrimaries_ITU_R_2020 as String].contains(primaries) ||
                                MediaInfo.gamutFromCICPPrimaries(
                                    CVColorPrimariesGetIntegerCodePointForString(primaries as CFString)
                                ) == .displayP3 {
                                box.gamut = .displayP3
                                break
                            }
                        }
                    }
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
        guard sem.wait(timeout: .now() + VideoPhases.loadPatienceSeconds) == .success else {
            task.cancel()
            asset.cancelLoading()
            throw NativeSurfaceError.importFailed("timed out loading media metadata")
        }
        if let err = box.error {
            throw err
        }

        let orient: Orient
        let uprightSize: (UInt32, UInt32)?
        let kind: MediaKind
        if requestedKind == .video, box.videoTrack != nil {
            kind = .video
            orient = Orient.fromTransform(box.preferredTransform)
            guard let w = UInt32(exactly: abs(box.naturalSize.width).rounded()),
                  let h = UInt32(exactly: abs(box.naturalSize.height).rounded()), w > 0, h > 0 else {
                throw NativeSurfaceError.importFailed("video track has invalid dimensions")
            }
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
        return (meta, orient, box.gamut)
    }

    private struct OpenedAppleAsset: @unchecked Sendable {
        // The asset strongly retains a MediaStreamLoader. Keeping it alongside
        // the generator covers late range reads after the metadata pass.
        let asset: AVURLAsset
        let meta: VideoMeta
        let orient: Orient
    }

    private struct ApplePoster: Sendable {
        let opened: OpenedAppleAsset
        let frame: ByteFrame?
        let pts: Double?
    }

    private static func openAppleAsset(_ asset: AVURLAsset, request: MediaRequest,
                                       requestedKind: MediaKind, inferAudio: Bool) throws -> OpenedAppleAsset {
        var selected = asset
        let meta: VideoMeta
        let orient: Orient
        #if OggAudio && canImport(CRuneForeignAudio) && os(macOS)
        let foreign = requestedKind == .audio && ForeignAudioWave.recognizes(request.source)
        if foreign {
            guard let wave = try ForeignAudioWave.open(request, sniffFirst: false) else {
                throw NativeSurfaceError.importFailed("no Ogg or WebM audio")
            }
            selected = wave.makeAsset()
        }
        do {
            (meta, orient, _) = try readAssetMetadata(selected, requestedKind: requestedKind, inferAudio: inferAudio)
        } catch {
            guard requestedKind == .audio, !foreign,
                  let wave = try? ForeignAudioWave.open(request, sniffFirst: true) else { throw error }
            selected = wave.makeAsset()
            (meta, orient, _) = try readAssetMetadata(selected, requestedKind: .audio, inferAudio: false)
        }
        #else
        (meta, orient, _) = try readAssetMetadata(selected, requestedKind: requestedKind, inferAudio: inferAudio)
        #endif
        return OpenedAppleAsset(asset: selected, meta: meta, orient: orient)
    }

    private func loadAssetMetadataSynchronously(_ asset: AVURLAsset, requestedKind: MediaKind) throws {
        let request = inner.lock.withLock { inner.request }
        let opened = try Self.openAppleAsset(asset, request: request, requestedKind: requestedKind,
                                             inferAudio: inner.inferAudio)
        let (initialTime, shouldDecodePoster) = Self.commitLoadedMetadata(inner, meta: opened.meta, orient: opened.orient) {
            inner.asset = opened.asset
        }
        if MediaPlaybackGate.isEnabled {
            schedulePlaybackWork { [weak self] in self?.synchronizePlayback() }
        } else if shouldDecodePoster {
            decodeHeadlessFrame(at: initialTime)
        }
    }

    private static let applePosterPool = ApplePosterPool(
        maxWorkers: min(maxPosterWorkers, ProcessInfo.processInfo.activeProcessorCount))

    private func requestApplePoster() {
        guard MediaPlaybackGate.isEnabled else { return }
        inner.lock.lock()
        guard !inner.state.isFailed, let asset = inner.asset, inner.avPlayer == nil else {
            inner.lock.unlock()
            return
        }
        let request = inner.request
        let meta = inner.meta
        let wantsFrame = meta.kind == .video && !request.playing
        let at = inner.currentTime
        let needsFrame = wantsFrame && (inner.request.seek != nil || inner.lastDecodedTime != at)
        guard !inner.hasLoadedMeta || needsFrame,
              inner.posters.request(at: at, generation: inner.seekGen, wantsFrame: wantsFrame) else {
            inner.lock.unlock()
            return
        }
        let inferAudio = inner.inferAudio
        let initial = inner.hasLoadedMeta ? OpenedAppleAsset(asset: asset, meta: meta, orient: inner.orient) : nil
        inner.lock.unlock()

        Self.applePosterPool.enqueue(isLive: { [weak self] in self != nil }, run: { [weak self] in
            var opened = initial
            var generator: AVAssetImageGenerator?
            while let ticket = self?.takeApplePosterRequest() {
                let result = autoreleasepool {
                    Result<ApplePoster, any Error> {
                        if opened == nil {
                            opened = try Self.openAppleAsset(asset, request: request,
                                                             requestedKind: meta.kind, inferAudio: inferAudio)
                        }
                        guard let opened else { throw NativeSurfaceError.importFailed("media could not be opened") }
                        guard ticket.wantsFrame, opened.meta.kind == .video else {
                            return ApplePoster(opened: opened, frame: nil, pts: nil)
                        }
                        let decoder = generator ?? Self.makeAppleGenerator(
                            asset: opened.asset, applyTransform: true, maxSize: Self.posterMaxDimension)
                        generator = decoder
                        let at = opened.meta.duration == nil ? ticket.at :
                            opened.meta.frameTime(for: opened.meta.frameIndex(at: ticket.at))
                        let (frame, pts) = try Self.decodeAppleFrame(generator: decoder, at: at)
                        return ApplePoster(opened: opened, frame: frame, pts: pts)
                    }
                }
                DispatchQueue.main.async { [weak self] in self?.acceptApplePoster(ticket, result) }
            }
        }, fail: { [weak self] in
            guard let ticket = self?.failApplePosterRequest() else { return }
            DispatchQueue.main.async { [weak self] in
                self?.acceptApplePoster(ticket, .failure(NativeSurfaceError.importFailed("failed to start media poster worker")))
            }
        })
    }

    private func takeApplePosterRequest() -> ApplePosterSlot.Request? {
        inner.lock.withLock { inner.posters.next() }
    }

    private func failApplePosterRequest() -> ApplePosterSlot.Request? {
        inner.lock.withLock { inner.posters.fail() }
    }

    private func acceptApplePoster(_ ticket: ApplePosterSlot.Request, _ result: Result<ApplePoster, any Error>) {
        inner.lock.lock()
        guard inner.posters.finish(ticket), !inner.state.isFailed,
              ticket.generation == inner.seekGen, inner.avPlayer == nil else {
            inner.lock.unlock()
            return
        }
        switch result {
        case .failure(let error):
            inner.failWhileLocked(String(describing: error))
            inner.lock.unlock()
            settleStateWaker()
        case .success(let poster):
            let opened = poster.opened
            inner.asset = opened.asset
            Self.updateLoadedMetadataLocked(inner, meta: opened.meta, orient: opened.orient)
            let wantsPlayer = inner.request.playing || inner.meta.kind == .audio
            let id = inner.nextFrameId
            if !wantsPlayer && poster.frame != nil { inner.nextFrameId &+= 1 }
            inner.lock.unlock()
            if wantsPlayer {
                synchronizePlayback()
            } else if let frame = poster.frame {
                do {
                    try surface.pushBytesOriented(frame, orient: .up, frameId: id)
                    inner.lock.withLock {
                        guard !inner.state.isFailed, inner.avPlayer == nil,
                              inner.seekGen == ticket.generation, !inner.request.playing else { return }
                        inner.lastDecodedTime = inner.currentTime
                        inner.presentedTime = poster.pts
                        inner.machine.settle.framed()
                        inner.machine.poster = .ready
                        inner.request.seek = nil
                    }
                } catch { markFailed(String(describing: error)) }
            } else {
                requestApplePoster()
            }
            settleStateWaker()
        }
    }

    #endif

    private static func commitLoadedMetadata(_ inner: Inner, meta: VideoMeta, orient: Orient, attach: () -> Void) -> (Double, Bool) {
        inner.lock.lock()
        attach()
        updateLoadedMetadataLocked(inner, meta: meta, orient: orient)
        let initialTime = inner.currentTime
        inner.lock.unlock()
        settleStateWakerInner(inner)
        return (initialTime, meta.kind == .video)
    }

    private static func updateLoadedMetadataLocked(_ inner: Inner, meta: VideoMeta, orient: Orient) {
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
        inner.generation &+= 1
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

    #if canImport(AVFoundation) && !os(watchOS)
    internal func withControlLockForTest(_ body: () -> Void) {
        inner.lock.withLock(body)
    }
    #endif

    internal func advanceHeadless(to now: Double) {
        Self.advanceHeadlessInner(inner, surface: surface, to: now)
    }

    @discardableResult
    private static func advanceHeadlessInner(_ inner: Inner, surface: NativeSurface?, to now: Double,
                                             drawnPixels: SIMD2<UInt32>? = nil) -> Duration {
        var decode: Duration = .zero
        var decodeAt: Double?
        var shouldSettleWaker = false

        #if canImport(CRuneMedia)
        let pending = inner.lock.withLock {
            !inner.hasLoadedMeta && !inner.state.isFailed && inner.missingFileError == nil &&
                (inner.openVideoOnPull || !inner.request.source.isFile)
        }
        if pending {
            let start = ContinuousClock.now
            openDesktop(inner)
            decode = start.duration(to: .now)
        }
        #elseif canImport(AVFoundation) && !os(watchOS)
        let pending = inner.lock.withLock {
            !inner.hasLoadedMeta && !inner.state.isFailed && (inner.openVideoOnPull || !inner.request.source.isFile)
                ? (inner.asset, inner.request, inner.meta.kind) : nil
        }
        if let (asset, request, kind) = pending, let asset {
            let start = ContinuousClock.now
            do {
                let opened = try openAppleAsset(asset, request: request, requestedKind: kind, inferAudio: inner.inferAudio)
                _ = commitLoadedMetadata(inner, meta: opened.meta, orient: opened.orient) { inner.asset = opened.asset }
            } catch {
                inner.lock.withLock { inner.failWhileLocked(String(describing: error)) }
                settleStateWakerInner(inner)
            }
            decode = start.duration(to: .now)
        }
        #endif
        let frameSize = surface?.currentFrame()?.size
        inner.lock.lock()
        // Headless playback opens the clip synchronously on its first pull.
        if inner.finishMissingFileProbeWhileLocked() {
            inner.lock.unlock()
            settleStateWakerInner(inner)
            return decode
        }
        if case .failed = inner.state {
            inner.lock.unlock()
            return decode
        }
        let wasPlaying = inner.request.playing
        if wasPlaying {
            if case .ready = inner.state {
                inner.state = .playing
                shouldSettleWaker = true
            }
            let prevClock: Double
            if let prev = inner.lastHeadlessClock {
                prevClock = min(prev, now)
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
        } else {
            inner.lastHeadlessClock = nil
        }
        let index = inner.meta.frameIndex(at: inner.currentTime)
        let generation = inner.seekGen
        var requested: UInt32 = .max
        if inner.meta.kind == .video, inner.hasLoadedMeta {
            if let natural = inner.meta.size {
                requested = VideoDrawnCap.requestedMaxSide(natural: SIMD2(natural.0, natural.1), drawnPixels: drawnPixels)
            } else if let drawnPixels, drawnPixels.x > 0, drawnPixels.y > 0 {
                requested = max(drawnPixels.x, drawnPixels.y)
            }
            if let duration = inner.meta.duration, duration.isFinite, duration > 0 {
                // Swift also makes synchronous first posters and explicit
                // seek pictures. They satisfy an equal or smaller request.
                let shown = inner.virtualFrame?.index ?? inner.lastDecodedTime.map { inner.meta.frameIndex(at: $0) }
                let cap = inner.virtualFrame?.maxSide ?? frameSize.map { max($0.0, $0.1) } ?? 0
                if frameSize == nil || requested > cap || (wasPlaying && shown != index) {
                    decodeAt = inner.meta.frameTime(for: index)
                }
            } else if frameSize == nil || (wasPlaying && abs(inner.currentTime - (inner.lastDecodedTime ?? -1)) >= 1 / 120) {
                // Live streams can omit a duration, in which case there
                // is no fixed last frame to clamp against.
                decodeAt = inner.currentTime
            }
        }
        if shouldSettleWaker { inner.generation &+= 1 }
        inner.lock.unlock()

        if let t = decodeAt, let surface {
            let start = ContinuousClock.now
            decodeHeadlessFrameInner(inner, surface: surface, at: t, drawnPixels: drawnPixels, painting: true)
            decode += start.duration(to: .now)
            if let size = surface.currentFrame()?.size {
                inner.lock.withLock {
                    if inner.seekGen == generation && !inner.state.isFailed {
                        inner.virtualFrame = (index, max(requested, size.0, size.1))
                    }
                }
            }
        }
        if shouldSettleWaker {
            settleStateWakerInner(inner)
        }
        return decode
    }

    private func decodeHeadlessFrame(at timeSeconds: Double) {
        Self.decodeHeadlessFrameInner(inner, surface: surface, at: timeSeconds)
    }

    private static func decodeHeadlessFrameInner(_ inner: Inner, surface: NativeSurface, at timeSeconds: Double,
                                                  drawnPixels: SIMD2<UInt32>? = nil, painting: Bool = false) {
        #if canImport(AVFoundation) && !os(watchOS)
        inner.lock.lock()
        guard let asset = inner.asset, inner.meta.kind == .video, let upright = inner.meta.size else {
            inner.lock.unlock()
            return
        }
        let orient = inner.orient
        let dimensions = orient.swaps ? SIMD2(upright.1, upright.0) : SIMD2(upright.0, upright.1)
        let generation = inner.seekGen
        let frameId = inner.nextFrameId
        inner.nextFrameId &+= 1
        let step = inner.meta.frameStep
        let local = asset.url.isFileURL || inner.request.source.isStream
        // The Swift API exposes a synchronous natural-size first poster.
        // Its eager decode must not pin the playback stream at full size.
        let reader = painting ? inner.virtualReader : AppleVirtualVideo()
        inner.lock.unlock()

        do {
            let (picture, pts, rotation) = try reader.decode(
                asset: asset, allowReader: local, natural: dimensions, orient: orient,
                time: timeSeconds, step: step, drawnPixels: drawnPixels)
            guard inner.lock.withLock({ inner.asset === asset && inner.seekGen == generation }) else { return }
            try picture.push(to: surface, orient: rotation, id: frameId)
            inner.lock.withLock {
                guard inner.seekGen == generation, !inner.state.isFailed else { return }
                inner.lastDecodedTime = timeSeconds
                inner.presentedTime = inner.meta.duration.map { min(max(0, pts), $0) } ?? max(0, pts)
                inner.machine.settle.framed()
            }
        } catch {
            inner.lock.withLock {
                if inner.seekGen == generation { inner.failWhileLocked(String(describing: error)) }
            }
            settleStateWakerInner(inner)
        }
        #elseif canImport(CRuneMedia)
        let (decoder, lastTime, generation) = inner.lock.withLock { (inner.decoder, inner.lastDecodedTime, inner.seekGen) }
        guard let decoder, decoder.meta.kind == .video else { return }
        do {
            // Preserve the requested timestamp through the native still
            // reader. VFR sample boundaries may lie off the nominal grid.
            if lastTime == timeSeconds, surface.currentFrame() != nil { return }
            let sample = max(0, timeSeconds)
            if let frame = try decoder.frame(at: sample, retaining: surface.currentFrame() == nil ? nil : lastTime) {
                try publishDesktopFrame(frame, decoder: decoder, inner: inner, surface: surface, time: timeSeconds, seekGen: generation)
            }
        } catch {
            failDesktop(inner, error)
        }
        #endif
    }

    #if canImport(AVFoundation) && !os(watchOS)
    static func makeAppleGenerator(asset: AVURLAsset, applyTransform: Bool,
                                           maxSize: CGFloat? = nil) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = applyTransform
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        if let maxSize { generator.maximumSize = CGSize(width: maxSize, height: maxSize) }
        return generator
    }

    static func decodeAppleFrame(generator: AVAssetImageGenerator, at timeSeconds: Double) throws -> (ByteFrame, Double) {
        let target = CMTime(seconds: max(0.0, timeSeconds), preferredTimescale: 600_000)
        final class ImageResult: @unchecked Sendable {
            var image: CGImage?
            var pts: Double?
            var error: (any Error)?
        }
        let result = ImageResult()
        let done = DispatchSemaphore(value: 0)
        let task = Task.detached {
            defer { done.signal() }
            do {
                let (image, actual) = try await generator.image(at: target)
                result.image = image
                let pts = CMTimeGetSeconds(actual)
                if pts.isFinite { result.pts = max(0, pts) }
            } catch { result.error = error }
        }
        guard done.wait(timeout: .now() + VideoPhases.loadPatienceSeconds) == .success else {
            task.cancel()
            generator.cancelAllCGImageGeneration()
            throw NativeSurfaceError.importFailed("timed out decoding a video picture")
        }
        if let error = result.error { throw error }
        guard let image = result.image else { throw NativeSurfaceError.importFailed("empty video picture") }
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        let gamut = videoImageGamut(image)
        let (w, h, bytes) = try drawVideoCGImage(image, bitmapInfo: bitmapInfo, gamut: gamut).get()
        let frame = try ByteFrame(width: w, height: h, format: .bgra, color: .init(gamut: gamut), planes: [Data(bytes)])
        return (frame, result.pts ?? max(0, timeSeconds))
    }

    private func generateCGImageFrame(from asset: AVURLAsset, at timeSeconds: Double, applyTransform: Bool = false) -> ByteFrame? {
        let generator = Self.makeAppleGenerator(asset: asset, applyTransform: applyTransform)
        return try? Self.decodeAppleFrame(generator: generator, at: timeSeconds).0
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
                // Apply the pause to AVPlayer before offering a decoder for eviction.
                if MediaPlaybackGate.isEnabled {
                    schedulePlaybackWork { [weak self] in
                        guard let self, self.appleEvictable else { return }
                        Self.parkPlayerReturningEvicted(self)
                    }
                }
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
        for player in players where player.isAudio || player.isPlaying {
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
            owner.setAppleRate(owner.inner.lock.withLock { owner.inner.request.rate }, on: player)
        }
        func seek(to time: Double) {
            seek(to: time, exact: true)
        }
        func seek(to time: Double, exact: Bool) {
            owner?.beginAppleSeek(to: time, exact: exact, play: false, on: player)
        }
        func seekAndPlay(to time: Double) {
            seekAndPlay(to: time, exact: true)
        }
        func seekAndPlay(to time: Double, exact: Bool) {
            owner?.beginAppleSeek(to: time, exact: exact, play: true, on: player)
        }
        func setRate(_ rate: Float) {
            owner?.setAppleRate(rate, on: player)
        }
        func pause() {
            owner?.setAppleRate(0, on: player)
        }
        func requestPoster(at time: Double) {
            owner?.requestApplePoster()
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
        if !inner.hasLoadedMeta {
            inner.lock.unlock()
            requestApplePoster()
            return
        }
        let wantsPlay = inner.request.playing
        let req = inner.request
        let fresh = inner.avPlayer == nil
        let targetSeek = req.seek?.time ?? seekTo ?? (fresh && inner.currentTime > 0 ? inner.currentTime : nil)
        let isExactSeek = exact && (req.seek == nil || req.seekExact)
        if fresh {
            if !wantsPlay && inner.meta.kind == .video {
                inner.lock.unlock()
                requestApplePoster()
                return
            }
            inner.posters.cancel()
            let item = AVPlayerItem(asset: asset)
            let output: AVPlayerItemVideoOutput?
            if inner.meta.kind == .video {
                output = Self.makeVideoOutput()
                if let out = output {
                    out.suppressesPlayerRendering = true
                    item.add(out)
                }
            } else {
                output = nil
            }
            let player = AVPlayer(playerItem: item)
            player.actionAtItemEnd = .pause
            if asset.url.isFileURL || req.source.isStream { player.automaticallyWaitsToMinimizeStalling = false }
            inner.appleSession.createdAt = currentClockLocked()
            inner.avPlayer = player
            inner.avItem = item
            inner.videoOutput = output
            inner.machine.hasPlayer = true
            inner.isParked = false

            inner.statusObs = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
                DispatchQueue.main.async { [weak self, weak item] in
                    guard let self, let item, self.inner.lock.withLock({ self.inner.avItem === item }) else { return }
                    self.driveLiveOnPull()
                    self.inner.frameWaker.wake()
                }
            }
            inner.endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
            ) { [weak self, weak item] _ in
                guard let self, let item else { return }
                let current = self.inner.lock.withLock {
                    guard self.inner.avItem === item, self.inner.appleSession.pendingSeek == nil,
                          self.inner.request.seek == nil, self.inner.request.playing else { return false }
                    self.inner.appleSession.didPlayToEnd = true
                    return true
                }
                if current { self.driveLiveOnPull() }
            }
        }

        guard let player = inner.avPlayer else {
            inner.lock.unlock()
            return
        }
        let wasPlaying = inner.turnState.playing
        var requestWithSeek = req
        if let targetSeek, req.seek?.generation == nil || req.seek?.generation == inner.lastTurnSeekGen {
            inner.seekGen &+= 1
            requestWithSeek.seek = (targetSeek, inner.seekGen)
        }
        let seekRequested = VideoTurn.carry(from: requestWithSeek, into: &inner.turnState, lastSeekGen: &inner.lastTurnSeekGen)
        let turnSnapshot = inner.turnState
        if seekRequested {
            inner.request.seek = nil
            if !inner.machine.settle.isWaiting {
                inner.machine.settle.seek(to: turnSnapshot.time, exact: isExactSeek, now: currentClockLocked())
            }
        }
        inner.isParked = false
        ensureAudioTimerIfNeededLocked()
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
        #if os(macOS) && canImport(AVKit)
        if inner.pipSlot.isInterested {
            MainActor.assumeIsolated { _ = attachApplePiP(notifyViews: true) }
        }
        #endif
        if req.playing {
            if req.kind == .video { Self.releaseOtherAppleVideos(for: self, keepActive: false) }
            else { Self.unparkPlayer(self) }
        } else if appleEvictable {
            Self.parkPlayerReturningEvicted(self)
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
        inner.appleSession.beginStep()
        inner.turnState.playing = false
        inner.request.seek = nil
        inner.lastTurnSeekGen = inner.seekGen
        let cursor = inner.cursor
        let shownCM = inner.shownCM
        inner.snapAttemptSeq &+= 1
        let attempt = inner.snapAttemptSeq
        if canNativeStep && cursor == .offBoundary, let targetCM = shownCM {
            inner.suppressCM = targetCM
            inner.machine.settle.snap(attempt: AttemptToken(attempt), to: fallbackTarget,
                                      frames: frames, now: currentClockLocked())
        }
        inner.lock.unlock()

        player.pause()
        item.cancelPendingSeeks()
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
        player.seek(to: targetCM, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak player] finished in
            DispatchQueue.main.async {
                guard let self, let player else { return }
                let stillCurrent: Bool = self.inner.lock.withLock {
                    guard self.inner.snapAttemptSeq == attempt, !self.inner.state.isFailed,
                          self.inner.machine.settle.snapAttempt == AttemptToken(attempt),
                          self.inner.avPlayer === player, self.inner.request.seek == nil,
                          !self.inner.request.playing else { return false }
                    let started = self.inner.machine.settle.since
                    self.inner.machine.settle.seek(to: fallbackTarget, exact: true, now: started)
                    return true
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
            self.inner.frameWaker.wake()
        }
        timer.resume()
        inner.audioTimer = timer
    }

    private func startApplePlayback(_ player: AVPlayer, rate: Float) {
        let local = inner.lock.withLock { inner.asset?.url.isFileURL == true || inner.request.source.isStream }
        if local { player.playImmediately(atRate: rate) }
        else { player.rate = rate }
    }

    private func setAppleRate(_ rate: Float, on player: AVPlayer) {
        let current = CMTimeGetSeconds(player.currentTime())
        let command: AppleVideoSession.Command = inner.lock.withLock {
            guard inner.avPlayer === player, !inner.state.isFailed, inner.request.playing == (rate > 0) else { return .none }
            if rate > 0 {
                if inner.machine.settle.isSnapping { inner.machine.settle.clear() }
                inner.snapAttemptSeq &+= 1
                inner.suppressCM = nil
                inner.cursor = .offBoundary
            }
            return inner.appleSession.setRate(rate, current: current, now: currentClockLocked())
        }
        performApple(command, on: player)
    }

    private func beginAppleSeek(to time: Double, exact: Bool, play: Bool, on player: AVPlayer) {
        let command: AppleVideoSession.Command = inner.lock.withLock {
            guard inner.avPlayer === player, !inner.state.isFailed, inner.request.seek == nil else { return .none }
            inner.snapAttemptSeq &+= 1
            inner.suppressCM = nil
            inner.cursor = .offBoundary
            if exact, let shown = inner.presentedTime, abs(shown - time) < 1e-6 {
                inner.machine.settle.seek(to: time, sameFrame: true, now: currentClockLocked())
            }
            let resume = play && inner.request.playing ? inner.request.rate : nil
            return inner.appleSession.seek(to: time, exact: exact, playAfter: resume, now: currentClockLocked())
        }
        performApple(command, on: player)
    }

    private func completeAppleSeek(_ seq: UInt64, finished: Bool, on player: AVPlayer) {
        let current = CMTimeGetSeconds(player.currentTime())
        let duration = player.currentItem.map { CMTimeGetSeconds($0.duration) } ?? .nan
        let command: AppleVideoSession.Command? = inner.lock.withLock {
            guard inner.avPlayer === player, inner.appleSession.pendingSeek?.seq == seq,
                  inner.request.seek == nil, !inner.state.isFailed else { return nil }
            let command = inner.appleSession.seekDone(
                seq: seq, finished: finished, current: current, duration: inner.meta.duration ?? duration,
                frameDuration: inner.meta.reportedFrameDuration, stillPlaying: inner.request.playing, now: currentClockLocked())
            inner.generation &+= 1
            return command
        }
        guard let command else { return }
        performApple(command, on: player)
        settleStateWaker()
    }

    /// Issue AVFoundation operations only on the main queue and after unlocking
    /// control state. A pending completion belongs to both one player and one seek.
    private func performApple(_ command: AppleVideoSession.Command, on player: AVPlayer) {
        switch command {
        case .none: break
        case .pause:
            player.pause()
        case .start(let rate):
            let wanted = inner.lock.withLock {
                inner.avPlayer === player && inner.request.playing && !inner.state.isFailed &&
                    inner.request.seek == nil && inner.appleSession.desiredRate == rate
            }
            if wanted { startApplePlayback(player, rate: rate) }
        case .seek(let seq, let at, let exact):
            let target = CMTime(seconds: at, preferredTimescale: 600_000)
            let tolerance: CMTime = exact ? .zero : .positiveInfinity
            player.pause()
            player.seek(to: target, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self, weak player] done in
                DispatchQueue.main.async {
                    guard let self, let player else { return }
                    self.completeAppleSeek(seq, finished: done, on: player)
                }
            }
        case .recreate(let at):
            let restart = inner.lock.withLock {
                guard inner.avPlayer === player, inner.request.playing, !inner.state.isFailed,
                      !inner.pipSlot.phase.pinsPlayer, inner.request.seek == nil else { return false }
                let resume = max(inner.currentTime, at)
                inner.currentTime = inner.meta.duration.map { min($0, resume) } ?? resume
                inner.machine.time = inner.currentTime
                inner.generation &+= 1
                return true
            }
            guard restart else { return }
            dropAVPlayer(preservingRecreates: true)
            // Wait for the next visible pull to recreate the player. The old
            // decoder's surfaces can retire while the last picture stays up.
            settleStateWaker()
        case .ended:
            let looping: Bool? = inner.lock.withLock {
                guard inner.avPlayer === player, inner.request.playing, inner.request.seek == nil,
                      !inner.state.isFailed else { return nil }
                let loop = inner.machine.observe(time: inner.meta.duration ?? inner.currentTime, atEnd: true)
                inner.currentTime = inner.machine.time
                inner.generation &+= 1
                if loop {
                    inner.machine.settle.seek(to: 0, exact: true, now: currentClockLocked())
                    inner.seekGen &+= 1
                    inner.request.seek = (0, inner.seekGen)
                    inner.request.seekExact = true
                } else {
                    inner.machine.settle.clear()
                    inner.state = .ended
                    inner.request.playing = false
                    inner.turnState.playing = false
                }
                return loop
            }
            guard let looping else { return }
            if looping { synchronizePlayback() }
            else { setAppleRate(0, on: player) }
            settleStateWaker()
        }
    }

    private func driveLiveOnPull() {
        guard Thread.isMainThread else {
            schedulePlaybackWork { [weak self] in self?.driveLiveOnPull() }
            return
        }
        let (audio, playing, missing) = inner.lock.withLock {
            (inner.meta.kind == .audio, inner.request.playing, inner.avPlayer == nil && !inner.state.isFailed)
        }
        if !audio { Self.releaseOtherAppleVideos(for: self, keepActive: !playing) }
        if missing { synchronizePlayback() }
        guard let (player, item) = inner.lock.withLock({ () -> (AVPlayer, AVPlayerItem)? in
            guard let player = inner.avPlayer, let item = inner.avItem, !inner.state.isFailed else { return nil }
            return (player, item)
        }) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        switch item.status {
        case .failed:
            markFailed(item.error?.localizedDescription ?? "AVPlayerItem failed")
            dropAVPlayer()
            return
        case .readyToPlay:
            break
        default:
            let started = inner.lock.withLock { inner.appleSession.createdAt }
            if let started, now - started > VideoPhases.loadPatienceSeconds {
                markFailed("Timed out waiting for AVPlayerItem")
                dropAVPlayer()
            }
            return
        }

        #if os(macOS) && canImport(AVKit)
        if inner.pipSlot.phase.isActive { MainActor.assumeIsolated { syncApplePiPTransport(player) } }
        #endif
        let duration = CMTimeGetSeconds(item.duration)
        let presentationSize = item.presentationSize
        let currentCM = player.currentTime()
        let current = currentCM.isNumeric ? CMTimeGetSeconds(currentCM) : 0
        let (expired, pending, output, generation, canPlay) = inner.lock.withLock {
            if !inner.hasLoadedMeta {
                if duration.isFinite, duration > 0 { inner.meta.duration = duration }
                if !audio, let w = UInt32(exactly: presentationSize.width.rounded()), w > 0,
                   let h = UInt32(exactly: presentationSize.height.rounded()), h > 0 {
                    inner.meta.size = (w, h)
                }
                inner.meta.hasSound = audio
                inner.hasLoadedMeta = true
                inner.machine.duration = inner.meta.duration
                inner.machine.run = .ready(duration: inner.meta.duration)
                inner.state = inner.request.playing ? .playing : .ready
                inner.generation &+= 1
            }
            let command = inner.appleSession.expireSeek(current: current, now: now)
            inner.machine.settle.expire(now: now)
            let pending = inner.appleSession.pendingSeek != nil || inner.request.seek != nil ||
                inner.machine.settle.isSnapping
            return (command, pending, inner.videoOutput, inner.seekGen, inner.appleSession.desiredRate > 0)
        }
        performApple(expired, on: player)
        guard !pending else { settleStateWaker(); return }

        var raw: Double?
        if let output {
            let itemTime = output.itemTime(forHostTime: CACurrentMediaTime())
            raw = itemTime.isNumeric ? CMTimeGetSeconds(itemTime) : nil
            let preferCurrent = AppleVideoPlayback.useCurrentForQuery(
                raw: raw, current: currentCM.isNumeric ? current : nil, playing: canPlay)
            let query = preferCurrent ? currentCM : itemTime
            var displayTime = CMTime.invalid
            if query.isNumeric, output.hasNewPixelBuffer(forItemTime: query),
               let buffer = output.copyPixelBuffer(forItemTime: query, itemTimeForDisplay: &displayTime) {
                let stamp = displayTime.isNumeric ? displayTime : query
                let frame: (UInt64, Orient)? = inner.lock.withLock {
                    guard inner.seekGen == generation, inner.avPlayer === player,
                          !inner.state.isFailed else { return nil }
                    if let suppress = inner.suppressCM, CMTimeCompare(stamp, suppress) == 0 { return nil }
                    inner.suppressCM = nil
                    inner.shownCM = stamp
                    let pts = max(0, CMTimeGetSeconds(stamp))
                    inner.appleSession.noteFrame(pts, now: now)
                    inner.presentedTime = inner.meta.duration.map { min(pts, $0) } ?? pts
                    inner.machine.settle.framed()
                    let id = inner.nextFrameId
                    inner.nextFrameId &+= 1
                    return (id, inner.orient)
                }
                if let (id, orient) = frame {
                    do {
                        try surface.pushOriented(CoreVideoPixelBuffer.fromRaw(buffer), orient: orient, frameId: id)
                    } catch {
                        markFailed(String(describing: error))
                        dropAVPlayer()
                        return
                    }
                }
            }
        }
        let status = player.timeControlStatus
        let rate = player.rate
        let command: AppleVideoSession.Command = inner.lock.withLock {
            guard inner.avPlayer === player, !inner.state.isFailed, inner.seekGen == generation else { return .none }
            let observed = inner.appleSession.frameTime(raw: raw, current: currentCM.isNumeric ? current : nil)
            let local = !audio && (inner.request.source.isFile || inner.request.source.isStream)
            let action = inner.appleSession.inspect(
                waiting: status == .waitingToPlayAtSpecifiedRate, paused: status == .paused,
                rate: rate, current: current, duration: inner.meta.duration ?? duration,
                localVideo: local, pip: inner.pipSlot.phase, now: now)
            let moving = inner.request.playing
            inner.machine.settle.observe(current: current, playing: moving, isAudio: audio)
            inner.machine.settle.expire(now: now)
            if !inner.machine.settle.isPending {
                let time = moving && !audio ? observed : current
                _ = inner.machine.observe(time: time, atEnd: false)
                inner.currentTime = inner.machine.time
                let reachedEnd = inner.meta.duration.map { $0 > 0 && current >= $0 - 1e-3 } == true
                if moving && (reachedEnd || action == .ended) { return .ended }
            }
            return action == .ended ? .none : action
        }
        performApple(command, on: player)
        if audio {
            let idleTimer: DispatchSourceTimer? = inner.lock.withLock {
                guard !inner.request.playing, inner.request.seek == nil,
                      inner.appleSession.pendingSeek == nil, !inner.machine.settle.isWaiting else { return nil }
                defer { inner.audioTimer = nil }
                return inner.audioTimer
            }
            idleTimer?.cancel()
        }
        if appleEvictable && !inner.lock.withLock({ inner.isParked }) {
            Self.parkPlayerReturningEvicted(self)
        }
        settleStateWaker()
    }

    private var appleEvictable: Bool {
        let now = ProcessInfo.processInfo.systemUptime
        return inner.lock.withLock { appleEvictableLocked(at: now) }
    }

    private func appleEvictableLocked(at now: Double) -> Bool {
        inner.appleSession.evictable(
            playing: inner.request.playing, hasPlayer: inner.avPlayer != nil, isAudio: inner.meta.kind == .audio,
            loading: inner.state == .loading, pendingControl: inner.request.seek != nil,
            settle: inner.machine.settle, pip: inner.pipSlot.phase, now: now)
    }

    /// Never wait on an individual player's state while holding the shared
    /// parking lock. A busy decoder can be reconsidered on the next sweep.
    private var countsTowardParkingLimit: Bool {
        guard inner.lock.try() else { return false }
        defer { inner.lock.unlock() }
        return !inner.request.playing && !inner.pipSlot.phase.pinsPlayer
    }

    private static func releaseOtherAppleVideos(for active: Player, keepActive: Bool) {
        let records = parkedLock.withLock {
            parkedPlayers.compactMap { key, box -> (ObjectIdentifier, Player)? in
                guard let value = box.player else { return nil }
                return (key, value)
            }
        }
        let now = ProcessInfo.processInfo.systemUptime
        for (key, other) in records {
            let value = other.inner
            guard value.lock.try() else { continue }
            let action = value.appleSession.parkedAction(
                active: other === active, keepActive: keepActive, playing: value.request.playing,
                hasPlayer: value.avPlayer != nil, isAudio: value.meta.kind == .audio,
                loading: value.state == .loading, pendingControl: value.request.seek != nil,
                settle: value.machine.settle, pip: value.pipSlot.phase, now: now)
            if action != .keep { value.isParked = false }
            value.lock.unlock()
            if action == .keep { continue }
            parkedLock.withLock { parkedPlayers[key] = nil }
            if action == .release { other.dropAVPlayer(ifEvictableAt: now) }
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
                if p.countsTowardParkingLimit {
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
            if player.countsTowardParkingLimit {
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

        player.inner.lock.withLock { player.inner.isParked = !evicted.contains(where: { $0 === player }) }
        let now = ProcessInfo.processInfo.systemUptime
        for p in evicted { p.dropAVPlayer(ifEvictableAt: now) }
        return evicted
    }

    private static func unparkPlayer(_ player: Player) {
        parkedLock.lock()
        parkedPlayers.removeValue(forKey: ObjectIdentifier(player))
        parkedLock.unlock()
        player.inner.lock.withLock { player.inner.isParked = false }
    }

    private func dropAVPlayer(preservingRecreates: Bool = false, ifEvictableAt now: Double? = nil) {
        inner.lock.lock()
        // A concurrent play or seek can arrive after the registry selected
        // this candidate. Recheck under the same lock that detaches AVPlayer.
        if let now, !appleEvictableLocked(at: now) {
            inner.isParked = false
            inner.lock.unlock()
            return
        }
        let avp = inner.avPlayer
        let item = inner.avItem
        let output = inner.videoOutput
        let status = inner.statusObs
        let obs = inner.endObserver
        let timer = inner.audioTimer
        let recreates = inner.appleSession.stalls.recreates
        inner.avPlayer = nil
        inner.avItem = nil
        inner.videoOutput = nil
        inner.statusObs = nil
        inner.endObserver = nil
        inner.audioTimer = nil
        inner.isParked = false
        inner.machine.hasPlayer = false
        if !preservingRecreates && !inner.machine.settle.isWaiting && inner.shownCM != nil {
            inner.lastDecodedTime = inner.currentTime
        }
        inner.machine.settle.clear()
        inner.turnState.playing = false
        inner.snapAttemptSeq &+= 1
        inner.suppressCM = nil
        inner.shownCM = nil
        inner.cursor = .offBoundary
        inner.appleSession = AppleVideoSession()
        if preservingRecreates { inner.appleSession.stalls.setRecreates(recreates) }
        #if os(macOS) && canImport(AVKit)
        let controller = inner.pipController
        inner.pipController = nil
        #endif
        inner.lock.unlock()

        timer?.cancel()
        status?.invalidate()
        if let obs { NotificationCenter.default.removeObserver(obs) }
        #if os(macOS) && canImport(AVKit)
        if let controller {
            if Thread.isMainThread { MainActor.assumeIsolated { controller.detach() } }
            else { DispatchQueue.main.async { controller.detach() } }
        }
        #endif
        avp?.pause()
        avp?.cancelPendingPrerolls()
        item?.cancelPendingSeeks()
        if let output { item?.remove(output) }
        avp?.replaceCurrentItem(with: nil)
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
                let decoder = try DesktopMediaDecoder.open(request, existing: existing?.source, live: live, inferAudio: inner.inferAudio)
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
        // The latest step is already queued in request.seek. An older
        // dispatch block must never seek back over a newer request.
        Self.synchronizeDesktop(inner, seek: nil)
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
                        // appsink uses the transport clock and exposes each
                        // variable-rate sample only once.
                        let intervalForVideo = min(0.016, max(1.0 / 120.0, interval / Double(request.rate)))
                        timer.schedule(deadline: .now(), repeating: decoder.meta.kind == .video ? intervalForVideo : 0.02)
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
                if !request.playing { schedulePausedSeekPoll(inner, generation: generation) }
                settleStateWakerInner(inner)
            } catch {
                failDesktop(inner, error)
            }
        }
    }

    /// Audio seeks have no video callback. A paused video seek can also
    /// outlive the first preroll pull. Keep only one outstanding poll per
    /// generation and retire it on completion, replacement, or timeout.
    private static func schedulePausedSeekPoll(_ inner: Inner, generation: UInt64) {
        let start = inner.lock.withLock {
            guard inner.seekGen == generation, inner.machine.settle.isWaiting, !inner.request.playing,
                  !inner.state.isFailed, inner.pausedSeekPoll != generation else { return false }
            inner.pausedSeekPoll = generation
            return true
        }
        guard start else { return }
        inner.mediaQueue.asyncAfter(deadline: .now() + 0.02) { [weak inner] in
            guard let inner else { return }
            inner.transportLock.withLock {
                let decoder = inner.lock.withLock { () -> DesktopMediaDecoder? in
                    guard inner.pausedSeekPoll == generation else { return nil }
                    inner.pausedSeekPoll = nil
                    guard inner.seekGen == generation, inner.machine.settle.isWaiting,
                          !inner.request.playing, !inner.state.isFailed else { return nil }
                    return inner.decoder
                }
                guard let decoder, !decoder.headless else { return }
                do {
                    let status = try decoder.status()
                    let seeking = decoder.isSeeking
                    if decoder.meta.kind == .video, let surface = inner.surface,
                       let frame = try decoder.frame(at: nil) {
                        try publishDesktopFrame(frame, decoder: decoder, inner: inner, surface: surface,
                                                time: status.time, seekGen: generation)
                    }
                    let settled = inner.lock.withLock {
                        guard inner.seekGen == generation, !inner.request.playing else { return false }
                        if !seeking {
                            inner.machine.settle.observe(current: status.time, playing: false, isAudio: decoder.meta.kind == .audio)
                        }
                        inner.machine.settle.expire(now: ProcessInfo.processInfo.systemUptime)
                        return !inner.machine.settle.isWaiting
                    }
                    if settled { inner.frameWaker.wake() }
                    else { schedulePausedSeekPoll(inner, generation: generation) }
                } catch { failDesktop(inner, error) }
            }
        }
    }

    #if os(Linux)
    private static func reconcileLinuxMetadata(_ inner: Inner, decoder: DesktopMediaDecoder) {
        let meta = decoder.negotiatedMetadata
        let changed = inner.lock.withLock {
            guard inner.decoder === decoder, !inner.state.isFailed, inner.meta != meta else { return false }
            inner.meta = meta
            inner.machine.duration = meta.duration
            inner.generation &+= 1
            return true
        }
        if changed { settleStateWakerInner(inner) }
    }
    #endif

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
                #if os(Linux)
                reconcileLinuxMetadata(inner, decoder: decoder)
                #endif
                let seeking = decoder.isSeeking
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
                    if !seeking {
                        inner.machine.settle.observe(current: status.time, playing: true, isAudio: decoder.meta.kind == .audio)
                    }
                    inner.machine.settle.expire(now: ProcessInfo.processInfo.systemUptime)
                    let restart = inner.machine.observe(time: status.time, atEnd: status.ended)
                    #if os(Linux)
                    if restart {
                        inner.seekGen &+= 1
                        inner.generation &+= 1
                        inner.request.seek = (0, inner.seekGen)
                        inner.request.seekExact = true
                        inner.lastDecodedTime = nil
                        inner.machine.settle.seek(to: 0, exact: true, now: ProcessInfo.processInfo.systemUptime)
                    }
                    #endif
                    if inner.machine.ended { inner.machine.settle.clear() }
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
                    else if decoder.meta.kind == .audio, status.time != previousTime { inner.frameWaker.wake() }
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
            let shownTime = decoder.lastPictureTime ?? time
            reconcileLinuxMetadata(inner, decoder: decoder)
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
            inner.lock.withLock {
                guard inner.decoder === decoder, inner.seekGen == seekGen, !inner.state.isFailed else { return }
                inner.presentedTime = shownTime
                inner.machine.settle.framed()
            }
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
        inner.presentedTime = pending.time
        inner.machine.settle.framed()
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

extension Player: VideoPresentationControl {
    internal var frameWaker: VideoWindowWakes { inner.frameWaker }
    internal var controlGeneration: UInt64 { inner.controlGeneration }
}

#if canImport(AVFoundation) && !os(watchOS)
extension Player {
    /// During system playback the view may never pull another frame.
    private func appleLiveTime() -> Double? {
        guard MediaPlaybackGate.isEnabled, inner.lock.try() else { return nil }
        let live = inner.request.playing && inner.appleSession.desiredRate > 0 &&
            inner.appleSession.pendingSeek == nil && !inner.machine.settle.isWaiting &&
            (inner.meta.kind == .audio || inner.pipSlot.phase.isActive)
        let player = live ? inner.avPlayer : nil
        let duration = inner.meta.duration
        inner.lock.unlock()
        guard let player else { return nil }
        let seconds = CMTimeGetSeconds(player.currentTime())
        guard seconds.isFinite else { return nil }
        return max(0, min(duration ?? seconds, seconds))
    }
}
#endif

#if os(macOS) && canImport(AVKit)
extension Player {
    var nativePictureInPictureActive: Bool { inner.pipSlot.phase.isActive }

    var canEnterNativePictureInPicture: Bool {
        guard MediaPlaybackGate.isEnabled else { return false }
        let (kind, failed, missing) = inner.lock.withLock {
            (inner.meta.kind, inner.state.isFailed, inner.avPlayer != nil && inner.pipController == nil)
        }
        guard kind == .video, !failed else { return false }
        let slot = inner.pipSlot
        slot.markInterested()
        if Thread.isMainThread {
            return MainActor.assumeIsolated {
                guard ApplePictureInPicture.supported else { return false }
                _ = attachApplePiP(notifyViews: false)
                return slot.phase.canEnter
            }
        }
        if missing {
            DispatchQueue.main.async { [weak self] in _ = self?.attachApplePiP(notifyViews: true) }
        }
        return slot.phase.canEnter
    }

    func requestNativePictureInPicture(_ start: Bool) {
        guard MediaPlaybackGate.isEnabled else { return }
        let work: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            if start {
                guard !isAudio else { return }
                inner.pipSlot.markInterested()
                attachApplePiP(notifyViews: true)?.request(true)
            } else {
                let controller = inner.lock.withLock { inner.pipController }
                controller?.request(false)
            }
        }
        if Thread.isMainThread { MainActor.assumeIsolated(work) }
        else { DispatchQueue.main.async(execute: work) }
    }

    @MainActor
    private func attachApplePiP(notifyViews: Bool) -> ApplePictureInPicture? {
        guard inner.pipSlot.isInterested, MediaPlaybackGate.isEnabled else { return nil }
        let (existing, player, output, size, eligible) = inner.lock.withLock {
            (inner.pipController, inner.avPlayer, inner.videoOutput, inner.meta.size,
             inner.meta.kind == .video && !inner.state.isFailed)
        }
        guard eligible, let player, let output else { return nil }
        if let existing {
            existing.refresh(size: size, notifyViews: notifyViews)
            return existing
        }
        guard let controller = ApplePictureInPicture(slot: inner.pipSlot, player: player,
                                                    output: output, size: size, notify: { [weak self] source, effect in
            self?.applyApplePiP(source, effect)
        }) else { return nil }
        let installed = inner.lock.withLock {
            guard inner.avPlayer === player, inner.pipController == nil, !inner.state.isFailed else { return false }
            inner.pipController = controller
            return true
        }
        guard installed else { return nil }
        controller.refresh(size: size, notifyViews: notifyViews)
        return controller
    }

    @MainActor
    private func applyApplePiP(_ source: ApplePictureInPicture, _ effect: ApplePiP.Effect) {
        guard inner.lock.withLock({ inner.pipController === source }) else { return }
        switch effect {
        case .unpark:
            Self.unparkPlayer(self)
        case .maybePark:
            if appleEvictable { Self.parkPlayerReturningEvicted(self) }
        case .resetStall:
            inner.lock.withLock { inner.appleSession.stalls.noteSeekStarted() }
        case .wakeViews:
            inner.lock.withLock { inner.generation &+= 1 }
            settleStateWaker()
        case .syncPlayback:
            syncApplePiPTransport(source.player)
        case .recycleController:
            // Some AVKit builds neither stop nor acknowledge the request.
            // Replace only the controller that missed its acknowledgement.
            let player = source.player
            let wasRunning = player.timeControlStatus != .paused
            let resume = inner.lock.withLock {
                inner.pipController = nil
                return wasRunning && inner.request.playing ? inner.appleSession.desiredRate : 0
            }
            source.detach()
            if resume > 0 && player.timeControlStatus == .paused && player.rate == 0 {
                startApplePlayback(player, rate: resume)
            }
            _ = attachApplePiP(notifyViews: false)
            inner.lock.withLock {
                inner.appleSession.stalls.noteSeekStarted()
                inner.generation &+= 1
            }
            if appleEvictable { Self.parkPlayerReturningEvicted(self) }
            settleStateWaker()
        case .startController, .stopController:
            break // The AVKit wrapper handles these on its own controller.
        }
    }

    @MainActor
    private func syncApplePiPTransport(_ player: AVPlayer) {
        let status = player.timeControlStatus
        let avRate = player.rate
        let current = CMTimeGetSeconds(player.currentTime())
        let duration = player.currentItem.map { CMTimeGetSeconds($0.duration) } ?? .nan
        let now = ProcessInfo.processInfo.systemUptime
        let changed = inner.lock.withLock {
            guard inner.avPlayer === player, !inner.state.isFailed else { return false }
            let editing = inner.turnState.playing != inner.request.playing ||
                inner.turnState.rate != inner.request.rate ||
                inner.request.seek.map { $0.generation != inner.lastTurnSeekGen } == true
            let applied = inner.turnState.playing ? inner.turnState.rate : 0
            let sync = ApplePiP.classify(.init(
                controlPlaying: inner.request.playing,
                controlPaused: !inner.request.playing && inner.state == .ready,
                hasPendingControl: editing, appliedRate: applied,
                desiredRate: inner.appleSession.desiredRate,
                hasPendingSeek: inner.appleSession.pendingSeek != nil,
                avWaiting: status == .waitingToPlayAtSpecifiedRate,
                avPaused: status == .paused, avPlaying: status == .playing,
                avRate: avRate, didPlayToEnd: inner.appleSession.didPlayToEnd,
                current: current, duration: inner.meta.duration ?? duration))
            guard sync != .none else { return false }
            var control = VideoPhases.PhaseControl(rate: inner.request.rate)
            control.time = inner.currentTime
            control.duration = inner.meta.duration
            control.run = inner.request.playing ? .playing(anchorClock: nil, anchorTime: nil) : .paused
            control.cursor = inner.cursor
            guard ApplePiP.apply(sync, to: &control, current: current) else { return false }
            inner.cursor = control.cursor
            inner.currentTime = control.time
            inner.machine.time = control.time
            inner.machine.playing = control.isPlaying
            inner.machine.ended = false
            inner.request.playing = control.isPlaying
            inner.turnState.playing = control.isPlaying
            inner.state = control.isPlaying ? .playing : .ready
            inner.appleSession.adoptedPiPTransport(sync, current: current, now: now)
            inner.generation &+= 1
            return true
        }
        if changed { settleStateWaker() }
    }
}
#endif

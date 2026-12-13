#if !os(WASI)
import Foundation

/// The native host installs its decoder once. Custom embedded hosts can supply
/// a factory before attaching their first Activity.
public func installAndroidPlayerFactory(_ factory: any AndroidPlayerFactory) {
    AndroidPlayers.shared.install(factory)
}

public func pauseAllAndroidPlayers() {
    for player in AndroidPlayers.shared.live() { player.pauseForBackground() }
}

public func releaseAllAndroidPlayers() {
    for player in AndroidPlayers.shared.live(removing: true) { player.release() }
}

final class AndroidPlayers: @unchecked Sendable {
    static let shared = AndroidPlayers()
    private final class Weak {
        weak var player: AndroidVideoPlayback?
        init(_ player: AndroidVideoPlayback) { self.player = player }
    }
    private let lock = NSLock()
    private var installed: (any AndroidPlayerFactory)?
    private var players: [Weak] = []

    func install(_ factory: any AndroidPlayerFactory) {
        lock.withLock {
            if installed == nil { installed = factory }
        }
    }

    func factory() throws -> any AndroidPlayerFactory {
        guard let factory = lock.withLock({ installed }) else {
            throw AndroidMediaError("Android media player factory is unavailable")
        }
        return factory
    }

    func register(_ player: AndroidVideoPlayback) {
        lock.withLock {
            players.removeAll { $0.player == nil }
            players.append(Weak(player))
        }
    }

    func live(removing: Bool = false) -> [AndroidVideoPlayback] {
        lock.withLock {
            let live = players.compactMap(\.player)
            if removing { players.removeAll() } else { players.removeAll { $0.player == nil } }
            return live
        }
    }
}

/// Runs the shared phase reducer against the Android session. Session calls
/// enqueue worker commands. User callbacks and surface publication happen
/// after leaving the control lock, including terminal failure and teardown.
final class AndroidVideoPlayback: @unchecked Sendable {
    private let lock = NSLock()
    private let source: MediaSource
    private let headers: [(name: String, value: String)]
    private let registry: AndroidPlayers
    private let waker: WakerSlot
    private let frameWaker: VideoWindowWakes
    private let playbackEnabled: @Sendable () -> Bool
    private let events = DispatchQueue(label: "Rune.media.android.events", qos: .userInitiated)
    private var control: VideoPhases.PhaseControl
    private var session: (any AndroidPlayerSession)?
    private var knownMeta: VideoMeta?
    private var virtualSample: Int64?
    private var released = false
    private var epoch: UInt64 = 0

    init(
        request: MediaRequest, waker: WakerSlot = WakerSlot(), frameWaker: VideoWindowWakes = VideoWindowWakes(),
        registry: AndroidPlayers = .shared, playbackEnabled: @escaping @Sendable () -> Bool = { MediaPlaybackGate.isEnabled }
    ) {
        self.registry = registry
        self.waker = waker
        self.frameWaker = frameWaker
        self.playbackEnabled = playbackEnabled
        source = request.source
        headers = request.headers
        control = .init(kind: request.kind, muted: request.muted, rate: request.rate,
                        looping: request.looping, volume: request.volume)
        control.setOutputDevice(request.outputDevice)
        if let seek = request.seek {
            VideoPhases.phaseStep(&control, request.seekExact ? .seek(seek.time) : .seekFast(seek.time))
        }
        if request.playing { VideoPhases.phaseStep(&control, .play) }
        do {
            _ = try AndroidMedia.resolve(source, headers: headers, checkFile: false)
            registry.register(self)
        } catch { control.fail(.custom(String(describing: error))) }
    }

    deinit { session?.close() }

    static var now: Double { Double(RuneExecutionContext.uptimeNanoseconds) / 1e9 }
    var state: VideoPhases.PhaseControl { lock.withLock { control } }
    var meta: VideoMeta {
        lock.withLock { knownMeta ?? VideoMeta(kind: control.kind, duration: nil, size: nil, hasSound: false) }
    }
    var isSeeking: Bool {
        lock.withLock {
            guard !control.isFailed else { return false }
            let seeking = session?.status().seeking == true
            return seeking || (playbackEnabled() && control.isSeeking)
        }
    }

    var time: Double {
        lock.withLock {
            if control.isLive, let status = session?.status(), let time = AndroidMedia.seconds(status.positionUs) {
                return control.clampTime(time)
            }
            return control.time
        }
    }

    func snapshot() -> VideoSnapshot {
        let c = state
        return VideoSnapshot(kind: c.kind == .audio ? .audio : .video, state: c.state, time: c.time,
                             duration: c.duration, size: c.size, rate: c.rate, looping: c.looping, muted: c.muted)
    }

    func send(_ event: VideoPhases.PhaseEvent) {
        edit { VideoPhases.phaseStep(&$0, event) }
    }

    func edit(_ body: (inout VideoPhases.PhaseControl) -> Void) {
        let apply = lock.withLock {
            guard !released else { return false }
            let before = control
            body(&control)
            if control != before && before.generation == control.generation { control.generation &+= 1 }
            return shouldDrive
        }
        if apply { drive() }
        waker.tell(state.generation)
        frameWaker.wake()
    }

    private var shouldDrive: Bool {
        playbackEnabled() && (session != nil || control.isPlaying || (control.kind == .audio && control.seek != nil))
    }

    func enable() {
        if lock.withLock({ shouldDrive }) { drive() }
    }

    private func onWorkerEvent(_ token: UInt64) {
        // Even a synchronous callback during factory.open must not re-enter
        // the same session while its initial command is still being applied.
        events.async { [weak self] in
            guard let self, let kind = self.lock.withLock({
                !self.released && self.epoch == token && self.session != nil ? self.control.kind : nil
            }) else { return }
            if kind == .audio { self.drive() } else { self.frameWaker.wake() }
        }
    }

    func pauseForBackground() {
        let notify = lock.withLock {
            let wasPlaying = control.isPlaying
            if wasPlaying {
                VideoPhases.phaseStep(&control, .pause)
                control.generation &+= 1
            }
            session?.pauseForBackground()
            return wasPlaying
        }
        if notify {
            waker.tell(state.generation)
            frameWaker.wake()
        }
    }

    func release() {
        let current = lock.withLock { () -> (any AndroidPlayerSession)? in
            guard !released else { return nil }
            released = true
            epoch &+= 1
            let result = session
            session = nil
            VideoPhases.phaseStep(&control, .release)
            return result
        }
        current?.close()
    }

    private func stopLocked() {
        epoch &+= 1
        let old = session
        session = nil
        old?.close()
    }

    private func failLocked(_ error: any Error) {
        control.fail(.custom(String(describing: error)))
        VideoPhases.phaseStep(&control, .release)
        stopLocked()
    }

    private func carryLocked(_ event: VideoPhases.PhaseEvent, facts: VideoPhases.PhaseMeta? = nil) {
        for effect in VideoPhases.phaseStep(&control, event) {
            switch effect {
            case .placeholder, .askPoster, .showPoster, .makePlayer, .orient, .setOutputDevice: break
            case .readFacts:
                if let facts { control.open(.success(facts)) }
            case .dropPlayer: stopLocked()
            case .setMuted(let muted): session?.setMuted(muted)
            case .setVolume(let volume): session?.setVolume(volume)
            case .setRate(let rate): session?.setRate(rate)
            case .seekTo(let at): session?.seek(to: AndroidMedia.microseconds(at), exact: true)
            case .seekFastTo(let at): session?.seek(to: AndroidMedia.microseconds(at), exact: false)
            case .stepBy(_, let fallback): session?.seek(to: AndroidMedia.microseconds(fallback), exact: true)
            case .snapForStep(let token, _): carryLocked(.snapDone(attempt: token, finished: false))
            case .restart(let rate): session?.restart(rate: rate)
            }
        }
    }

    private struct Picture {
        let frame: ByteFrame
        let orientation: Orient
        let id: UInt64
    }

    private func runLocked(now: Double, pushVideo: Bool) throws -> Picture? {
        guard !control.isFailed else { stopLocked(); return nil }
        if !control.stage.hasPlayer || session == nil {
            let resolved = try AndroidMedia.resolve(source, headers: headers)
            let factory = try registry.factory()
            epoch &+= 1
            let token = epoch
            session = try factory.open(AndroidOpenSpec(
                source: resolved, headers: headers, videoEnabled: control.kind == .video,
                muted: control.muted, volume: control.volume, wake: { [weak self] in self?.onWorkerEvent(token) }
            ))
            carryLocked(.playerMade(created: now))
        }
        guard let session else { return nil }
        let status = session.status()
        if let error = status.error { throw AndroidMediaError(error) }
        let facts: VideoPhases.PhaseMeta?
        if status.ready {
            let metadata = try status.metadata(kind: control.kind)
            knownMeta = metadata
            facts = .init(duration: metadata.duration ?? .infinity, size: metadata.size,
                          frame: metadata.frameStep, sound: metadata.hasSound)
        } else {
            facts = nil
        }
        carryLocked(.item(status.ready ? .ready : .loading, now: now), facts: facts)
        guard control.stage.hasPlayer && !control.isFailed else {
            if self.session != nil { stopLocked() }
            return nil
        }
        if let facts, control.stage.isReady, control.meta != facts { control.open(.success(facts)) }
        carryLocked(.reconcile(now: now))
        guard control.stage.isReady else { return nil }

        var picture: Picture?
        var landed: Double?
        if control.kind == .video, pushVideo, !session.status().seeking, let frame = try session.takeFrame() {
            let bytes = try frame.byteFrame()
            picture = Picture(frame: bytes, orientation: frame.orientation, id: control.nextFrameId())
            let stamp = control.clampTime(frame.presentationTime)
            landed = stamp
            carryLocked(.framed(shown: stamp))
        }
        let current = session.status()
        if !current.seeking {
            // The session clears ended atomically when accepting a seek.
            // A later EOS with seeking cleared can be the only completion
            // signal if the seek passed the last decodable picture.
            if current.ended, case .ready(let start, let mute, let gain, let rate, var settle, let shown) = control.stage {
                settle.clear()
                control.stage = .ready(created: start, muted: mute, volume: gain, rate: rate, settle: settle, shown: shown)
            }
            let seconds = control.clampTime(AndroidMedia.seconds(current.positionUs) ?? 0)
            let frameTime = control.kind == .video ? landed ?? control.presented ?? seconds : nil
            carryLocked(.follow(current: seconds, stopped: current.ended, frameTime: frameTime, now: now))
        }
        carryLocked(.finish(now: now))
        return picture
    }

    private func nextDue(now: Double) -> ContinuousClock.Instant? {
        guard !control.isFailed, !released else { return nil }
        switch control.stage {
        case .loading(let created, _, _):
            let remaining = max(0, min(VideoPhases.loadPatienceSeconds, created + VideoPhases.loadPatienceSeconds - now))
            return ContinuousClock.now.advanced(by: .seconds(remaining))
        case .ready where control.isActive:
            return ContinuousClock.now.advanced(by: .milliseconds(250))
        default: return nil
        }
    }

    @discardableResult
    func drive(
        now: Double = AndroidVideoPlayback.now,
        push: ((ByteFrame, Orient, UInt64) throws -> Void)? = nil
    ) -> VideoPullResult {
        let picture: Picture? = lock.withLock {
            guard !released, playbackEnabled() else { return nil }
            do { return try runLocked(now: now, pushVideo: push != nil) }
            catch { failLocked(error); return nil }
        }
        if let picture {
            do { try push?(picture.frame, picture.orientation, picture.id) }
            catch { lock.withLock { failLocked(error) } }
        }
        let result = lock.withLock {
            VideoPullResult(active: !released && !control.isFailed && control.isActive && control.stage.hasPlayer,
                            generation: control.generation, due: nextDue(now: now))
        }
        waker.tell(result.generation)
        return result
    }

    /// A virtual clock samples MediaExtractor without creating a live audio
    /// track. Explicit seeks still refresh a sample within one nominal frame.
    func virtualPull(clock: Double, surface: NativeSurface?) -> VideoPullResult {
        var cost = Duration.zero
        let picture: Picture? = lock.withLock {
            guard !released, !control.isFailed else { return nil }
            do {
                let factory = try registry.factory()
                if knownMeta == nil {
                    let start = ContinuousClock.now
                    defer { cost += start.duration(to: .now) }
                    let resolved = try AndroidMedia.resolve(source, headers: headers)
                    let status = try factory.probeMetadata(resolved, headers: headers, videoEnabled: control.kind == .video)
                    let metadata = try status.metadata(kind: control.kind)
                    knownMeta = metadata
                    control.open(.success(.init(
                        duration: metadata.duration ?? .infinity, size: metadata.size,
                        frame: metadata.frameStep, sound: metadata.hasSound
                    )))
                }
                let seeking = control.seek != nil || control.pendingStep != nil
                carryLocked(.clock(clock))
                guard control.kind == .video, let index = control.meta?.frameIndex(control.time),
                      seeking || index != virtualSample else { return nil }
                let start = ContinuousClock.now
                defer { cost += start.duration(to: .now) }
                let resolved = try AndroidMedia.resolve(source, headers: headers)
                let frame = try factory.decodeStill(resolved, headers: headers, atUs: AndroidMedia.microseconds(control.time))
                let bytes = try frame.byteFrame()
                virtualSample = index
                carryLocked(.framed(shown: frame.presentationTime))
                return Picture(frame: bytes, orientation: frame.orientation, id: control.nextFrameId())
            } catch { failLocked(error); return nil }
        }
        if let picture {
            do { try surface?.pushBytesOriented(picture.frame, orient: picture.orientation, frameId: picture.id) }
            catch { lock.withLock { failLocked(error) } }
        }
        let c = state
        waker.tell(c.generation)
        return VideoPullResult(active: c.isPlaying && !c.isFailed, generation: c.generation, decode: cost)
    }

    func resetHeadlessClock() {
        lock.withLock {
            if control.isPlaying { control.run = .playing(anchorClock: nil, anchorTime: nil) }
        }
    }

    func pull(clock: Double, surface: NativeSurface?, wake: (@Sendable () -> Void)?) -> VideoPullResult {
        if let wake { frameWaker.set(wake) }
        guard playbackEnabled() else { return virtualPull(clock: clock, surface: surface) }
        return drive { frame, orient, frameID in
            try surface?.pushBytesOriented(frame, orient: orient, frameId: frameID)
        }
    }
}
#endif

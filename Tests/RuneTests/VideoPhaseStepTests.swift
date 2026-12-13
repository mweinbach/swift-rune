import Testing
@testable import Rune

@Suite("Video sample stepping and presentation")
struct VideoPhaseStepTests {
    private typealias Meta = VideoPhases.PhaseMeta

    private struct Port: PhasePort {
        let meta: Meta
        var time = 0.0
        var sample: Double?
        var alivePlayer = false
        var rate: Float = 0
        var backward = true
        var stepped = [Int32]()
        var seeks = [Double]()
        var snaps = [(attempt: AttemptToken, frames: Int32)]()
        var poster: (at: Double, attempt: AttemptToken)?
        var reply: Double?

        func onMain() -> Bool { true }
        mutating func takePoster() -> (AttemptToken, Result<Meta, VideoPhases.PhaseError>)? {
            guard let poster, reply != nil else { return nil }
            self.poster = nil
            return (poster.attempt, .success(meta))
        }
        mutating func showPoster(nextId: () -> UInt64) -> Result<Void, VideoPhases.PhaseError> {
            _ = nextId()
            return .success(())
        }
        mutating func showPosterWithTime(nextId: () -> UInt64) -> Result<Double?, VideoPhases.PhaseError> {
            defer { reply = nil }
            return showPoster(nextId: nextId).map { reply }
        }
        mutating func askPoster(at: Double, attempt: AttemptToken) { poster = (at, attempt) }
        mutating func makePlayer() -> Result<Double, VideoPhases.PhaseError> {
            alivePlayer = true
            return .success(100)
        }
        mutating func dropPlayer() { alivePlayer = false }
        func unpark() {}
        func item() -> VideoPhases.PhaseItem { .ready }
        func orient() {}
        func itemFacts() -> Meta { meta }
        func alive() -> Bool { alivePlayer }
        func setMuted(_ muted: Bool) {}
        func setVolume(_ volume: Float) {}
        mutating func seekTo(_ at: Double) { seeks.append(at) }
        mutating func snapForStep(attempt: AttemptToken, frames: Int32) -> Bool {
            snaps.append((attempt, frames))
            return true
        }
        mutating func stepBy(_ frames: Int32) -> Bool {
            guard backward || frames > 0 else { return false }
            stepped.append(frames)
            return true
        }
        mutating func setRate(_ rate: Float) { self.rate = rate }
        mutating func restart(_ rate: Float) { self.rate = rate }
        mutating func frame(nextId: () -> UInt64) -> (Double, Result<Double?, VideoPhases.PhaseError>) {
            if sample != nil { _ = nextId() }
            return (time, .success(sample))
        }
        func current() -> Double { time }
        func stopped() -> Bool { rate == 0 }
    }

    private struct Clip {
        var state: VideoPhases.PhaseControl
        var port: Port
        var now = 100.0

        init(frame: Double = 0.25, duration: Double = 1, audio: Bool = false) {
            state = .init(kind: audio ? .audio : .video)
            port = Port(meta: .init(duration: duration, size: audio ? nil : (64, 36), frame: frame, sound: audio))
        }

        mutating func send(_ event: VideoPhases.PhaseEvent) {
            let effects = VideoPhases.phaseStep(&state, event)
            VideoTurn.phaseCarry(&state, port: &port, effects: effects)
        }
        mutating func pull(_ sample: Double? = nil, at time: Double? = nil) {
            port.time = time ?? sample ?? state.time
            port.sample = sample
            _ = VideoTurn.phaseTurn(&state, port: &port, now: now)
        }
        mutating func command(_ event: VideoPhases.PhaseEvent) {
            send(event)
            VideoTurn.phaseReconcile(&state, port: &port, now: now)
        }
        mutating func snap(_ attempt: AttemptToken, finished: Bool = true) {
            VideoTurn.phaseSnapDone(&state, port: &port, attempt: attempt, finished: finished)
        }
        mutating func start(at time: Double = 0, paused: Bool = true) {
            state.open(.success(port.meta))
            send(.play)
            pull(time)
            if paused { command(.pause) }
        }
    }

    @Test func presentationSurvivesSeekingAndParking() {
        let frame = 1001.0 / 60000
        var clip = Clip(frame: frame, duration: 20)
        #expect(clip.state.presented == nil)
        clip.start()
        let target = clip.port.meta.frameTime(959)
        let pts = 959 * frame
        clip.command(.seek(target))
        #expect(clip.state.presented == 0 && clip.state.isSeeking)
        clip.pull(pts, at: target)
        #expect(!clip.state.isSeeking)
        #expect(clip.state.presented == pts && clip.state.time == target)
        clip.pull()
        clip.send(.parked)
        #expect(clip.state.stage == .bare && clip.state.presented == pts)
        clip.send(.fail(.genericFailed))
        #expect(clip.state.presented == nil)
    }

    @Test func postersReportActualPTSAndAudioHasNoPicture() {
        var clip = Clip()
        clip.pull()
        #expect(clip.state.presented == nil)
        clip.port.reply = 0
        clip.pull()
        #expect(clip.state.presented == 0)
        clip.send(.seek(0.6))
        clip.pull()
        #expect(clip.state.isSeeking && clip.state.presented == 0)
        clip.port.reply = 0.5
        clip.pull()
        #expect(!clip.state.isSeeking && clip.state.time == 0.6)
        #expect(clip.state.presented == 0.5)

        var audio = Clip(audio: true)
        audio.start(paused: false)
        audio.send(.step(1))
        #expect(audio.state.isPlaying && !audio.state.isSeeking && audio.state.presented == nil)
    }

    @Test func nativeStepsPauseAndDeclinedBackwardStepUsesExactSeek() throws {
        var clip = Clip()
        clip.start(at: 0.25, paused: false)
        clip.command(.step(1))
        #expect(!clip.state.isPlaying && clip.state.isSeeking && clip.port.rate == 0)
        let snap = try #require(clip.port.snaps.first)
        #expect(snap.frames == 1 && clip.port.stepped.isEmpty && clip.port.seeks.isEmpty)
        clip.snap(snap.attempt)
        #expect(clip.port.stepped == [1] && clip.state.isSeeking)
        clip.pull(0.5)
        #expect(!clip.state.isSeeking && clip.state.presented == 0.5)
        clip.port.backward = false
        clip.command(.step(-1))
        #expect(clip.port.snaps.count == 1 && clip.port.stepped == [1])
        #expect(clip.port.seeks == [0.375] && clip.state.isSeeking)
        clip.pull(0.25, at: 0.375)
        clip.command(.step(1))
        #expect(clip.port.snaps.count == 2)
    }

    @Test func zeroPausesAndLargeStepsClampAtBothEnds() throws {
        var clip = Clip()
        clip.start(paused: false)
        for delta: Int32 in [0, -1, .min] {
            clip.command(.step(delta))
            #expect(!clip.state.isPlaying && !clip.state.isSeeking)
            #expect(clip.port.snaps.isEmpty && clip.port.stepped.isEmpty && clip.port.seeks.isEmpty)
        }
        clip.command(.step(.max))
        let snap = try #require(clip.port.snaps.first)
        #expect(snap.frames == 3)
        clip.snap(snap.attempt)
        clip.pull(0.75)
        clip.command(.step(1))
        #expect(clip.port.stepped == [3] && clip.port.snaps.count == 1)
        #expect(clip.port.seeks.isEmpty && !clip.state.isSeeking)
    }

    @Test func stepDuringSeekUsesThePendingTargetAndIgnoresTheStaleSnap() throws {
        var clip = Clip()
        clip.start()
        clip.command(.step(1))
        let first = try #require(clip.port.snaps.first?.attempt)
        clip.command(.step(1))
        #expect(clip.state.isSeeking && clip.port.seeks == [0.625])
        clip.snap(first)
        #expect(clip.port.stepped.isEmpty && clip.port.seeks == [0.625])
    }

    @Test func stepOnAPosterQueuesAnotherPoster() {
        var clip = Clip()
        clip.pull()
        clip.port.reply = 0
        clip.pull()
        #expect(clip.state.stage == .poster && clip.state.presented == 0)
        clip.send(.step(1))
        clip.pull()
        #expect(clip.port.poster?.at == 0.375 && clip.state.isSeeking)
        clip.port.reply = 0.25
        clip.pull()
        #expect(clip.state.presented == 0.25 && !clip.state.isSeeking)
        clip.state.run = .ended
        clip.send(.step(-1))
        #expect(clip.state.state == .ready && clip.state.isSeeking)
        clip.send(.fail(.genericFailed))
        clip.send(.step(1))
        #expect(!clip.state.isSeeking)
    }

    @Test func exactSeekSnapsOnlyOnceAndNeverPublishesAnIntermediateFrame() throws {
        let fd = 1001.0 / 60000
        let tick = 1.0 / 60000
        for delta: Int32 in [-1, 1] {
            for offset in [0, 0.25 * fd, 0.75 * fd, fd - tick] {
                var clip = Clip(frame: fd, duration: 10)
                clip.start()
                let pts = 10 * fd, target = pts + offset
                clip.command(.seek(target))
                #expect(clip.port.seeks == [target])
                clip.pull(pts, at: target)
                let id = clip.state.frameId
                #expect(!clip.state.isSeeking && clip.state.presented == pts)
                clip.command(.step(delta))
                let snap = try #require(clip.port.snaps.first)
                #expect(snap.frames == delta && clip.port.stepped.isEmpty)
                clip.pull(pts)
                #expect(clip.state.frameId == id && clip.state.isSeeking)
                clip.snap(snap.attempt)
                #expect(clip.port.stepped == [delta] && clip.state.isSeeking)
                let next = Double(10 + delta) * fd
                clip.pull(next)
                #expect(clip.state.frameId == id + 1 && clip.state.presented == next)
                #expect(!clip.state.isSeeking)
                clip.command(.step(delta))
                #expect(clip.port.snaps.count == 1 && clip.port.seeks.count == 1)
                #expect(clip.port.stepped == [delta, delta])
                clip.pull(Double(10 + 2 * delta) * fd)
                #expect(!clip.state.isSeeking)
            }
        }
    }

    @Test func supersedingControlsAndTimeoutFenceSnapCompletions() throws {
        var clip = Clip()
        clip.start()
        clip.command(.step(1))
        let first = try #require(clip.port.snaps.last?.attempt)
        clip.send(.seek(0.8))
        clip.snap(first)
        #expect(clip.port.stepped.isEmpty)
        clip.command(.reconcile(now: clip.now))
        #expect(clip.port.seeks == [0.8])
        clip.pull(0.75, at: 0.8)
        clip.command(.step(-1))
        let second = try #require(clip.port.snaps.last?.attempt)
        clip.command(.play)
        clip.snap(second)
        #expect(clip.port.stepped.isEmpty && clip.state.isPlaying)
        clip.command(.pause)
        clip.command(.step(-1))
        let third = try #require(clip.port.snaps.last?.attempt)
        clip.snap(third, finished: false)
        #expect(clip.port.stepped.isEmpty && clip.port.seeks == [0.8, 0.625])
        clip.pull(0.5, at: 0.625)
        clip.command(.seek(0.68))
        #expect(!clip.state.isSeeking)
        clip.command(.step(1))
        let fourth = try #require(clip.port.snaps.last?.attempt)
        #expect(clip.state.isSeeking)
        clip.now += 3
        clip.pull(nil, at: 0.68)
        #expect(!clip.state.isSeeking)
        clip.snap(fourth)
        #expect(clip.port.stepped.isEmpty)
    }

    @Test func variableRateVideoStepsBySampleInsteadOfNominalTime() throws {
        var clip = Clip(frame: 0.125)
        clip.start()
        clip.command(.seek(0.4))
        clip.pull(0.125, at: 0.4)
        #expect(clip.state.presented == 0.125)
        clip.command(.step(1))
        let snap = try #require(clip.port.snaps.first)
        #expect(snap.frames == 1)
        clip.snap(snap.attempt)
        #expect(clip.port.stepped == [1] && clip.port.seeks == [0.4])
        clip.pull(0.5)
        #expect(clip.state.presented == 0.5)
        clip.command(.step(-1))
        #expect(clip.port.snaps.count == 1 && clip.port.stepped == [1, -1])
    }

    @Test func phaseControlEqualityIncludesPendingWorkAndTheShownPicture() {
        let base = VideoPhases.PhaseControl()
        var edited = base
        edited.presented = 0
        #expect(edited != base)
        edited = base
        edited.pendingStep = 1
        #expect(edited != base)
        edited = base
        edited.setOutputDevice("device-id")
        #expect(edited != base)
        edited = base
        edited.cursor = .aligned
        #expect(edited != base)
    }
}

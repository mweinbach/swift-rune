import Foundation

/// Shared synchronized state between `AudioOutput` handles and the background audio worker (`rune_media::audio::worker::Shared`).
internal final class AudioOutputShared: @unchecked Sendable {
    private static let pollIntervalSeconds: Double = 0.005
    private static let activeWorkerKey = "rune.audioOutput.activeWorker"

    let spec: ValidatedAudioSpec
    let backend: AudioBackend
    let clock: AudioClock
    weak var owner: AudioOutput?

    private let condition = NSCondition()
    private var phase: AudioPhase = .initial
    private var buffer: AudioPcmBuffer
    private var volume: Float
    private var muted: Bool
    private var waker: Waker?
    private var events: [AudioEvent] = []
    private var flushSeq: UInt64 = 0
    private var shutdownRequested: Bool = false
    private var workerExited: Bool = false

    init(
        spec: ValidatedAudioSpec,
        backend: AudioBackend,
        clock: @escaping AudioClock,
        owner: AudioOutput?
    ) {
        self.spec = spec
        self.backend = backend
        self.clock = clock
        self.owner = owner
        self.buffer = AudioPcmBuffer(
            format: spec.format,
            frameBytes: spec.frameBytes,
            capacityFrames: spec.capacityFrames
        )
        self.volume = spec.volume
        self.muted = spec.muted
        self.waker = spec.waker
        syncOwnerLocked(now: clock())
    }

    private func syncOwnerLocked(now: Double) {
        guard let owner else { return }
        let pubState = phase.publicState
        let pubPos = phase.position(at: now, sampleRate: spec.sampleRate, queuedFrames: buffer.queuedFrames)
        let vol = volume
        let mut = muted
        owner.lock.withLock {
            owner.stateStorage = pubState
            owner.positionStorage = pubPos
            owner.volumeStorage = vol
            owner.mutedStorage = mut
        }
    }

    private func applyEffectsLocked(_ effects: [AudioMachineEffect]) -> (wakeWorker: Bool, wakerToNotify: Waker?) {
        var wakeWorker = false
        var emitted = false
        for effect in effects {
            switch effect {
            case .wakeWorker:
                wakeWorker = true
            case .clearBuffer:
                buffer.clear()
            case .rewindTail(let frames):
                _ = buffer.rewindTail(unheardFrames: frames)
            case .emit(let event):
                events.append(event)
                emitted = true
            }
        }
        return (wakeWorker, emitted ? waker : nil)
    }

    private func dispatchStep(_ event: AudioMachineEvent) {
        let now = clock()
        let result: (wakeWorker: Bool, wakerToNotify: Waker?) = {
            condition.lock()
            defer { condition.unlock() }
            let effects = AudioMachine.step(phase: &phase, sampleRate: spec.sampleRate, event: event)
            let out = applyEffectsLocked(effects)
            syncOwnerLocked(now: now)
            if out.wakeWorker {
                condition.broadcast()
            }
            return out
        }()
        result.wakerToNotify?.wake()
    }

    // MARK: - Producer API

    var capacityFrames: Int { spec.capacityFrames }

    var freeFrames: Int {
        condition.lock()
        defer { condition.unlock() }
        return buffer.freeFrames
    }

    var freeBytes: Int {
        condition.lock()
        defer { condition.unlock() }
        return buffer.freeBytes
    }

    func hasCapacity(_ frames: Int) -> Bool {
        freeFrames >= frames
    }

    func pushBytes(_ bytes: UnsafeBufferPointer<UInt8>) -> Result<Int, AudioPushError> {
        let now = clock()
        condition.lock()
        if phase.isLost {
            condition.unlock()
            return .failure(.deviceLost)
        }
        if phase.rejectsPushDraining {
            condition.unlock()
            return .failure(.draining)
        }
        let pushed = buffer.pushBytes(bytes)
        if case .success(let frames) = pushed, frames > 0 {
            let effects = AudioMachine.step(phase: &phase, sampleRate: spec.sampleRate, event: .pushed)
            let (wakeWorker, wakerToNotify) = applyEffectsLocked(effects)
            syncOwnerLocked(now: now)
            if wakeWorker {
                condition.broadcast()
            }
            condition.unlock()
            wakerToNotify?.wake()
            return .success(frames)
        }
        syncOwnerLocked(now: now)
        condition.unlock()
        return pushed
    }

    func play() {
        dispatchStep(.play(now: clock()))
    }

    func pause() {
        dispatchStep(.pause(now: clock()))
    }

    func flush() {
        let now = clock()
        let wakerToNotify: Waker? = {
            condition.lock()
            defer { condition.unlock() }
            flushSeq &+= 1
            let effects = AudioMachine.step(phase: &phase, sampleRate: spec.sampleRate, event: .flush(now: now))
            let (wakeWorker, wake) = applyEffectsLocked(effects)
            syncOwnerLocked(now: now)
            if wakeWorker {
                condition.broadcast()
            }
            return wake
        }()
        wakerToNotify?.wake()
    }

    func finish() {
        let now = clock()
        let wakerToNotify: Waker? = {
            condition.lock()
            defer { condition.unlock() }
            let hasBuffered = !buffer.isEmpty || phase.pendingDevice != nil
            let effects = AudioMachine.step(
                phase: &phase,
                sampleRate: spec.sampleRate,
                event: .finish(now: now, hasBuffered: hasBuffered)
            )
            let (wakeWorker, wake) = applyEffectsLocked(effects)
            syncOwnerLocked(now: now)
            if wakeWorker {
                condition.broadcast()
            }
            return wake
        }()
        wakerToNotify?.wake()
    }

    func setVolume(_ value: Float) {
        let clamped = AudioPcmBuffer.sanitizeVolume(value)
        let now = clock()
        condition.lock()
        volume = clamped
        syncOwnerLocked(now: now)
        condition.unlock()
    }

    var currentVolume: Float {
        condition.lock()
        defer { condition.unlock() }
        return volume
    }

    func setMuted(_ value: Bool) {
        let now = clock()
        condition.lock()
        muted = value
        syncOwnerLocked(now: now)
        condition.unlock()
    }

    var isMuted: Bool {
        condition.lock()
        defer { condition.unlock() }
        return muted
    }

    var currentState: AudioOutputState {
        condition.lock()
        defer { condition.unlock() }
        return phase.publicState
    }

    var isPlaying: Bool {
        condition.lock()
        defer { condition.unlock() }
        return phase.isPlaying
    }

    func currentPosition() -> AudioPosition {
        let now = clock()
        condition.lock()
        defer { condition.unlock() }
        _ = AudioMachine.step(phase: &phase, sampleRate: spec.sampleRate, event: .observe(now: now))
        let pos = phase.position(at: now, sampleRate: spec.sampleRate, queuedFrames: buffer.queuedFrames)
        syncOwnerLocked(now: now)
        return pos
    }

    func setWaker(_ newWaker: Waker?) {
        // Drop previous waker strictly outside the lock so a waker Drop calling `audio.state` never deadlocks.
        let oldWaker: Waker?
        condition.lock()
        oldWaker = waker
        waker = newWaker
        condition.unlock()
        _ = oldWaker
    }

    func takeEvents() -> [AudioEvent] {
        condition.lock()
        defer { condition.unlock() }
        let out = events
        events.removeAll(keepingCapacity: true)
        return out
    }

    func requestShutdownAndWait() {
        // Avoid self-joining when the last `AudioOutput` drops inside its own waker callback (`3462ac124`).
        let onOwnWorker = (RuneExecutionContext.locals[Self.activeWorkerKey] as? ObjectIdentifier) == ObjectIdentifier(self)
        condition.lock()
        shutdownRequested = true
        condition.broadcast()
        #if !os(WASI)
        if !onOwnWorker {
            let deadline = Date().addingTimeInterval(2.0)
            while !workerExited {
                if !condition.wait(until: deadline) {
                    break
                }
            }
        }
        #endif
        condition.unlock()
    }

    // MARK: - Worker Loop

    func runWorker(device: any AudioSinkDevice) {
        let myId = ObjectIdentifier(self)
        let prevWorker = RuneExecutionContext.locals[Self.activeWorkerKey]
        RuneExecutionContext.locals[Self.activeWorkerKey] = myId
        var scratch = [UInt8](repeating: 0, count: spec.quantumFrames * spec.frameBytes)
        defer {
            if let prevWorker {
                RuneExecutionContext.locals[Self.activeWorkerKey] = prevWorker
            } else {
                RuneExecutionContext.locals.removeObject(forKey: Self.activeWorkerKey)
            }
            condition.lock()
            workerExited = true
            condition.broadcast()
            condition.unlock()
        }

        while true {
            // 1. Inspect pending work or wait until there is something to do.
            enum WorkerAction {
                case exit
                case flushOnly
                case pauseRewind
                case writeQuantum(frames: Int, flushSeq: UInt64)
                case dryPoll
                case drainPoll
            }

            let action: WorkerAction = {
                condition.lock()
                defer { condition.unlock() }
                while true {
                    if shutdownRequested || phase.isLost {
                        return .exit
                    }
                    if let pending = phase.pendingDevice {
                        switch pending {
                        case .flushOnly: return .flushOnly
                        case .pauseRewind: return .pauseRewind
                        }
                    }
                    switch phase {
                    case .paused, .ended:
                        condition.wait()
                    case .deviceLost:
                        return .exit
                    case .playing(_, _, _, _, _, _, let started, let underrun, _):
                        if !buffer.isEmpty {
                            let gain = muted ? 0.0 : volume
                            let frames = buffer.peekScaled(
                                maxFrames: spec.quantumFrames,
                                gain: gain,
                                scratch: &scratch
                            )
                            if frames > 0 {
                                return .writeQuantum(frames: frames, flushSeq: flushSeq)
                            }
                        }
                        if started && !underrun {
                            return .dryPoll
                        }
                        // Idle-dry after underrun (or before first write): park with zero polling until push/state change.
                        condition.wait()
                    case .draining:
                        if !buffer.isEmpty {
                            let gain = muted ? 0.0 : volume
                            let frames = buffer.peekScaled(
                                maxFrames: spec.quantumFrames,
                                gain: gain,
                                scratch: &scratch
                            )
                            if frames > 0 {
                                return .writeQuantum(frames: frames, flushSeq: flushSeq)
                            }
                        }
                        return .drainPoll
                    }
                }
            }()

            switch action {
            case .exit:
                return

            case .flushOnly:
                switch device.flush() {
                case .success:
                    dispatchStep(.deviceFlushed)
                case .failure(.underrun):
                    dispatchStep(.deviceFlushed)
                case .failure(.lost(let reason)):
                    dispatchStep(.deviceLost(reason: reason, now: clock()))
                    return
                }

            case .pauseRewind:
                let lat: UInt64
                switch device.latencyFrames() {
                case .success(let frames):
                    lat = frames
                case .failure(.underrun):
                    lat = 0
                case .failure(.lost(let reason)):
                    dispatchStep(.deviceLost(reason: reason, now: clock()))
                    return
                }
                switch device.flush() {
                case .success, .failure(.underrun):
                    dispatchStep(.pauseFlushed(latency: lat))
                case .failure(.lost(let reason)):
                    dispatchStep(.deviceLost(reason: reason, now: clock()))
                    return
                }

            case .writeQuantum(let peekedFrames, let capturedFlushSeq):
                let byteCount = peekedFrames * spec.frameBytes
                let writeResult: Result<Int, AudioSinkError> = scratch.withUnsafeBufferPointer { buf in
                    device.write(UnsafeBufferPointer(rebasing: buf[0..<byteCount]))
                }
                let latencyResult: Result<UInt64, AudioSinkError>?
                if case .success = writeResult {
                    latencyResult = device.latencyFrames()
                } else {
                    latencyResult = nil
                }
                let pace = device.paceSeconds
                let now = clock()
                let outcome: (waker: Waker?, hasPending: Bool, acceptedZero: Bool, lost: Bool) = {
                    condition.lock()
                    defer { condition.unlock() }
                    let acceptedZero: Bool
                    let writeLost: Bool
                    var wakerToNotify: Waker? = nil
                    switch writeResult {
                    case .success(let rawAccepted):
                        let accepted = min(max(0, rawAccepted), peekedFrames)
                        acceptedZero = accepted == 0
                        writeLost = false
                        if flushSeq == capturedFlushSeq {
                            if accepted > 0 {
                                buffer.commitRead(frames: accepted)
                                phase.noteInFlightWrite(UInt64(accepted))
                            }
                            switch latencyResult {
                            case .success(let lat):
                                let effects = AudioMachine.step(
                                    phase: &phase,
                                    sampleRate: spec.sampleRate,
                                    event: .wrote(frames: UInt64(accepted), latency: lat, now: now)
                                )
                                (_, wakerToNotify) = applyEffectsLocked(effects)
                            case .failure(.underrun):
                                let effects = AudioMachine.step(
                                    phase: &phase,
                                    sampleRate: spec.sampleRate,
                                    event: .deviceUnderrun(now: now)
                                )
                                (_, wakerToNotify) = applyEffectsLocked(effects)
                            case .failure(.lost(let reason)):
                                let effects = AudioMachine.step(
                                    phase: &phase,
                                    sampleRate: spec.sampleRate,
                                    event: .deviceLost(reason: reason, now: now)
                                )
                                (_, wakerToNotify) = applyEffectsLocked(effects)
                            case nil:
                                break
                            }
                            syncOwnerLocked(now: now)
                        }
                    case .failure(.underrun):
                        acceptedZero = false
                        writeLost = false
                        if flushSeq == capturedFlushSeq {
                            let effects = AudioMachine.step(
                                phase: &phase,
                                sampleRate: spec.sampleRate,
                                event: .deviceUnderrun(now: now)
                            )
                            (_, wakerToNotify) = applyEffectsLocked(effects)
                            syncOwnerLocked(now: now)
                        }
                    case .failure(.lost(let reason)):
                        acceptedZero = false
                        writeLost = true
                        let effects = AudioMachine.step(
                            phase: &phase,
                            sampleRate: spec.sampleRate,
                            event: .deviceLost(reason: reason, now: now)
                        )
                        (_, wakerToNotify) = applyEffectsLocked(effects)
                        syncOwnerLocked(now: now)
                    }
                    let hasPending = phase.pendingDevice != nil
                    let lost = writeLost || phase.isLost
                    return (wakerToNotify, hasPending, acceptedZero, lost)
                }()
                outcome.waker?.wake()
                if outcome.lost {
                    return
                } else if outcome.hasPending {
                    continue
                } else if outcome.acceptedZero {
                    waitPaced(seconds: max(pace, 0.001))
                } else if pace > 0 {
                    waitPaced(seconds: pace)
                }

            case .dryPoll:
                switch device.latencyFrames() {
                case .success(let lat):
                    dispatchStep(.dryPoll(latency: lat, now: clock()))
                    if lat > 0 {
                        waitPaced(seconds: Self.pollIntervalSeconds)
                    }
                case .failure(.underrun):
                    dispatchStep(.deviceUnderrun(now: clock()))
                case .failure(.lost(let reason)):
                    dispatchStep(.deviceLost(reason: reason, now: clock()))
                    return
                }

            case .drainPoll:
                switch device.latencyFrames() {
                case .success(let lat):
                    dispatchStep(.drainPoll(latency: lat, now: clock()))
                    if lat > 0 {
                        waitPaced(seconds: Self.pollIntervalSeconds)
                    }
                case .failure(.underrun):
                    dispatchStep(.deviceUnderrun(now: clock()))
                case .failure(.lost(let reason)):
                    dispatchStep(.deviceLost(reason: reason, now: clock()))
                    return
                }
            }
        }
    }

    private func waitPaced(seconds: Double) {
        let clamped = max(0.001, seconds)
        condition.lock()
        if !shutdownRequested && phase.pendingDevice == nil {
            _ = condition.wait(until: Date().addingTimeInterval(clamped))
        }
        condition.unlock()
    }
}

/// Lifetime owner stored in `AudioOutput.backendStorage`; cleanly stops the worker on `deinit`.
internal final class AudioOutputEngine: @unchecked Sendable {
    let shared: AudioOutputShared

    init(shared: AudioOutputShared, device: any AudioSinkDevice) {
        self.shared = shared
        #if !os(WASI)
        let workerShared = shared
        let thread = Thread {
            workerShared.runWorker(device: device)
        }
        thread.name = "rune-audio-output"
        thread.start()
        #endif
    }

    deinit {
        shared.requestShutdownAndWait()
    }
}

// MARK: - AudioOutput Public API (`extension AudioOutput`)

extension AudioOutput {
    /// Opens the platform's real audio output device (`AudioOutput::open`).
    ///
    /// On Linux this probes PulseAudio (`libpulse-simple.so.0`) then ALSA (`libasound.so.2`) via `dlopen`.
    /// On platforms without an OS audio driver yet it validates `spec` and throws `AudioOutputError.unsupported`.
    public static func open(_ spec: AudioOutputSpec) throws -> AudioOutput {
        let validated = try spec.validate()
        let device: any AudioSinkDevice
        switch AudioPlatformBackend.open(spec: validated) {
        case .success(let sink): device = sink
        case .failure(let err): throw err
        }
        return makeOutput(spec: spec, validated: validated, device: device, clock: defaultAudioMonotonicNow)
    }

    /// Opens a real-time clock-paced silent audio output for headless hosts and tests (`AudioOutput::open_silent`).
    public static func openSilent(
        _ spec: AudioOutputSpec,
        clock: @escaping AudioClock = defaultAudioMonotonicNow
    ) throws -> AudioOutput {
        let validated = try spec.validate()
        let device = SilentAudioDevice(spec: validated, clock: clock)
        return makeOutput(spec: spec, validated: validated, device: device, clock: clock)
    }

    /// Internal constructor used by deterministic unit tests with custom fake devices and clocks.
    internal static func fromDevice(
        _ spec: AudioOutputSpec,
        device: any AudioSinkDevice,
        clock: @escaping AudioClock = defaultAudioMonotonicNow
    ) throws -> AudioOutput {
        let validated = try spec.validate()
        return makeOutput(spec: spec, validated: validated, device: device, clock: clock)
    }

    private static func makeOutput(
        spec: AudioOutputSpec,
        validated: ValidatedAudioSpec,
        device: any AudioSinkDevice,
        clock: @escaping AudioClock
    ) -> AudioOutput {
        let output = AudioOutput(spec: spec)
        let shared = AudioOutputShared(
            spec: validated,
            backend: device.backend,
            clock: clock,
            owner: output
        )
        let engine = AudioOutputEngine(shared: shared, device: device)
        output.lock.withLock {
            output.backendStorage = engine
        }
        return output
    }

    private var engine: AudioOutputEngine? {
        lock.withLock { backendStorage as? AudioOutputEngine }
    }

    public var format: SampleFormat { spec.format }
    public var sampleRate: UInt32 { spec.sampleRate }
    public var channels: UInt16 { spec.channels }
    public var backend: AudioBackend { engine?.shared.backend ?? .silent }

    /// Total app ring-buffer capacity in interleaved frames.
    public var capacityFrames: Int { engine?.shared.capacityFrames ?? 0 }
    /// Currently free interleaved frames available for pushing.
    public var freeFrames: Int { engine?.shared.freeFrames ?? 0 }
    /// Currently free bytes available for pushing.
    public var freeBytes: Int { engine?.shared.freeBytes ?? 0 }

    public func hasCapacity(_ frames: Int) -> Bool {
        engine?.shared.hasCapacity(frames) ?? false
    }

    /// Pushes raw little-endian interleaved PCM bytes matching `self.format`.
    @discardableResult
    public func pushBytes(_ bytes: [UInt8]) -> Result<Int, AudioPushError> {
        guard let shared = engine?.shared else { return .failure(.deviceLost) }
        return bytes.withUnsafeBufferPointer { shared.pushBytes($0) }
    }

    /// Pushes interleaved 16-bit signed PCM samples (requires `format == .i16`).
    @discardableResult
    public func pushI16(_ samples: [Int16]) -> Result<Int, AudioPushError> {
        guard spec.format == .i16 else { return .failure(.formatMismatch) }
        guard let shared = engine?.shared else { return .failure(.deviceLost) }
        if samples.count % Int(spec.channels) != 0 {
            return .failure(.unaligned)
        }
        return samples.withUnsafeBytes { raw in
            let buf = raw.bindMemory(to: UInt8.self)
            return shared.pushBytes(buf)
        }
    }

    /// Pushes interleaved 32-bit float PCM samples (requires `format == .f32`).
    @discardableResult
    public func pushF32(_ samples: [Float]) -> Result<Int, AudioPushError> {
        guard spec.format == .f32 else { return .failure(.formatMismatch) }
        guard let shared = engine?.shared else { return .failure(.deviceLost) }
        if samples.count % Int(spec.channels) != 0 {
            return .failure(.unaligned)
        }
        return samples.withUnsafeBytes { raw in
            let buf = raw.bindMemory(to: UInt8.self)
            return shared.pushBytes(buf)
        }
    }

    public func play() {
        engine?.shared.play()
    }

    public func pause() {
        engine?.shared.pause()
    }

    public func flush() {
        engine?.shared.flush()
    }

    public func finish() {
        engine?.shared.finish()
    }

    public func setVolume(_ value: Float) {
        if let shared = engine?.shared {
            shared.setVolume(value)
        } else {
            let clamped = AudioPcmBuffer.sanitizeVolume(value)
            lock.withLock { volumeStorage = clamped }
        }
    }

    public var volume: Float {
        engine?.shared.currentVolume ?? lock.withLock { volumeStorage }
    }

    public func setMuted(_ value: Bool) {
        if let shared = engine?.shared {
            shared.setMuted(value)
        } else {
            lock.withLock { mutedStorage = value }
        }
    }

    public var muted: Bool {
        engine?.shared.isMuted ?? lock.withLock { mutedStorage }
    }

    public var isPlaying: Bool {
        engine?.shared.isPlaying ?? false
    }

    /// Samples the live monotonic playback position (also syncing `self.position`).
    public func currentPosition() -> AudioPosition {
        if let shared = engine?.shared {
            return shared.currentPosition()
        }
        return position
    }

    /// Monotonic count of frames already heard at the speaker.
    public var heardFrames: UInt64 {
        currentPosition().heardFrames
    }

    /// Monotonic duration of audio already heard at the speaker in seconds.
    public var heardDurationSeconds: Double {
        currentPosition().heardSeconds
    }

    /// Installs or replaces the edge-triggered event waker (dropping any old waker outside the lock).
    public func setWaker(_ waker: Waker?) {
        engine?.shared.setWaker(waker)
    }

    /// Drains all pending `AudioEvent`s accumulated since the last call.
    public func takeEvents() -> [AudioEvent] {
        engine?.shared.takeEvents() ?? []
    }
}

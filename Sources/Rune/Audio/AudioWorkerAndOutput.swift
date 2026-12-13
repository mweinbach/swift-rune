import Foundation

internal typealias AudioDeviceOpener = @Sendable (ValidatedAudioSpec) throws -> any AudioSinkDevice

/// Shared state is accessed under one condition. Device I/O, wakers and client render callbacks
/// always run outside it, including when a device has to reopen on its original thread.
internal final class AudioOutputShared: @unchecked Sendable {
    fileprivate let condition = NSCondition()
    let requested: AudioOutputSpec
    let clock: AudioClock
    fileprivate var spec: ValidatedAudioSpec
    fileprivate var phase: AudioPhase = .initial
    fileprivate var buffer: AudioPcmBuffer
    fileprivate var render = AudioRenderState()
    fileprivate var volume: Float
    fileprivate var muted: Bool
    fileprivate var flushSeq: UInt64 = 0
    fileprivate var stopping = false
    private var backendStorage: AudioBackend
    private let waker = WakerSlot()
    private weak var activeWaker: Waker?
    private var events: [AudioEvent] = []
    private var eventGeneration: UInt64 = 0
    private static let maxEvents = 64

    init(requested: AudioOutputSpec, spec: ValidatedAudioSpec, backend: AudioBackend, clock: @escaping AudioClock) {
        self.requested = requested
        self.spec = spec
        self.backendStorage = backend
        self.clock = clock
        self.buffer = AudioPcmBuffer(format: spec.format, frameBytes: spec.frameBytes,
                                     capacityFrames: spec.capacityFrames, sampleRate: spec.sampleRate)
        self.volume = spec.volume
        self.muted = spec.muted
        setWaker(spec.waker)
    }

    @discardableResult
    fileprivate func stepLocked(_ event: AudioMachineEvent) -> UInt64? {
        let effects = AudioMachine.effects(phase: &phase, sampleRate: spec.sampleRate, event: event)
        var notify: UInt64?
        for effect in effects {
            switch effect {
            case .wakeWorker:
                condition.broadcast()
            case .clearBuffer:
                buffer.clear()
            case .rewindTail(let frames):
                if !spec.isPullMode { _ = buffer.rewindTail(unheardFrames: frames) }
            case .emit(let event):
                if events.count >= Self.maxEvents { events.removeFirst() }
                events.append(event)
                eventGeneration = max(1, eventGeneration &+ 1)
                notify = eventGeneration
            }
        }
        return notify
    }

    fileprivate func dispatch(_ event: AudioMachineEvent, sequence: UInt64? = nil) {
        let wake = condition.withLock { () -> UInt64? in
            guard sequence == nil || sequence == flushSeq else { return nil }
            let notify = stepLocked(event)
            if spec.isPullMode {
                switch event {
                case .pauseFlushed: render.rollback(to: phase.heardFloor)
                case .deviceUnderrun: render.markUnderrun()
                default: break
                }
            }
            return notify
        }
        tell(wake)
    }

    func rebound(_ newSpec: ValidatedAudioSpec, backend: AudioBackend) {
        let now = clock()
        let wake = condition.withLock {
            let changed = newSpec.sampleRate != spec.sampleRate || newSpec.channels != spec.channels
            let notify = stepLocked(.deviceRebound(now: now, sampleRate: newSpec.sampleRate,
                                                  channels: newSpec.channels, formatChanged: changed))
            if changed {
                buffer = AudioPcmBuffer(format: newSpec.format, frameBytes: newSpec.frameBytes,
                                        capacityFrames: newSpec.capacityFrames, sampleRate: newSpec.sampleRate)
            }
            if spec.isPullMode { render.rollback(to: phase.heardFloor) }
            spec = newSpec
            backendStorage = backend
            return notify
        }
        tell(wake)
    }

    var backend: AudioBackend { condition.withLock { backendStorage } }
    var sampleRate: UInt32 { condition.withLock { spec.sampleRate } }
    var channels: UInt16 { condition.withLock { spec.channels } }
    var capacityFrames: Int { condition.withLock { spec.capacityFrames } }
    var freeFrames: Int { condition.withLock { spec.isPullMode ? 0 : buffer.freeFrames } }
    var freeBytes: Int { condition.withLock { spec.isPullMode ? 0 : buffer.freeBytes } }

    func pushPCM(_ bytes: UnsafeBufferPointer<UInt8>, reportBytes: Bool) -> Result<Int, AudioPushError> {
        condition.withLock {
            guard !spec.isPullMode else { return .failure(.pullMode) }
            guard bytes.count.isMultiple(of: spec.frameBytes) else { return .failure(.unaligned) }
            guard !phase.isLost else { return .failure(.deviceLost) }
            guard !phase.rejectsPushDraining else { return .failure(.draining) }
            let pushed = buffer.pushBytes(bytes)
            guard case .success(let frames) = pushed, frames > 0 else { return pushed }
            stepLocked(.pushed)
            // Format negotiation can change the frame size on device replacement.
            // Convert the count while the same spec is still locked.
            return .success(reportBytes ? frames * spec.frameBytes : frames)
        }
    }

    func play() { dispatch(.play(now: clock())) }
    func pause() { dispatch(.pause(now: clock())) }

    func flush() {
        let now = clock()
        let wake = condition.withLock {
            flushSeq &+= 1
            render = AudioRenderState()
            return stepLocked(.flush(now: now))
        }
        tell(wake)
    }

    func finish() {
        let now = clock()
        let wake = condition.withLock {
            stepLocked(.finish(now: now, hasBuffered: !spec.isPullMode && !buffer.isEmpty))
        }
        tell(wake)
    }

    func setVolume(_ value: Float) { condition.withLock { volume = AudioPcmBuffer.sanitizeVolume(value) } }
    var currentVolume: Float { condition.withLock { volume } }
    func setMuted(_ value: Bool) { condition.withLock { muted = value } }
    var isMuted: Bool { condition.withLock { muted } }
    var currentState: AudioOutputState { condition.withLock { phase.publicState } }
    var isPlaying: Bool { condition.withLock { phase.isPlaying } }

    func currentPosition() -> AudioPosition {
        let now = clock()
        return condition.withLock {
            stepLocked(.observe(now: now))
            return phase.position(at: now, sampleRate: spec.sampleRate, queuedFrames: buffer.queuedFrames)
        }
    }

    var currentWaker: Waker? { condition.withLock { activeWaker } }

    fileprivate func tell(_ generation: UInt64?) {
        if let generation { waker.tell(generation) }
    }

    func setWaker(_ newWaker: Waker?) {
        let callback = newWaker.map { w in { @Sendable in w.wake() } }
        let (old, pending) = condition.withLock {
            activeWaker = newWaker
            return (waker.replace(with: callback), events.isEmpty ? nil : eventGeneration)
        }
        // Replacing a callback can itself reenter this handle. The generation also deduplicates
        // an event that the worker queued but has not yet signalled when we install the new waker.
        withExtendedLifetime(old) {}
        tell(pending)
    }

    func takeEvents() -> [AudioEvent] {
        condition.withLock {
            guard !events.isEmpty else { return [] }
            let out = events
            events.removeAll(keepingCapacity: true)
            return out
        }
    }

    /// No join. A pending write can block on the OS and the last handle may drop on this worker.
    func requestShutdown() {
        condition.withLock {
            stopping = true
            condition.broadcast()
        }
    }
}

private extension AudioOutputSpec {
    func negotiated(for device: any AudioSinkDevice) throws -> ValidatedAudioSpec {
        guard negotiatesFormat, let candidate = device.deviceFormat else { return try validate() }
        var copy = self
        if (AUDIO_MIN_SAMPLE_RATE...AUDIO_MAX_SAMPLE_RATE).contains(candidate.sampleRate) {
            copy.sampleRate = candidate.sampleRate
        }
        if (AUDIO_MIN_CHANNELS...AUDIO_MAX_CHANNELS).contains(candidate.channels) {
            copy.channels = candidate.channels
        }
        return try copy.validate()
    }
}

/// Owned by exactly one worker thread. On WASI the synchronous silent driver is reentrancy-guarded
/// and advances only while the application is interacting with the output.
private final class AudioOutputDriver {
    private enum Work {
        case exit
        case pending(PendingAudioDevice, UInt64)
        case write(Int, UInt64)
        case pull(AudioRenderCallback, UInt64)
        case poll(draining: Bool, UInt64)
    }

    private let shared: AudioOutputShared
    private var device: (any AudioSinkDevice)?
    private let reopen: AudioDeviceOpener?
    private var spec: ValidatedAudioSpec
    private var scratch: [UInt8]
    private var samples: [Float]

    init(shared: AudioOutputShared, spec: ValidatedAudioSpec, device: any AudioSinkDevice, reopen: AudioDeviceOpener?) {
        self.shared = shared
        self.spec = spec
        self.device = device
        self.reopen = reopen
        self.scratch = [UInt8](repeating: 0, count: spec.quantumFrames * spec.frameBytes)
        self.samples = [Float](repeating: 0, count: spec.isPullMode ? spec.quantumFrames * Int(spec.channels) : 0)
    }

    private func nextWork() -> Work {
        shared.condition.withLock {
            while !shared.stopping && !shared.phase.isLost {
                let sequence = shared.flushSeq
                if let pending = shared.phase.pendingDevice { return .pending(pending, sequence) }
                if shared.phase.isPlaying {
                    if case .playing = shared.phase, let render = spec.renderCallback {
                        return .pull(render, sequence)
                    }
                    if !shared.buffer.isEmpty {
                        let frames = shared.buffer.peekScaled(maxFrames: spec.quantumFrames,
                            gain: shared.muted ? 0 : shared.volume, scratch: &scratch)
                        if frames > 0 { return .write(frames, sequence) }
                    }
                    switch shared.phase {
                    case .draining: return .poll(draining: true, sequence)
                    case .playing(_, _, _, _, _, _, true, false, _): return .poll(draining: false, sequence)
                    default: break
                    }
                }
                #if os(WASI)
                return .exit
                #else
                shared.condition.wait()
                #endif
            }
            return .exit
        }
    }

    func run() {
        #if os(WASI)
        var remaining = 64
        #endif
        while device != nil {
            let work = nextWork()
            do {
                let delay: Double
                switch work {
                case .exit: return
                case .pending(let pending, let sequence):
                    try handlePending(pending, sequence)
                    delay = 0
                case .write(let frames, let sequence):
                    delay = try submit(frames, sequence)
                case .pull(let callback, let sequence):
                    delay = try pull(callback, sequence)
                case .poll(let draining, let sequence):
                    delay = try poll(draining: draining, sequence)
                }
                #if os(WASI)
                remaining -= 1
                if delay > 0 || remaining == 0 { return }
                #else
                if delay > 0 {
                    shared.condition.withLock {
                        if !shared.stopping && shared.phase.pendingDevice == nil {
                            _ = shared.condition.wait(until: Date().addingTimeInterval(max(delay, 0.001)))
                        }
                    }
                }
                #endif
            } catch AudioSinkError.rebind(let reason) {
                guard rebind(reason) else { return }
            } catch AudioSinkError.lost(let reason) {
                shared.dispatch(.deviceLost(reason: reason, now: shared.clock()))
                return
            } catch {
                shared.dispatch(.deviceLost(reason: String(describing: error), now: shared.clock()))
                return
            }
        }
    }

    private func rebind(_ reason: String) -> Bool {
        device = nil
        guard let reopen, !shared.condition.withLock({ shared.stopping }) else {
            shared.dispatch(.deviceLost(reason: reason, now: shared.clock()))
            return false
        }
        do {
            let replacement = try reopen(spec)
            var request = shared.requested
            request.sampleRate = spec.sampleRate
            request.channels = spec.channels
            let newSpec = try request.negotiated(for: replacement)
            if spec.channels != newSpec.channels || spec.sampleRate != newSpec.sampleRate {
                scratch = [UInt8](repeating: 0, count: newSpec.quantumFrames * newSpec.frameBytes)
                samples = [Float](repeating: 0, count: newSpec.isPullMode ? newSpec.quantumFrames * Int(newSpec.channels) : 0)
            }
            device = replacement
            spec = newSpec
            shared.rebound(newSpec, backend: replacement.backend)
            return true
        } catch {
            shared.dispatch(.deviceLost(reason: "\(reason), rebind failed (\(error))", now: shared.clock()))
            return false
        }
    }

    private func handlePending(_ pending: PendingAudioDevice, _ sequence: UInt64) throws {
        guard let device else { return }
        var latency: UInt64 = 0
        if case .pauseRewind = pending {
            do { latency = try device.latencyFrames().get() }
            catch AudioSinkError.underrun {}
        }
        do { try device.flush().get() }
        catch AudioSinkError.underrun {}
        switch pending {
        case .flushOnly: shared.dispatch(.deviceFlushed, sequence: sequence)
        case .pauseRewind: shared.dispatch(.pauseFlushed(latency: latency), sequence: sequence)
        }
    }

    private func poll(draining: Bool, _ sequence: UInt64) throws -> Double {
        guard let device else { return 0 }
        do {
            let latency = try device.latencyFrames().get()
            let event: AudioMachineEvent = draining ? .drainPoll(latency: latency, now: shared.clock())
                                                     : .dryPoll(latency: latency, now: shared.clock())
            shared.dispatch(event, sequence: sequence)
            return latency > 0 ? 0.005 : 0
        } catch AudioSinkError.underrun {
            shared.dispatch(.deviceUnderrun(now: shared.clock()), sequence: sequence)
            return 0
        }
    }

    private func pull(_ callback: AudioRenderCallback, _ sequence: UInt64) throws -> Double {
        guard let device else { return 0 }
        let frames: Int
        do { frames = min(try device.availableFrames().get() ?? spec.quantumFrames, spec.quantumFrames) }
        catch AudioSinkError.underrun {
            shared.dispatch(.deviceUnderrun(now: shared.clock()), sequence: sequence)
            return 0.001
        }
        guard frames > 0 else { return max(0.001, device.paceSeconds) }
        let now = shared.clock()
        let params: (AudioRenderInfo, Float, Bool)? = shared.condition.withLock {
            guard !shared.stopping, shared.flushSeq == sequence,
                  case .playing(_, _, _, _, _, _, let started, _, nil) = shared.phase else { return nil }
            let latency = shared.phase.latencyAt(now, sampleRate: spec.sampleRate)
            return (shared.render.info(spec: spec, latencyFrames: latency), shared.muted ? 0 : shared.volume, started)
        }
        guard let (info, gain, started) = params else { return 0 }
        let count = frames * Int(spec.channels)
        let rendered = samples.withUnsafeMutableBufferPointer { all -> Int in
            let out = UnsafeMutableBufferPointer(rebasing: all.prefix(count))
            out.update(repeating: 0)
            return min(frames, max(0, callback(out, info)))
        }
        let current = shared.condition.withLock {
            guard !shared.stopping, shared.flushSeq == sequence,
                  case .playing(_, _, _, _, _, _, _, _, nil) = shared.phase else { return false }
            if rendered == 0 { shared.render.commit(0) }
            return true
        }
        // The callback can itself seek, stop, or pause. Discard obsolete scratch in that case.
        guard current else { return 0 }
        if rendered == 0 {
            if started { _ = try poll(draining: false, sequence) }
            return min(0.010, max(0.002, Double(spec.quantumFrames) / Double(spec.sampleRate)))
        }
        AudioRender.encode(spec.format, samples: samples.prefix(rendered * Int(spec.channels)), gain: gain, into: &scratch)
        return try submit(rendered, sequence)
    }

    private func submit(_ frames: Int, _ sequence: UInt64) throws -> Double {
        guard let device else { return 0 }
        let accepted: Int
        do {
            let result = try scratch.withUnsafeBufferPointer {
                try device.write(UnsafeBufferPointer(rebasing: $0.prefix(frames * spec.frameBytes))).get()
            }
            accepted = min(max(0, result), frames)
        } catch AudioSinkError.underrun {
            shared.dispatch(.deviceUnderrun(now: shared.clock()), sequence: sequence)
            return 0.001
        }

        let latency = device.latencyFrames()
        let now = shared.clock()
        let notify = shared.condition.withLock { () -> UInt64? in
            guard shared.flushSeq == sequence else { return nil }
            if accepted > 0 {
                if !spec.isPullMode { shared.buffer.commitRead(frames: accepted) }
                shared.phase.noteInFlightWrite(UInt64(accepted))
            }
            if spec.isPullMode, case .playing(_, _, _, _, _, _, _, _, nil) = shared.phase {
                shared.render.commit(accepted)
            }
            let delay: UInt64
            switch latency {
            case .success(let frames): delay = frames
            case .failure(.underrun):
                if spec.isPullMode { shared.render.markUnderrun() }
                return shared.stepLocked(.deviceUnderrun(now: now))
            case .failure(.lost): return nil
            case .failure(.rebind):
                // The device accepted PCM but failed before reporting its clock. Treat the new
                // frames as unheard so the reopen path can rewind them without dropping audio.
                let previous = shared.phase.latencyAt(now, sampleRate: spec.sampleRate)
                delay = previous + min(UInt64.max - previous, UInt64(accepted))
            }
            return shared.stepLocked(.wrote(frames: UInt64(accepted), latency: delay, now: now))
        }
        shared.tell(notify)
        if case .failure(let error) = latency, error != .underrun { throw error }
        return accepted == 0 ? max(0.001, device.paceSeconds) : device.paceSeconds
    }
}

/// Keeps platform initialization, all writes, rebinding and final release on one thread. Opening
/// blocks only until initialization succeeds or fails, never until the caller asks for playback.
internal final class AudioOutputEngine: @unchecked Sendable {
    let shared: AudioOutputShared
    #if os(WASI)
    private let inline: AudioOutputDriver
    private var pumping = false
    #endif

    private init(shared: AudioOutputShared, driver: AudioOutputDriver) {
        self.shared = shared
        #if os(WASI)
        self.inline = driver
        #endif
    }

    #if !os(WASI)
    private final class Startup: @unchecked Sendable {
        let condition = NSCondition()
        var result: Result<AudioOutputEngine, Error>?
        func signal(_ result: Result<AudioOutputEngine, Error>) {
            condition.withLock {
                self.result = result
                condition.signal()
            }
        }
    }
    #endif

    static func start(_ request: AudioOutputSpec, clock: @escaping AudioClock, open: @escaping AudioDeviceOpener,
                      reopen: AudioDeviceOpener?) throws -> AudioOutputEngine {
        let requested = try request.validate()
        @Sendable func initialize() throws -> (AudioOutputEngine, AudioOutputDriver) {
            let device = try open(requested)
            let actual = try request.negotiated(for: device)
            let shared = AudioOutputShared(requested: request, spec: actual, backend: device.backend, clock: clock)
            let driver = AudioOutputDriver(shared: shared, spec: actual, device: device, reopen: reopen)
            return (AudioOutputEngine(shared: shared, driver: driver), driver)
        }
        #if os(WASI)
        return try initialize().0
        #else
        let startup = Startup()
        let worker = Thread {
            let driver: AudioOutputDriver
            do {
                let (engine, state) = try initialize()
                startup.signal(.success(engine))
                driver = state
            } catch {
                startup.signal(.failure(error))
                return
            }
            driver.run()
        }
        worker.name = "rune-audio-output"
        worker.start()
        return try startup.condition.withLock {
            while startup.result == nil { startup.condition.wait() }
            defer { startup.result = nil }
            return try startup.result!.get()
        }
        #endif
    }

    func syncInline() {
        #if os(WASI)
        guard !pumping else { return }
        pumping = true
        defer { pumping = false }
        inline.run()
        #endif
    }

    deinit { shared.requestShutdown() }
}

extension AudioOutput {
    public static func open(_ spec: AudioOutputSpec) throws -> AudioOutput {
        if isHeadlessAudio() { return try openSilent(spec) }
        let open: AudioDeviceOpener = { try AudioPlatformBackend.open(spec: $0).get() }
        return try makeOutput(spec, clock: defaultAudioMonotonicNow, open: open, reopen: open)
    }

    public static func openSilent(
        _ spec: AudioOutputSpec,
        clock: @escaping AudioClock = defaultAudioMonotonicNow
    ) throws -> AudioOutput {
        try makeOutput(spec, clock: clock, open: { SilentAudioDevice(spec: $0, clock: clock) }, reopen: nil)
    }

    internal static func fromDevice(
        _ spec: AudioOutputSpec,
        device: any AudioSinkDevice,
        clock: @escaping AudioClock = defaultAudioMonotonicNow,
        reopen: AudioDeviceOpener? = nil
    ) throws -> AudioOutput {
        try makeOutput(spec, clock: clock, open: { _ in device }, reopen: reopen)
    }

    private static func makeOutput(_ spec: AudioOutputSpec, clock: @escaping AudioClock,
                                   open: @escaping AudioDeviceOpener, reopen: AudioDeviceOpener?) throws -> AudioOutput {
        // Reopen state and the startup thread must not retain a replaced callback.
        let request = spec.waker(nil)
        let engine = try AudioOutputEngine.start(request, clock: clock, open: open, reopen: reopen)
        let output = AudioOutput(spec: request)
        output.lock.withLock { output.backendStorage = engine }
        engine.shared.setWaker(spec.waker)
        return output
    }

    internal var engine: AudioOutputEngine? {
        let current = lock.withLock { backendStorage }
        current?.syncInline()
        return current
    }

    public var format: SampleFormat { requestedSpec.format }
    public var sampleRate: UInt32 { engine?.shared.sampleRate ?? requestedSpec.sampleRate }
    public var channels: UInt16 { engine?.shared.channels ?? requestedSpec.channels }
    public var isPullMode: Bool { requestedSpec.renderCallback != nil }
    public var backend: AudioBackend { engine?.shared.backend ?? .silent }

    /// Total app ring-buffer capacity in interleaved frames.
    public var capacityFrames: Int { engine?.shared.capacityFrames ?? 0 }
    /// Currently free interleaved frames available for pushing.
    public var freeFrames: Int { engine?.shared.freeFrames ?? 0 }
    /// Currently free bytes available for pushing.
    public var freeBytes: Int { engine?.shared.freeBytes ?? 0 }

    public func hasCapacity(_ frames: Int) -> Bool {
        frames >= 0 && freeFrames >= frames
    }

    /// Pushes raw little-endian interleaved PCM bytes. Returns the number of bytes
    /// accepted, always a whole number of frames in the negotiated format.
    @discardableResult
    public func pushBytes(_ bytes: [UInt8]) -> Result<Int, AudioPushError> {
        guard let shared = engine?.shared else { return .failure(.deviceLost) }
        return bytes.withUnsafeBufferPointer { shared.pushPCM($0, reportBytes: true) }
    }

    /// Pushes interleaved signed 16-bit samples and returns the number of accepted frames.
    @discardableResult
    public func pushI16(_ samples: [Int16]) -> Result<Int, AudioPushError> {
        guard !isPullMode else { return .failure(.pullMode) }
        guard requestedSpec.format == .i16 else { return .failure(.formatMismatch) }
        guard let shared = engine?.shared else { return .failure(.deviceLost) }
        return samples.withUnsafeBytes { raw in
            let buf = raw.bindMemory(to: UInt8.self)
            return shared.pushPCM(buf, reportBytes: false)
        }
    }

    /// Pushes interleaved 32-bit floating-point samples and returns the number of accepted frames.
    @discardableResult
    public func pushF32(_ samples: [Float]) -> Result<Int, AudioPushError> {
        guard !isPullMode else { return .failure(.pullMode) }
        guard requestedSpec.format == .f32 else { return .failure(.formatMismatch) }
        guard let shared = engine?.shared else { return .failure(.deviceLost) }
        return samples.withUnsafeBytes { raw in
            let buf = raw.bindMemory(to: UInt8.self)
            return shared.pushPCM(buf, reportBytes: false)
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
        guard value.isFinite else { return }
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
        return AudioPosition(sampleRate: requestedSpec.sampleRate)
    }

    /// Cumulative frames successfully written to the device.
    public var acceptedFrames: UInt64 { currentPosition().acceptedFrames }

    public var heardFrames: UInt64 {
        currentPosition().heardFrames
    }

    /// Monotonic playback time at the speaker, truncated to whole nanoseconds.
    public var heardDuration: Duration { currentPosition().duration }

    /// Monotonic duration of audio already heard at the speaker in seconds.
    public var heardDurationSeconds: Double {
        currentPosition().heardSeconds
    }

    /// Installs or clears the event waker. A new waker fires once immediately for unread events.
    public func setWaker(_ waker: Waker?) {
        engine?.shared.setWaker(waker)
    }

    /// Drains all pending `AudioEvent`s accumulated since the last call.
    public func takeEvents() -> [AudioEvent] {
        engine?.shared.takeEvents() ?? []
    }
}

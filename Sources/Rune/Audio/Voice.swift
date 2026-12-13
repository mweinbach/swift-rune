import CRuneVoice
import Foundation

public enum VoiceError: Error, Sendable, Equatable, CustomStringConvertible {
    case invalidSpec(String)
    case permissionDenied(String)
    case unsupported
    case openFailed(String)

    public var description: String {
        switch self {
        case .invalidSpec(let reason): "invalid voice spec: \(reason)"
        case .permissionDenied(let reason): "voice microphone permission denied: \(reason)"
        case .unsupported: "echo-cancelled two-way voice audio isn't supported on this platform yet"
        case .openFailed(let reason): "couldn't open voice session: \(reason)"
        }
    }
}

public enum VoicePushError: Error, Sendable, Equatable, CustomStringConvertible {
    case full, unaligned, closed

    public var description: String {
        switch self {
        case .full: "voice speaker buffer is full"
        case .unaligned: "PCM slice length is not aligned to whole frames"
        case .closed: "voice session is closed"
        }
    }
}

public enum VoiceState: Sendable, Equatable {
    case stopped, starting, running, rebuilding, interrupted
    case failed(String)
}

public enum VoiceEvent: Sendable, Equatable {
    case started, stopped, deviceChanged, interrupted
    case interruptionEnded(resumed: Bool)
    case mediaServerReset
    case failed(String)
}

/// Interleaved, float PCM shared by both directions of a voice call. Buffer durations are in seconds.
public struct VoiceSpec: Sendable {
    public var sampleRate: UInt32
    public var channels: UInt16
    public var echoCancellation: Bool
    public var muted: Bool
    public var micBufferSeconds: Double
    public var speakerBufferSeconds: Double
    public var waker: Waker?

    public init(
        sampleRate: UInt32 = 48_000, channels: UInt16 = 1, echoCancellation: Bool = true,
        muted: Bool = false, micBufferSeconds: Double = 0.5, speakerBufferSeconds: Double = 2,
        waker: Waker? = nil
    ) {
        self.sampleRate = sampleRate
        self.channels = channels
        self.echoCancellation = echoCancellation
        self.muted = muted
        self.micBufferSeconds = micBufferSeconds
        self.speakerBufferSeconds = speakerBufferSeconds
        self.waker = waker
    }

    public static func new(sampleRate: UInt32, channels: UInt16) -> Self {
        .init(sampleRate: sampleRate, channels: channels)
    }

    public func sampleRate(_ rate: UInt32) -> Self { var spec = self; spec.sampleRate = rate; return spec }
    public func channels(_ count: UInt16) -> Self { var spec = self; spec.channels = count; return spec }
    public func echoCancellation(_ enabled: Bool) -> Self { var spec = self; spec.echoCancellation = enabled; return spec }
    public func muted(_ muted: Bool) -> Self { var spec = self; spec.muted = muted; return spec }
    public func micBuffer(_ duration: Duration) -> Self { micBuffer(MediaDuration.requestedSeconds(duration)) }
    public func micBuffer(_ seconds: Double) -> Self { var spec = self; spec.micBufferSeconds = seconds; return spec }
    public func speakerBuffer(_ duration: Duration) -> Self { speakerBuffer(MediaDuration.requestedSeconds(duration)) }
    public func speakerBuffer(_ seconds: Double) -> Self { var spec = self; spec.speakerBufferSeconds = seconds; return spec }
    public func waker(_ waker: Waker?) -> Self { var spec = self; spec.waker = waker; return spec }

    internal func validate() throws(VoiceError) {
        guard (8_000...192_000).contains(sampleRate) else {
            throw .invalidSpec("sample rate \(sampleRate) Hz is outside 8000..=192000 Hz")
        }
        guard (1...2).contains(channels) else {
            throw .invalidSpec("channel count \(channels) is outside 1..=2")
        }
        guard !micBufferSeconds.isNaN, !speakerBufferSeconds.isNaN else {
            throw .invalidSpec("buffer duration is NaN")
        }
    }
}

/// Callback storage has independent ownership from the control worker. Readers can still
/// consume the last captured frames after the call closes.
internal final class VoiceStreams: @unchecked Sendable {
    let raw: OpaquePointer
    let sampleRate: UInt32
    let channels: UInt16

    init(_ spec: VoiceSpec) throws(VoiceError) {
        try spec.validate()
        func frames(_ seconds: Double, maxSamples: Int) -> Int {
            let duration = min(max(0.05, seconds), 10)
            // Quantize to nanoseconds before ceiling the frame count, as in Duration.
            let ns = UInt64((duration * 1_000_000_000).rounded())
            let count = (ns * UInt64(spec.sampleRate) + 999_999_999) / 1_000_000_000
            return min(Int(count), maxSamples / Int(spec.channels))
        }
        let mic = frames(spec.micBufferSeconds, maxSamples: 1_048_576)
        let speaker = frames(spec.speakerBufferSeconds, maxSamples: 4_194_304)
        guard let opened = rune_voice_streams_new(mic, speaker, spec.channels, spec.muted ? 1 : 0,
                                                  spec.echoCancellation ? 1 : 0) else {
            throw .openFailed("Unable to allocate voice stream buffers")
        }
        raw = opened
        sampleRate = spec.sampleRate
        channels = spec.channels
    }

    deinit { rune_voice_streams_dispose(raw) }

    var muted: Bool {
        get { rune_voice_muted(raw) != 0 }
        set { rune_voice_set_muted(raw, newValue ? 1 : 0) }
    }
    var echoCancellation: Bool {
        get { rune_voice_echo(raw) != 0 }
        set { rune_voice_set_echo(raw, newValue ? 1 : 0) }
    }
    var isClosed: Bool { rune_voice_closed(raw) != 0 }
    func close() { rune_voice_close(raw) }
}

/// Duplex voice with hardware echo cancellation on macOS and iOS. Opening returns a stopped
/// session plus independently transferable mic and speaker endpoints. Keep the session alive
/// until both directions have finished.
public final class Voice: Sendable {
    private let worker: VoiceWorker

    private init(_ worker: VoiceWorker) { self.worker = worker }

    public static func open(_ spec: VoiceSpec = .init()) throws(VoiceError) -> (Voice, VoiceMic, VoiceSpeaker) {
        try spec.validate()
        #if os(macOS) || (os(iOS) && !targetEnvironment(macCatalyst))
        try AppleVoiceDevice.preflight()
        return try make(spec, settleDelay: 0.2) { AppleVoiceDevice(streams: $0, signal: $1) }
        #else
        throw .unsupported
        #endif
    }

    public static func openFake(
        _ spec: VoiceSpec = .init(), fake: FakeVoice
    ) throws(VoiceError) -> (Voice, VoiceMic, VoiceSpeaker) {
        try make(spec, settleDelay: fake.settleDelay) { fake.connect(streams: $0, signal: $1) }
    }

    private static func make(
        _ spec: VoiceSpec, settleDelay: Double,
        device: (VoiceStreams, @escaping VoiceSignal) -> any VoiceDevice
    ) throws(VoiceError) -> (Voice, VoiceMic, VoiceSpeaker) {
        let streams = try VoiceStreams(spec)
        let worker = VoiceWorker(streams: streams, settleDelay: settleDelay, waker: spec.waker)
        let hardware = device(streams) { [weak worker] event in worker?.send(event) }
        worker.launch(hardware)
        return (Voice(worker), VoiceMic(streams), VoiceSpeaker(streams))
    }

    deinit { worker.shutdown() }

    public var sampleRate: UInt32 { worker.streams.sampleRate }
    public var channels: UInt16 { worker.streams.channels }
    public var muted: Bool { worker.streams.muted }
    public var echoCancellation: Bool { worker.streams.echoCancellation }
    public var state: VoiceState { worker.state }

    public func start() { worker.send(.start) }
    public func stop() { worker.send(.stop) }
    public func setMuted(_ muted: Bool) {
        worker.streams.muted = muted
        worker.send(.syncMute)
    }
    public func setEchoCancellation(_ enabled: Bool) {
        worker.streams.echoCancellation = enabled
        worker.send(.syncEcho)
    }
    public func takeEvents() -> [VoiceEvent] { worker.takeEvents() }
    public func setWaker(_ waker: Waker?) { worker.setWaker(waker) }
}

/// Capture favors fresh audio. An overrun drops whole frames and increments droppedFrames.
public final class VoiceMic: Sendable {
    private let streams: VoiceStreams
    private let reader = NSLock()

    fileprivate init(_ streams: VoiceStreams) { self.streams = streams }

    public var sampleRate: UInt32 { streams.sampleRate }
    public var channels: UInt16 { streams.channels }
    public var capacityFrames: Int { rune_voice_capacity(streams.raw, 0) }
    public var availableFrames: Int { rune_voice_queued(streams.raw, 0) }
    public var droppedFrames: UInt64 { rune_voice_dropped(streams.raw) }
    public var isClosed: Bool { streams.isClosed }

    @discardableResult
    public func read(_ destination: UnsafeMutableBufferPointer<Float>) -> Int {
        reader.withLock { rune_voice_read(streams.raw, destination.baseAddress, destination.count) }
    }

    @discardableResult
    public func read(_ destination: inout [Float]) -> Int { destination.withUnsafeMutableBufferPointer { read($0) } }

    @discardableResult
    public func clear() -> Int { reader.withLock { rune_voice_clear_mic(streams.raw) } }
}

/// Speaker writes may accept a partial prefix. The playback clock excludes silence inserted
/// by a device when the caller has no queued audio.
public final class VoiceSpeaker: Sendable {
    private let streams: VoiceStreams
    private let writer = NSLock()

    fileprivate init(_ streams: VoiceStreams) { self.streams = streams }

    public var sampleRate: UInt32 { streams.sampleRate }
    public var channels: UInt16 { streams.channels }
    public var capacityFrames: Int { rune_voice_capacity(streams.raw, 1) }
    public var queuedFrames: Int { rune_voice_queued(streams.raw, 1) }
    public var freeFrames: Int { rune_voice_free_frames(streams.raw) }
    public var playedFrames: UInt64 { rune_voice_played(streams.raw) }
    public var isClosed: Bool { streams.isClosed }

    public func push(_ samples: UnsafeBufferPointer<Float>) -> Result<Int, VoicePushError> {
        writer.withLock {
            guard !isClosed else { return .failure(.closed) }
            guard samples.count.isMultiple(of: Int(channels)) else { return .failure(.unaligned) }
            if samples.isEmpty { return .success(0) }
            let accepted = rune_voice_push(streams.raw, samples.baseAddress, samples.count)
            return accepted > 0 ? .success(accepted) : .failure(.full)
        }
    }

    public func push(_ samples: [Float]) -> Result<Int, VoicePushError> { samples.withUnsafeBufferPointer(push) }
    public func clear() { writer.withLock { rune_voice_clear_speaker(streams.raw) } }
}

import Foundation

// Audio input device enumeration and live PCM microphone capture
// (`rune_media::audio::input`, upstream 54288d903).
//
// Provides:
// - `listAudioInputDevices()` and `AudioInputDevice` for discovering system microphones.
// - `AudioInputStream` and `AudioInputConfig` for receiving live interleaved `Float` PCM samples
//   via a bounded drop-oldest ring buffer (`AudioInputStream.tryReadSamples`), an optional
//   real-time callback (`AudioInputConfig.onSamples`), and peak/RMS level meters.
// - `AudioInputStream.openSilent` and `AudioInputStream.openSynthetic` for deterministic headless
//   and CI testing without microphone hardware.

/// Default capture sample rate (48 kHz, `rune_media::audio::input::DEFAULT_INPUT_SAMPLE_RATE`).
public let AUDIO_INPUT_DEFAULT_SAMPLE_RATE: UInt32 = 48_000
/// Default capture channel count (mono, `rune_media::audio::input::DEFAULT_INPUT_CHANNELS`).
public let AUDIO_INPUT_DEFAULT_CHANNELS: UInt16 = 1

/// Callback invoked whenever a chunk of live interleaved `Float` PCM samples arrives on an
/// `AudioInputStream` (`rune_media::AudioInputCallback`).
public typealias AudioInputCallback = @Sendable ([Float]) -> Void

/// Description of an available audio input (microphone) device (`rune_media::AudioInputDevice`).
///
/// ```swift
/// let dev = AudioInputDevice("mic-1", "USB Microphone", isDefault: true, channels: 1, sampleRate: 48_000)
/// assert(dev.id == "mic-1")
/// ```
public struct AudioInputDevice: Sendable, Equatable, Hashable, CustomStringConvertible {
    /// Stable platform device identifier suitable for `AudioInputConfig.deviceId(_:)` and
    /// `Recorder.deviceId(_:)`.
    public var id: String
    /// Human-readable display name shown in device pickers.
    public var name: String
    /// Whether this device is currently the system default input.
    public var isDefault: Bool
    /// Preferred or native input channel count (`1...8`).
    public var channels: UInt16
    /// Preferred or native sample rate in Hz (`8_000...192_000`).
    public var sampleRate: UInt32

    /// Constructs a normalized descriptor (`AudioInputDevice::new`): strips NULs and trims
    /// whitespace, falls back to `id` for an empty name, and clamps channels/sample rate
    /// (zero selects the defaults).
    public init(_ id: String, _ name: String, isDefault: Bool, channels: UInt16, sampleRate: UInt32) {
        let cleanedID = audioInputCleanDeviceString(id)
        let cleanedName = audioInputCleanDeviceString(name)
        self.id = cleanedID
        self.name = cleanedName.isEmpty ? cleanedID : cleanedName
        self.isDefault = isDefault
        self.channels = audioInputNormalizeChannels(channels)
        self.sampleRate = audioInputNormalizeSampleRate(sampleRate)
    }

    /// Raw, unnormalized descriptor as reported by a platform backend (Rust struct literal).
    internal init(rawID id: String, name: String, isDefault: Bool, channels: UInt16, sampleRate: UInt32) {
        self.id = id
        self.name = name
        self.isDefault = isDefault
        self.channels = channels
        self.sampleRate = sampleRate
    }

    public var description: String {
        "AudioInputDevice(id: \(id), name: \(name), isDefault: \(isDefault), channels: \(channels), sampleRate: \(sampleRate))"
    }
}

/// Lists active audio input (microphone) devices reported by the operating system
/// (`rune_media::list_audio_input_devices`).
///
/// Returns an empty list on unsupported platforms or headless hosts with no active audio capture
/// hardware. Devices are normalized and sorted with the default input first. Never prompts for
/// microphone permission.
public func listAudioInputDevices() -> [AudioInputDevice] {
    audioInputNormalizeDevices(AudioInputPlatform.listDevices())
}

/// Normalizes, deduplicates, and deterministically sorts raw platform device descriptors
/// (`normalize_input_devices`).
internal func audioInputNormalizeDevices(_ raw: [AudioInputDevice]) -> [AudioInputDevice] {
    var byID: [String: Int] = [:]
    var out: [AudioInputDevice] = []
    out.reserveCapacity(raw.count)

    for item in raw {
        let normalized = AudioInputDevice(
            item.id, item.name, isDefault: item.isDefault, channels: item.channels, sampleRate: item.sampleRate
        )
        if normalized.id.isEmpty { continue }
        if let idx = byID[normalized.id] {
            if normalized.isDefault { out[idx].isDefault = true }
            if out[idx].name == out[idx].id && normalized.name != normalized.id {
                out[idx].name = normalized.name
            }
        } else {
            byID[normalized.id] = out.count
            out.append(normalized)
        }
    }

    // Ensure at most one device is marked as default.
    var seenDefault = false
    for i in out.indices where out[i].isDefault {
        if seenDefault {
            out[i].isDefault = false
        } else {
            seenDefault = true
        }
    }

    out.sort { a, b in
        if a.isDefault != b.isDefault { return a.isDefault }
        let an = audioInputAsciiLowercased(a.name)
        let bn = audioInputAsciiLowercased(b.name)
        if an != bn { return an.lexicographicallyPrecedes(bn) }
        return Array(a.id.utf8).lexicographicallyPrecedes(Array(b.id.utf8))
    }
    return out
}

private func audioInputAsciiLowercased(_ s: String) -> [UInt8] {
    s.utf8.map { ($0 >= 0x41 && $0 <= 0x5A) ? $0 + 0x20 : $0 }
}

internal func audioInputCleanDeviceString(_ raw: String) -> String {
    if !raw.utf8.contains(0) { return raw.trimmingCharacters(in: .whitespacesAndNewlines) }
    return String(raw.unicodeScalars.filter { $0 != "\0" }).trimmingCharacters(in: .whitespacesAndNewlines)
}

private func audioInputNormalizeChannels(_ channels: UInt16) -> UInt16 {
    channels == 0 ? AUDIO_INPUT_DEFAULT_CHANNELS : min(max(channels, AUDIO_MIN_CHANNELS), AUDIO_MAX_CHANNELS)
}

private func audioInputNormalizeSampleRate(_ sampleRate: UInt32) -> UInt32 {
    sampleRate == 0
        ? AUDIO_INPUT_DEFAULT_SAMPLE_RATE
        : min(max(sampleRate, AUDIO_MIN_SAMPLE_RATE), AUDIO_MAX_SAMPLE_RATE)
}

/// Error returned when opening an `AudioInputStream` fails (`rune_media::AudioInputError`).
public enum AudioInputError: Error, Sendable, Equatable, CustomStringConvertible {
    /// Sample rate, channel count, or buffer capacity is outside the supported range.
    case invalidConfig(String)
    /// The requested input device ID was not found or is not an active capture device.
    case deviceNotFound(String)
    /// Microphone access was denied or restricted by the operating system.
    case permissionDenied(String)
    /// No native live audio capture backend is available on this platform yet.
    case unsupported
    /// Opening or starting the platform audio input device failed.
    case openFailed(String)

    public var description: String {
        switch self {
        case .invalidConfig(let msg): return "invalid audio input config: \(msg)"
        case .deviceNotFound(let msg): return "audio input device not found: \(msg)"
        case .permissionDenied(let msg): return "microphone permission denied: \(msg)"
        case .unsupported: return "live audio input isn't supported on this platform yet"
        case .openFailed(let msg): return "couldn't open audio input: \(msg)"
        }
    }
}

/// Lifecycle state of an `AudioInputStream` (`rune_media::AudioInputState`).
public enum AudioInputState: Sendable, Equatable, Hashable {
    /// Actively capturing live PCM samples.
    case running
    /// Cleanly stopped via `AudioInputStream.stop()`.
    case stopped
    /// The input device disconnected or failed unrecoverably.
    case deviceLost(String)
}

/// Configuration builder for opening an `AudioInputStream` (`rune_media::AudioInputConfig`).
///
/// Defaults to 48 kHz mono with a 24 000-sample (~0.5 s) bounded drop-oldest ring buffer on the
/// system default input device.
public struct AudioInputConfig: Sendable, CustomStringConvertible {
    /// Requested input device ID, or `nil` for the system default input.
    public private(set) var deviceId: String?
    /// Target capture sample rate in Hz.
    public private(set) var sampleRate: UInt32
    /// Target interleaved channel count.
    public private(set) var channels: UInt16
    private enum BufferSizing: Sendable {
        case samples(Int)
        case duration(Duration)
    }
    private var bufferSizing: BufferSizing

    /// Requested capacity in interleaved samples. A duration follows the
    /// final sample rate and channel count regardless of builder order.
    public var bufferCapacitySamples: Int {
        switch bufferSizing {
        case .samples(let samples):
            return samples
        case .duration(let duration):
            let frames = AudioMachine.durationToFrames(duration, sampleRate: max(sampleRate, 1))
            let limit = UInt64(AUDIO_INPUT_MAX_BUFFER_SAMPLES)
            let samples = min(limit, frames) * UInt64(max(channels, 1))
            return Int(min(limit, max(1, samples)))
        }
    }
    internal private(set) var callback: AudioInputCallback?
    internal private(set) var waker: Waker?

    /// Creates a config with `sampleRate` (`8_000...192_000` Hz) and interleaved `channels`
    /// (`1...8`).
    public init(sampleRate: UInt32 = AUDIO_INPUT_DEFAULT_SAMPLE_RATE, channels: UInt16 = AUDIO_INPUT_DEFAULT_CHANNELS) {
        self.deviceId = nil
        self.sampleRate = sampleRate
        self.channels = channels
        self.bufferSizing = .samples(AUDIO_INPUT_DEFAULT_BUFFER_SAMPLES)
        self.callback = nil
        self.waker = nil
    }

    /// `AudioInputConfig::new(sample_rate, channels)`.
    public static func new(_ sampleRate: UInt32, _ channels: UInt16) -> AudioInputConfig {
        AudioInputConfig(sampleRate: sampleRate, channels: channels)
    }

    /// `AudioInputConfig::default()`: 48 kHz mono.
    public static var `default`: AudioInputConfig { AudioInputConfig() }

    /// Selects a specific input device by `AudioInputDevice.id`. Empty or whitespace-only IDs
    /// fall back to the system default input.
    public func deviceId(_ id: String) -> AudioInputConfig {
        var copy = self
        let cleaned = audioInputCleanDeviceString(id)
        copy.deviceId = cleaned.isEmpty ? nil : cleaned
        return copy
    }

    /// Sets the target capture sample rate in Hz (`8_000...192_000`).
    public func sampleRate(_ hz: UInt32) -> AudioInputConfig {
        var copy = self
        copy.sampleRate = hz
        return copy
    }

    /// Sets the target interleaved channel count (`1...8`).
    public func channels(_ channels: UInt16) -> AudioInputConfig {
        var copy = self
        copy.channels = channels
        return copy
    }

    /// Sets the bounded ring-buffer capacity in `Float` samples (clamped to
    /// `channels...1_048_576`, rounded to whole frames).
    public func bufferCapacitySamples(_ samples: Int) -> AudioInputConfig {
        var copy = self
        copy.bufferSizing = .samples(samples)
        return copy
    }

    /// Sets the bounded ring-buffer capacity by duration in seconds (clamped to `1_048_576`
    /// samples).
    public func bufferDuration(_ seconds: Double) -> AudioInputConfig {
        bufferDuration(MediaDuration.durationFromSeconds(seconds))
    }

    /// Resolves a media duration against the final sample rate and channel count.
    public func bufferDuration(_ duration: Duration) -> AudioInputConfig {
        var copy = self
        copy.bufferSizing = .duration(duration)
        return copy
    }

    /// Installs a real-time callback invoked with each captured chunk of interleaved `Float`
    /// samples. Called outside internal ring locks so reading levels or calling `stop` inside the
    /// callback will not deadlock.
    public func onSamples(_ callback: @escaping AudioInputCallback) -> AudioInputConfig {
        var copy = self
        copy.callback = callback
        return copy
    }

    /// Installs a waker notified when captured samples arrive or the stream state changes.
    public func waker(_ waker: Waker) -> AudioInputConfig {
        var copy = self
        copy.waker = waker
        return copy
    }

    /// Installs a waker callback notified when captured samples arrive or the state changes.
    public func waker(_ callback: @escaping @Sendable () -> Void) -> AudioInputConfig {
        waker(Waker(callback))
    }

    internal func validate() throws(AudioInputError) -> AudioInputConfig {
        guard (AUDIO_MIN_SAMPLE_RATE...AUDIO_MAX_SAMPLE_RATE).contains(sampleRate) else {
            throw .invalidConfig("sample rate \(sampleRate) Hz outside \(AUDIO_MIN_SAMPLE_RATE)..=\(AUDIO_MAX_SAMPLE_RATE)")
        }
        guard (AUDIO_MIN_CHANNELS...AUDIO_MAX_CHANNELS).contains(channels) else {
            throw .invalidConfig("channel count \(channels) outside \(AUDIO_MIN_CHANNELS)..=\(AUDIO_MAX_CHANNELS)")
        }
        guard bufferCapacitySamples > 0 else {
            throw .invalidConfig("buffer_capacity_samples must be greater than zero")
        }
        var copy = self
        copy.bufferSizing = .samples(min(bufferCapacitySamples, AUDIO_INPUT_MAX_BUFFER_SAMPLES))
        return copy
    }

    public var description: String {
        "AudioInputConfig(deviceId: \(deviceId ?? "nil"), sampleRate: \(sampleRate), channels: \(channels), "
            + "bufferCapacitySamples: \(bufferCapacitySamples), callback: \(callback != nil), waker: \(waker != nil))"
    }
}

/// A live platform capture handle owned by `AudioInputShared` (`platform::PlatformHandle`).
internal protocol AudioInputPlatformHandle: AnyObject, Sendable {
    /// Stops capture and releases OS resources. Must be safe to call from inside the capture
    /// callback (it may defer teardown to another thread).
    func stop()
}

/// State shared by every copy of an `AudioInputStream`, its feeder, and its platform backend
/// (`rune_media::audio::input::SharedInput`). Released with the last stream copy, which stops
/// capture.
internal final class AudioInputShared: @unchecked Sendable {
    let sampleRate: UInt32
    let channels: UInt16
    let capacitySamples: Int

    private let ringLock = NSLock()
    private var ring: AudioInputSampleRing

    private let levelLock = NSLock()
    private var meter = RecorderMeter()
    private var rms: Float = 0
    private var peak: Float = 0
    private var packedLevel: UInt64 = Recorder.pack(.silent)
    private var droppedTotal: UInt64 = 0

    private let stateLock = NSLock()
    private var stopped = false
    private var state: AudioInputState = .running
    private var deviceID: String?
    private var callback: AudioInputCallback?
    private var waker: Waker?
    private var backend: AudioInputPlatformHandle?

    init(_ config: AudioInputConfig) {
        let ring = AudioInputSampleRing(requestedSamples: config.bufferCapacitySamples, channels: config.channels)
        self.ring = ring
        self.capacitySamples = ring.capacity
        self.sampleRate = config.sampleRate
        self.channels = config.channels
        self.deviceID = config.deviceId
        self.callback = config.callback
        self.waker = config.waker
    }

    deinit {
        stopInternal()
    }

    var isStopped: Bool { stateLock.withLock { stopped } }

    var currentState: AudioInputState { stateLock.withLock { state } }

    var resolvedDeviceID: String? { stateLock.withLock { deviceID } }

    func setResolvedDeviceID(_ id: String?) {
        guard let id else { return }
        stateLock.withLock { deviceID = id }
    }

    func setBackend(_ handle: AudioInputPlatformHandle) {
        let stale: AudioInputPlatformHandle? = stateLock.withLock {
            if stopped { return handle }
            backend = handle
            return nil
        }
        stale?.stop()
    }

    func setCallback(_ cb: AudioInputCallback?) {
        let old: AudioInputCallback? = stateLock.withLock {
            let previous = callback
            callback = cb
            return previous
        }
        withExtendedLifetime(old) {}
    }

    func setWaker(_ w: Waker?) {
        let old: Waker? = stateLock.withLock {
            let previous = waker
            waker = w
            return previous
        }
        withExtendedLifetime(old) {}
    }

    var dropped: UInt64 { levelLock.withLock { droppedTotal } }
    var rmsLevel: Float { levelLock.withLock { rms } }
    var peakLevel: Float { levelLock.withLock { peak } }
    var level: Level { Recorder.unpack(levelLock.withLock { packedLevel }) }

    var availableSamples: Int { ringLock.withLock { ring.len } }

    func tryRead(_ dst: UnsafeMutableBufferPointer<Float>) -> Int {
        if dst.isEmpty { return 0 }
        return ringLock.withLock { ring.tryRead(dst) }
    }

    func clear() {
        ringLock.withLock { ring.clear() }
    }

    /// Pushes live interleaved samples from a capture backend or synthetic source into the
    /// bounded ring buffer, updates RMS/peak/smoothed meters, invokes any installed callback
    /// outside internal locks, and notifies the waker (`SharedInput::push_captured`).
    ///
    /// Returns the number of aligned samples accepted (0 if the stream is already stopped).
    @discardableResult
    func pushCaptured(_ samples: UnsafeBufferPointer<Float>) -> Int {
        if isStopped { return 0 }
        let ch = Int(channels)
        let alignedLen = samples.count - (samples.count % ch)
        if alignedLen == 0 { return 0 }
        let aligned = UnsafeBufferPointer(rebasing: samples[0..<alignedLen])

        let (chunkRms, chunkPeak) = audioInputChunkRmsPeak(aligned)
        let effectiveRate = max(sampleRate.multipliedReportingOverflow(by: UInt32(channels)).partialValue, 1)
        levelLock.withLock {
            rms = chunkRms
            peak = chunkPeak
            meter.pushSamples(rate: effectiveRate, count: alignedLen) { aligned[$0] }
            packedLevel = Recorder.pack(meter.level())
        }

        let total: UInt64? = ringLock.withLock {
            if isStopped { return nil }
            ring.pushDropOldest(aligned)
            return ring.dropped
        }
        guard let total else { return 0 }
        levelLock.withLock { droppedTotal = total }

        let (cb, w) = stateLock.withLock { (callback, waker) }
        if let cb { cb(Array(aligned)) }
        w?.wake()
        return alignedLen
    }

    @discardableResult
    func pushCaptured(_ samples: [Float]) -> Int {
        samples.withUnsafeBufferPointer { pushCaptured($0) }
    }

    /// Transitions an active stream into `AudioInputState.deviceLost` (`mark_device_lost`).
    func markDeviceLost(_ reason: String) {
        let (changed, w): (Bool, Waker?) = stateLock.withLock {
            stopped = true
            guard state == .running else { return (false, nil) }
            state = .deviceLost(reason)
            return (true, waker)
        }
        resetLevels()
        if changed { w?.wake() }
    }

    private func resetLevels() {
        levelLock.withLock {
            rms = 0
            peak = 0
            packedLevel = Recorder.pack(.silent)
            meter = RecorderMeter()
        }
    }

    /// Stops capture, resets meters, releases the backend, and wakes on a state change
    /// (`stop_internal`). Idempotent.
    func stopInternal() {
        let (changed, handle, w): (Bool, AudioInputPlatformHandle?, Waker?) = stateLock.withLock {
            stopped = true
            let handle = backend
            backend = nil
            guard state == .running else { return (false, handle, nil) }
            state = .stopped
            return (true, handle, waker)
        }
        resetLevels()
        handle?.stop()
        if changed { w?.wake() }
    }
}

/// Cloneable, thread-safe live PCM microphone input stream (`rune_media::AudioInputStream`).
///
/// Captured samples land in a bounded drop-oldest `Float` ring buffer read via
/// `tryReadSamples(into:)`, and optionally fire a real-time callback installed via
/// `AudioInputConfig.onSamples(_:)` or `setCallback(_:)`. Live levels (`rmsLevel()`,
/// `peakLevel()`, `level()`) never allocate.
///
/// Copies share one stream; releasing the last copy cleanly stops the underlying capture device.
public struct AudioInputStream: Sendable, CustomStringConvertible {
    internal let shared: AudioInputShared

    internal init(shared: AudioInputShared) {
        self.shared = shared
    }

    /// Opens a live OS audio capture stream for `config`.
    ///
    /// Throws `AudioInputError.unsupported` on platforms without a native capture backend; use
    /// `openSilent(_:)` or `openSynthetic(_:)` for deterministic headless/test runs.
    public static func open(_ config: AudioInputConfig = .default) throws(AudioInputError) -> AudioInputStream {
        let validated = try config.validate()
        let shared = AudioInputShared(validated)
        let handle = try AudioInputPlatform.openStream(
            shared: shared,
            deviceId: validated.deviceId,
            sampleRate: validated.sampleRate,
            channels: validated.channels
        )
        shared.setBackend(handle)
        return AudioInputStream(shared: shared)
    }

    /// Opens a silent virtual input stream that works on every platform without touching OS
    /// microphone hardware.
    public static func openSilent(_ config: AudioInputConfig = .default) throws(AudioInputError) -> AudioInputStream {
        AudioInputStream(shared: AudioInputShared(try config.validate()))
    }

    /// Opens a deterministic synthetic input stream paired with an `AudioInputFeeder` handle that
    /// pushes test PCM chunks and simulates device loss without OS microphone hardware.
    public static func openSynthetic(
        _ config: AudioInputConfig = .default
    ) throws(AudioInputError) -> (stream: AudioInputStream, feeder: AudioInputFeeder) {
        let shared = AudioInputShared(try config.validate())
        return (AudioInputStream(shared: shared), AudioInputFeeder(shared: shared))
    }

    /// Configured capture sample rate in Hz.
    public func sampleRate() -> UInt32 { shared.sampleRate }

    /// Configured interleaved channel count.
    public func channels() -> UInt16 { shared.channels }

    /// Resolved or requested input device ID, or `nil` for the unnamed default input.
    public func deviceId() -> String? { shared.resolvedDeviceID }

    /// Bounded ring-buffer capacity in `Float` samples.
    public func capacitySamples() -> Int { shared.capacitySamples }

    /// Number of unread `Float` samples currently buffered.
    public func availableSamples() -> Int { shared.availableSamples }

    /// Cumulative count of oldest samples dropped due to bounded ring overflow.
    public func droppedSamples() -> UInt64 { shared.dropped }

    /// Reads up to `dst.count` interleaved samples (whole frames) without blocking. Returns the
    /// number of samples written to the front of `dst`.
    public func tryReadSamples(into dst: inout [Float]) -> Int {
        dst.withUnsafeMutableBufferPointer { shared.tryRead($0) }
    }

    /// Reads up to `dst.count` interleaved samples (whole frames) without blocking.
    public func tryReadSamples(into dst: UnsafeMutableBufferPointer<Float>) -> Int {
        shared.tryRead(dst)
    }

    /// Discards unread samples currently buffered in the ring without stopping capture.
    public func clear() { shared.clear() }

    /// Recent linear RMS input amplitude in `0.0...1.0` (`0.0` when silent or stopped).
    public func rmsLevel() -> Float { shared.rmsLevel }

    /// Recent linear peak input amplitude in `0.0...1.0` (`0.0` when silent or stopped).
    public func peakLevel() -> Float { shared.peakLevel }

    /// Smoothed dBFS input `Level` matching `Recorder.level()`.
    public func level() -> Level { shared.level }

    /// Current lifecycle state of this input stream.
    public func state() -> AudioInputState { shared.currentState }

    /// Whether the stream is currently running and accepting captured samples.
    public func isRunning() -> Bool { !shared.isStopped && shared.currentState == .running }

    /// Installs or replaces the waker notified when samples arrive or state changes.
    public func setWaker(_ waker: Waker) { shared.setWaker(waker) }

    /// Installs or replaces the waker callback notified when samples arrive or state changes.
    public func setWaker(_ callback: @escaping @Sendable () -> Void) { shared.setWaker(Waker(callback)) }

    /// Installs, replaces, or clears (`nil`) the sample arrival callback.
    public func setCallback(_ callback: AudioInputCallback?) { shared.setCallback(callback) }

    /// Stops capturing cleanly and releases OS capture resources. Idempotent.
    public func stop() { shared.stopInternal() }

    public var description: String {
        "AudioInputStream(deviceId: \(deviceId() ?? "nil"), sampleRate: \(sampleRate()), channels: \(channels()), "
            + "capacitySamples: \(capacitySamples()), state: \(state()))"
    }
}

/// Synthetic sample producer paired with an `AudioInputStream` created by
/// `AudioInputStream.openSynthetic(_:)` (`rune_media::AudioInputFeeder`). Holds the stream weakly.
public struct AudioInputFeeder: Sendable {
    private final class WeakShared: @unchecked Sendable {
        weak var value: AudioInputShared?
        init(_ value: AudioInputShared) { self.value = value }
    }

    private let box: WeakShared

    internal init(shared: AudioInputShared) {
        self.box = WeakShared(shared)
    }

    /// Pushes interleaved `Float` PCM samples into the paired stream. Returns the number of
    /// aligned samples accepted (0 if the stream was stopped or released).
    @discardableResult
    public func pushSamples(_ samples: [Float]) -> Int {
        guard let shared = box.value else { return 0 }
        return shared.pushCaptured(samples)
    }

    /// Generates and pushes `frames` of a deterministic sine wave across all channels. Returns the
    /// number of samples accepted (frames × channels).
    @discardableResult
    public func pushSine(freqHz: Float, amplitude: Float, frames: Int) -> Int {
        guard let shared = box.value else { return 0 }
        if shared.isStopped || frames <= 0 { return 0 }
        let channels = Int(shared.channels)
        let rate = Double(shared.sampleRate)
        let amp = amplitude.isFinite ? min(max(amplitude, 0), 1) : 0
        let freq = freqHz.isFinite ? Double(max(freqHz, 0)) : 0
        var buf: [Float] = []
        buf.reserveCapacity(frames * channels)
        for frame in 0..<frames {
            let phase = 2.0 * Double.pi * freq * (Double(frame) / rate)
            let sample = Float(sin(phase)) * amp
            for _ in 0..<channels { buf.append(sample) }
        }
        return shared.pushCaptured(buf)
    }

    /// Simulates an unrecoverable device disconnect on the paired stream.
    public func disconnect(_ reason: String) {
        box.value?.markDeviceLost(reason)
    }

    /// Whether the paired stream is still alive and running.
    public func isActive() -> Bool {
        guard let shared = box.value else { return false }
        return !shared.isStopped
    }
}

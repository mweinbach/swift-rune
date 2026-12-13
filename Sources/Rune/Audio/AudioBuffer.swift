import Foundation

/// Minimum supported audio output sample rate in Hz (`rune_media::audio::MIN_SAMPLE_RATE`).
public let AUDIO_MIN_SAMPLE_RATE: UInt32 = 8_000
/// Maximum supported audio output sample rate in Hz (`rune_media::audio::MAX_SAMPLE_RATE`).
public let AUDIO_MAX_SAMPLE_RATE: UInt32 = 192_000
/// Minimum supported channel count (`rune_media::audio::MIN_CHANNELS`).
public let AUDIO_MIN_CHANNELS: UInt16 = 1
/// Maximum supported channel count (`rune_media::audio::MAX_CHANNELS`).
public let AUDIO_MAX_CHANNELS: UInt16 = 8
/// Minimum ring-buffer duration in milliseconds (`rune_media::audio::buffer::MIN_BUFFER_MS`).
public let AUDIO_MIN_BUFFER_MS: UInt64 = 100
/// Default ring-buffer duration in milliseconds (`rune_media::audio::buffer::DEFAULT_BUFFER_MS`).
public let AUDIO_DEFAULT_BUFFER_MS: UInt64 = 2_500
/// Maximum ring-buffer duration in milliseconds (`rune_media::audio::buffer::MAX_BUFFER_MS`).
public let AUDIO_MAX_BUFFER_MS: UInt64 = 10_000
/// Maximum ring-buffer memory allocation in bytes (16 MiB, `rune_media::audio::buffer::MAX_BUFFER_BYTES`).
public let AUDIO_MAX_BUFFER_BYTES: Int = 16 * 1024 * 1024
/// Target per-write audio quantum duration in milliseconds (~10 ms, `rune_media::audio::buffer::QUANTUM_MS`).
public let AUDIO_QUANTUM_MS: UInt64 = 10

/// Validated, normalized audio output specification ready to construct buffers and backends.
internal struct ValidatedAudioSpec: Sendable {
    let format: SampleFormat
    let sampleRate: UInt32
    let channels: UInt16
    let frameBytes: Int
    let capacityFrames: Int
    let quantumFrames: Int
    let targetLatencySeconds: Double?
    let negotiatesFormat: Bool
    let renderCallback: AudioRenderCallback?
    var isPullMode: Bool { renderCallback != nil }
    var latencyMS: UInt64 { UInt64((targetLatencySeconds ?? 0.060) * 1000) }
    let volume: Float
    let muted: Bool
    let appName: String
    let streamName: String
    let waker: Waker?
}

extension SampleFormat {
    /// Bytes occupied by one interleaved frame across `channels`.
    public func frameBytes(channels: UInt16) -> Int {
        bytesPerSample * Int(channels)
    }
}

extension AudioOutputSpec {
    /// Creates an audio output specification with upstream defaults (2.5 second buffer, volume 1.0, unmuted).
    public static func new(
        format: SampleFormat,
        sampleRate: UInt32,
        channels: UInt16
    ) -> AudioOutputSpec {
        AudioOutputSpec(
            format: format,
            sampleRate: sampleRate,
            channels: channels,
            bufferDurationSeconds: Double(AUDIO_DEFAULT_BUFFER_MS) / 1000.0,
            volume: 1.0,
            muted: false,
            appName: "Rune",
            streamName: "Audio",
            waker: nil
        )
    }

    public func bufferDuration(_ duration: Duration) -> AudioOutputSpec {
        bufferDuration(MediaDuration.requestedSeconds(duration))
    }

    public func bufferDuration(_ seconds: Double) -> AudioOutputSpec {
        var copy = self
        copy.bufferDurationSeconds = seconds
        return copy
    }

    public func volume(_ value: Float) -> AudioOutputSpec {
        guard value.isFinite else { return self }
        var copy = self
        copy.volume = min(1, max(0, value))
        return copy
    }

    public func muted(_ value: Bool) -> AudioOutputSpec {
        var copy = self
        copy.muted = value
        return copy
    }

    public func appName(_ value: String) -> AudioOutputSpec {
        var copy = self
        copy.appName = value
        return copy
    }

    public func streamName(_ value: String) -> AudioOutputSpec {
        var copy = self
        copy.streamName = value
        return copy
    }

    public func waker(_ value: Waker?) -> AudioOutputSpec {
        var copy = self
        copy.waker = value
        return copy
    }

    /// Validates sample rate, channels, buffer duration, and gain into a normalized spec.
    internal func validate() throws -> ValidatedAudioSpec {
        if sampleRate < AUDIO_MIN_SAMPLE_RATE || sampleRate > AUDIO_MAX_SAMPLE_RATE {
            throw AudioOutputError.invalidSpec(
                "sample_rate \(sampleRate) outside \(AUDIO_MIN_SAMPLE_RATE)...\(AUDIO_MAX_SAMPLE_RATE) Hz"
            )
        }
        if channels < AUDIO_MIN_CHANNELS || channels > AUDIO_MAX_CHANNELS {
            throw AudioOutputError.invalidSpec(
                "channels \(channels) outside \(AUDIO_MIN_CHANNELS)...\(AUDIO_MAX_CHANNELS)"
            )
        }
        let frameBytes = format.frameBytes(channels: channels)
        if frameBytes <= 0 {
            throw AudioOutputError.invalidSpec("invalid frame size")
        }
        let latency = targetLatencySeconds.map(AudioRender.clampedLatency) ?? (renderCallback == nil ? nil : 0.010)
        let capacityFrames = renderCallback == nil ? AudioPcmBuffer.boundedCapacityFrames(
            sampleRate: sampleRate,
            frameBytes: frameBytes,
            requestedSeconds: bufferDurationSeconds
        ) : 0
        let quantumFrames = AudioRender.quantumFrames(rate: sampleRate,
            targetLatency: latency, capacityFrames: capacityFrames)
        let clampedVolume = AudioPcmBuffer.sanitizeVolume(volume)
        return ValidatedAudioSpec(
            format: format,
            sampleRate: sampleRate,
            channels: channels,
            frameBytes: frameBytes,
            capacityFrames: capacityFrames,
            quantumFrames: quantumFrames,
            targetLatencySeconds: latency,
            negotiatesFormat: negotiatesFormat,
            renderCallback: renderCallback,
            volume: clampedVolume,
            muted: muted,
            appName: appName.isEmpty ? "Rune" : appName,
            streamName: streamName.isEmpty ? "Audio" : streamName,
            waker: waker
        )
    }
}

/// Fixed-capacity byte ring buffer with zero steady-state allocations (`rune_media::audio::buffer::ByteRing`).
internal struct AudioByteRing: Sendable {
    private var storage: [UInt8]
    private var head: Int = 0
    private var count: Int = 0

    init(capacityBytes: Int) {
        self.storage = [UInt8](repeating: 0, count: max(0, capacityBytes))
    }

    var capacityBytes: Int { storage.count }
    var byteCount: Int { count }
    var freeBytes: Int { storage.count - count }
    var isEmpty: Bool { count == 0 }

    mutating func clear() {
        head = 0
        count = 0
    }

    /// Pushes bytes into the back of the ring; caller guarantees `bytes.count <= freeBytes`.
    mutating func pushBack(_ bytes: UnsafeBufferPointer<UInt8>) {
        guard !bytes.isEmpty else { return }
        let cap = storage.count
        precondition(bytes.count <= cap - count)
        let writePos = (head + count) % cap
        let first = min(bytes.count, cap - writePos)
        storage.withUnsafeMutableBytes { dst in
            let dstBase = dst.baseAddress!.assumingMemoryBound(to: UInt8.self)
            let srcBase = bytes.baseAddress!
            dstBase.advanced(by: writePos).update(from: srcBase, count: first)
            if first < bytes.count {
                dstBase.update(from: srcBase.advanced(by: first), count: bytes.count - first)
            }
        }
        count += bytes.count
    }

    /// Pushes bytes into the front of the ring; caller guarantees `bytes.count <= freeBytes`.
    mutating func pushFront(_ bytes: UnsafeBufferPointer<UInt8>) {
        guard !bytes.isEmpty else { return }
        let cap = storage.count
        guard cap > 0 else { return }
        let n = min(cap, bytes.count)
        count = min(count, cap - n)
        let newHead = (head + cap - n) % cap
        let first = min(n, cap - newHead)
        storage.withUnsafeMutableBytes { dst in
            let dstBase = dst.baseAddress!.assumingMemoryBound(to: UInt8.self)
            let srcBase = bytes.baseAddress!.advanced(by: bytes.count - n)
            dstBase.advanced(by: newHead).update(from: srcBase, count: first)
            if first < n {
                dstBase.update(from: srcBase.advanced(by: first), count: n - first)
            }
        }
        head = newHead
        count += n
    }

    /// Appends bytes to a rolling tail ring, discarding oldest bytes when full.
    mutating func pushBackOverwrite(_ bytes: UnsafeBufferPointer<UInt8>) {
        guard !bytes.isEmpty else { return }
        let cap = storage.count
        guard cap > 0 else { return }
        if bytes.count >= cap {
            let start = bytes.count - cap
            storage.withUnsafeMutableBytes { dst in
                dst.baseAddress!.assumingMemoryBound(to: UInt8.self)
                    .update(from: bytes.baseAddress!.advanced(by: start), count: cap)
            }
            head = 0
            count = cap
            return
        }
        let overflow = (count + bytes.count) - cap
        if overflow > 0 {
            head = (head + overflow) % cap
            count -= overflow
        }
        pushBack(bytes)
    }

    /// Copies up to `maxBytes` starting from the front into `dst` at `dstOffset` without advancing `head`.
    func peek(into dst: inout [UInt8], dstOffset: Int, maxBytes: Int) -> Int {
        let n = min(maxBytes, count)
        guard n > 0 else { return 0 }
        let cap = storage.count
        let first = min(n, cap - head)
        storage.withUnsafeBytes { src in
            let srcBase = src.baseAddress!.assumingMemoryBound(to: UInt8.self)
            dst.withUnsafeMutableBytes { out in
                let outBase = out.baseAddress!.assumingMemoryBound(to: UInt8.self)
                outBase.advanced(by: dstOffset).update(from: srcBase.advanced(by: head), count: first)
                if first < n {
                    outBase.advanced(by: dstOffset + first).update(from: srcBase, count: n - first)
                }
            }
        }
        return n
    }

    /// Copies the newest `n` bytes from the back of the ring into `dst` at `dstOffset`.
    func copyBack(into dst: inout [UInt8], dstOffset: Int, byteCount n: Int) {
        let take = min(n, count)
        guard take > 0 else { return }
        let cap = storage.count
        let start = (head + count - take) % cap
        let first = min(take, cap - start)
        storage.withUnsafeBytes { src in
            let srcBase = src.baseAddress!.assumingMemoryBound(to: UInt8.self)
            dst.withUnsafeMutableBytes { out in
                let outBase = out.baseAddress!.assumingMemoryBound(to: UInt8.self)
                outBase.advanced(by: dstOffset).update(from: srcBase.advanced(by: start), count: first)
                if first < take {
                    outBase.advanced(by: dstOffset + first).update(from: srcBase, count: take - first)
                }
            }
        }
    }

    /// Advances `head` by `n` bytes while optionally appending the consumed bytes to `tail`.
    mutating func consume(_ n: Int, intoTail tail: inout AudioByteRing) {
        let take = min(n, count)
        guard take > 0 else { return }
        let cap = storage.count
        let first = min(take, cap - head)
        storage.withUnsafeBufferPointer { src in
            tail.pushBackOverwrite(UnsafeBufferPointer(rebasing: src[head..<(head + first)]))
            if first < take {
                tail.pushBackOverwrite(UnsafeBufferPointer(rebasing: src[0..<(take - first)]))
            }
        }
        head = (head + take) % cap
        count -= take
    }
}

/// Pre-allocated PCM ring + rolling pre-gain tail + rewind queue (`rune_media::audio::buffer::PcmBuffer`).
///
/// Stores untouched pre-gain PCM so volume and mute changes apply on the very next ~10 ms quantum
/// and `pause()` can rewind unheard device-buffered frames back ahead of unread ring frames
/// with zero heap allocations on the steady-state audio thread.
internal struct AudioPcmBuffer: Sendable {
    let format: SampleFormat
    let frameBytes: Int
    let capacityFrames: Int

    private var ring: AudioByteRing
    private var tail: AudioByteRing
    private var rewound: AudioByteRing
    private var rewindScratch: [UInt8]

    init(format: SampleFormat, frameBytes: Int, capacityFrames: Int, sampleRate: UInt32) {
        self.format = format
        self.frameBytes = max(1, frameBytes)
        self.capacityFrames = min(max(capacityFrames, 0), AUDIO_MAX_BUFFER_BYTES / self.frameBytes)
        self.ring = AudioByteRing(capacityBytes: self.capacityFrames * self.frameBytes)
        // Pause replays the most recent half second of confirmed output.
        // Keep only complete frames and allocate no storage in pull mode.
        let maxTailFrames = (2 * 1024 * 1024) / self.frameBytes
        let tailFrames = min(self.capacityFrames, max(1, Int(sampleRate / 2)), maxTailFrames)
        let tailBytes = tailFrames * self.frameBytes
        self.tail = AudioByteRing(capacityBytes: tailBytes)
        self.rewound = AudioByteRing(capacityBytes: tailBytes)
        self.rewindScratch = [UInt8](repeating: 0, count: tailBytes)
    }

    var tailCapacityFrames: Int { tail.capacityBytes / frameBytes }
    var retainedFrames: Int { tail.byteCount / frameBytes }

    /// Clamp the requested duration to 100 ms through 10 s and the ring to 16 MiB.
    internal static func boundedCapacityFrames(
        sampleRate: UInt32,
        frameBytes: Int,
        requestedSeconds: Double
    ) -> Int {
        let minSec = Double(AUDIO_MIN_BUFFER_MS) / 1000.0
        let maxSec = Double(AUDIO_MAX_BUFFER_MS) / 1000.0
        let defaultSec = Double(AUDIO_DEFAULT_BUFFER_MS) / 1000.0
        let clampedSec: Double
        if requestedSeconds.isFinite {
            clampedSec = min(max(requestedSeconds, minSec), maxSec)
        } else {
            clampedSec = defaultSec
        }
        let duration = MediaDuration.durationFromSeconds(clampedSec)
        let requestedFrames = AudioMachine.durationToFrames(duration, sampleRate: sampleRate)
        let maxFramesByBytes = UInt64(max(1, AUDIO_MAX_BUFFER_BYTES / max(1, frameBytes)))
        let frames = max(UInt64(1), min(requestedFrames, maxFramesByBytes))
        return Int(clamping: frames)
    }

    /// Computes ~10 ms write quantum in frames, clamped to `[1, capacityFrames]`.
    internal static func quantumFrames(sampleRate: UInt32, capacityFrames: Int) -> Int {
        let q = (UInt64(sampleRate) * AUDIO_QUANTUM_MS) / 1000
        return max(1, min(Int(clamping: q), max(1, capacityFrames)))
    }

    /// Sanitizes gain into `[0.0, 1.0]` (`NaN` -> `0.0`).
    internal static func sanitizeVolume(_ value: Float) -> Float {
        guard value.isFinite else { return 0.0 }
        return min(max(value, 0.0), 1.0)
    }

    var queuedFrames: UInt64 {
        UInt64((rewound.byteCount + ring.byteCount) / frameBytes)
    }

    var freeFrames: Int {
        ring.freeBytes / frameBytes
    }

    var freeBytes: Int {
        freeFrames * frameBytes
    }

    var isEmpty: Bool {
        rewound.isEmpty && ring.isEmpty
    }

    mutating func clear() {
        ring.clear()
        tail.clear()
        rewound.clear()
    }

    /// Pushes complete interleaved frames into the app ring.
    mutating func pushBytes(_ bytes: UnsafeBufferPointer<UInt8>) -> Result<Int, AudioPushError> {
        if bytes.count % frameBytes != 0 {
            return .failure(.unaligned)
        }
        if bytes.isEmpty {
            return .success(0)
        }
        let availableFrames = freeFrames
        if availableFrames == 0 {
            return .failure(.full)
        }
        let inputFrames = bytes.count / frameBytes
        let framesToWrite = min(inputFrames, availableFrames)
        let byteCount = framesToWrite * frameBytes
        ring.pushBack(UnsafeBufferPointer(rebasing: bytes[0..<byteCount]))
        return .success(framesToWrite)
    }

    /// Copies up to `maxFrames` from `rewound` then `ring` into pre-allocated `scratch` and applies `gain`.
    /// Returns the number of frames copied (never mutates read pointers until `commitRead`).
    func peekScaled(maxFrames: Int, gain: Float, scratch: inout [UInt8]) -> Int {
        guard maxFrames > 0 else { return 0 }
        let alignedMax = min(maxFrames, scratch.count / frameBytes) * frameBytes
        guard alignedMax > 0 else { return 0 }

        var copied = 0
        if !rewound.isEmpty {
            copied += rewound.peek(into: &scratch, dstOffset: 0, maxBytes: alignedMax)
        }
        if copied < alignedMax && !ring.isEmpty {
            copied += ring.peek(into: &scratch, dstOffset: copied, maxBytes: alignedMax - copied)
        }
        if copied > 0 {
            Self.applyGainInPlace(&scratch, byteCount: copied, format: format, gain: gain)
        }
        return copied / frameBytes
    }

    /// Commits `frames` previously peeked, moving their raw pre-gain bytes into the rolling `tail`.
    mutating func commitRead(frames: Int) {
        guard frames > 0 else { return }
        var remainingBytes = min(frames, Int(clamping: queuedFrames)) * frameBytes
        if !rewound.isEmpty {
            let fromRewound = min(remainingBytes, rewound.byteCount)
            rewound.consume(fromRewound, intoTail: &tail)
            remainingBytes -= fromRewound
        }
        if remainingBytes > 0 && !ring.isEmpty {
            let fromRing = min(remainingBytes, ring.byteCount)
            ring.consume(fromRing, intoTail: &tail)
        }
    }

    /// Rewinds up to `unheardFrames` most recently written frames from `tail` ahead of unread audio.
    @discardableResult
    mutating func rewindTail(unheardFrames: UInt64) -> UInt64 {
        let tailFrames = UInt64(tail.byteCount / frameBytes)
        let framesToRewind = min(unheardFrames, tailFrames)
        if framesToRewind > 0 {
            let byteCount = Int(framesToRewind) * frameBytes
            tail.copyBack(into: &rewindScratch, dstOffset: 0, byteCount: byteCount)
            rewindScratch.withUnsafeBufferPointer { buf in
                rewound.pushFront(UnsafeBufferPointer(rebasing: buf[0..<byteCount]))
            }
        }
        tail.clear()
        return framesToRewind
    }

    /// Applies post-buffer gain in-place without allocating.
    internal static func applyGainInPlace(
        _ bytes: inout [UInt8],
        byteCount: Int,
        format: SampleFormat,
        gain: Float
    ) {
        let count = min(byteCount, bytes.count)
        guard count > 0 else { return }
        let g = sanitizeVolume(gain)
        if g <= 0.0 {
            bytes.withUnsafeMutableBytes { raw in
                if let base = raw.baseAddress {
                    _ = UnsafeMutableRawBufferPointer(start: base, count: count)
                        .initializeMemory(as: UInt8.self, repeating: 0)
                }
            }
            return
        }
        if g == 1.0 {
            return
        }
        switch format {
        case .i16:
            let samples = count / 2
            bytes.withUnsafeMutableBytes { raw in
                let ptr = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
                for i in 0..<samples {
                    let off = i * 2
                    let lo = UInt16(ptr[off])
                    let hi = UInt16(ptr[off + 1])
                    let s = Int16(bitPattern: lo | (hi << 8))
                    let scaled = (Float(s) * g).rounded()
                    let clamped = Int16(max(Float(Int16.min), min(Float(Int16.max), scaled)))
                    let bits = UInt16(bitPattern: clamped)
                    ptr[off] = UInt8(truncatingIfNeeded: bits)
                    ptr[off + 1] = UInt8(truncatingIfNeeded: bits >> 8)
                }
            }
        case .f32:
            let samples = count / 4
            bytes.withUnsafeMutableBytes { raw in
                let ptr = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
                for i in 0..<samples {
                    let off = i * 4
                    let bits = UInt32(ptr[off])
                        | (UInt32(ptr[off + 1]) << 8)
                        | (UInt32(ptr[off + 2]) << 16)
                        | (UInt32(ptr[off + 3]) << 24)
                    let f = Float(bitPattern: bits)
                    let scaled = f.isFinite ? f * g : 0.0
                    let outBits = scaled.bitPattern
                    ptr[off] = UInt8(truncatingIfNeeded: outBits)
                    ptr[off + 1] = UInt8(truncatingIfNeeded: outBits >> 8)
                    ptr[off + 2] = UInt8(truncatingIfNeeded: outBits >> 16)
                    ptr[off + 3] = UInt8(truncatingIfNeeded: outBits >> 24)
                }
            }
        }
    }
}

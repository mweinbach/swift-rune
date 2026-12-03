import Foundation

// Bounded circular `Float` PCM sample ring buffer with drop-oldest backpressure and level
// helpers (`rune_media::audio::input::ring`). All storage is allocated once at construction so
// steady-state capture pushes and consumer reads perform no heap allocations.

/// Default input ring capacity in `Float` samples (~0.5 s mono at 48 kHz,
/// `rune_media::audio::input::ring::DEFAULT_INPUT_BUFFER_SAMPLES`).
public let AUDIO_INPUT_DEFAULT_BUFFER_SAMPLES: Int = 24_000
/// Hard upper bound on input ring capacity in `Float` samples (4 MiB,
/// `rune_media::audio::input::ring::MAX_INPUT_BUFFER_SAMPLES`).
public let AUDIO_INPUT_MAX_BUFFER_SAMPLES: Int = 1_048_576

/// Fixed-capacity circular buffer of interleaved `Float` PCM samples
/// (`rune_media::audio::input::ring::SampleRing`).
///
/// When the producer outruns the consumer, the oldest complete frames are dropped to make room
/// for incoming live audio so meters and voice pipelines stay low-latency.
internal struct AudioInputSampleRing: Sendable {
    private var data: [Float]
    private var head: Int = 0
    private(set) var len: Int = 0
    let channels: Int
    private(set) var dropped: UInt64 = 0

    /// Allocates a bounded frame-aligned ring buffer for `channels` interleaved channels.
    init(requestedSamples: Int, channels: UInt16) {
        let channels = Int(max(channels, 1))
        let maxAligned = max(AUDIO_INPUT_MAX_BUFFER_SAMPLES / channels, 1) * channels
        let requested = max(requestedSamples, 0)
        // div_ceil without overflow for `Int.max`.
        let requestedFrames = max(requested / channels + (requested % channels == 0 ? 0 : 1), 1)
        let (product, overflow) = requestedFrames.multipliedReportingOverflow(by: channels)
        let samples = overflow ? Int.max : product
        let capacity = min(max(samples, channels), maxAligned)
        self.data = [Float](repeating: 0, count: capacity)
        self.channels = channels
    }

    var capacity: Int { data.count }

    mutating func clear() {
        head = 0
        len = 0
    }

    /// Appends whole interleaved frames from `samples`, dropping the oldest buffered frames if
    /// capacity would be exceeded. Returns the number of samples dropped by this push.
    @discardableResult
    mutating func pushDropOldest(_ samples: UnsafeBufferPointer<Float>) -> UInt64 {
        let alignedLen = samples.count - (samples.count % channels)
        if alignedLen == 0 { return 0 }
        let cap = data.count

        if alignedLen >= cap {
            let overflow = len + (alignedLen - cap)
            let keepStart = alignedLen - cap
            data.withUnsafeMutableBufferPointer { dst in
                for i in 0..<cap { dst[i] = samples[keepStart + i] }
            }
            head = 0
            len = cap
            let droppedNow = UInt64(overflow)
            dropped = dropped.addingReportingOverflow(droppedNow).overflow ? .max : dropped + droppedNow
            return droppedNow
        }

        let overflow = max(len + alignedLen - cap, 0)
        if overflow > 0 {
            // `cap`, `len`, and `alignedLen` are all multiples of `channels`, so `overflow` is
            // guaranteed frame-aligned.
            head = (head + overflow) % cap
            len -= overflow
            let droppedNow = UInt64(overflow)
            dropped = dropped.addingReportingOverflow(droppedNow).overflow ? .max : dropped + droppedNow
        }

        let tail = (head + len) % cap
        let first = min(alignedLen, cap - tail)
        data.withUnsafeMutableBufferPointer { dst in
            for i in 0..<first { dst[tail + i] = samples[i] }
            if first < alignedLen {
                for i in 0..<(alignedLen - first) { dst[i] = samples[first + i] }
            }
        }
        len += alignedLen
        return UInt64(overflow)
    }

    @discardableResult
    mutating func pushDropOldest(_ samples: [Float]) -> UInt64 {
        samples.withUnsafeBufferPointer { pushDropOldest($0) }
    }

    /// Pops up to `dst.count` samples (rounded down to whole interleaved frames) without
    /// blocking. Returns the number of samples copied into `dst`.
    mutating func tryRead(_ dst: UnsafeMutableBufferPointer<Float>) -> Int {
        let maxReadable = dst.count - (dst.count % channels)
        let n = min(maxReadable, len)
        if n == 0 { return 0 }
        let cap = data.count
        let first = min(n, cap - head)
        data.withUnsafeBufferPointer { src in
            for i in 0..<first { dst[i] = src[head + i] }
            if first < n {
                for i in 0..<(n - first) { dst[first + i] = src[i] }
            }
        }
        head = (head + n) % cap
        len -= n
        if len == 0 { head = 0 }
        return n
    }

    mutating func tryRead(_ dst: inout [Float]) -> Int {
        dst.withUnsafeMutableBufferPointer { tryRead($0) }
    }
}

/// Computes linear `(rms, peak)` in `0.0...1.0` for a slice of PCM samples, ignoring non-finite
/// values so corrupt driver data cannot poison meters
/// (`rune_media::audio::input::ring::chunk_rms_peak`).
internal func audioInputChunkRmsPeak(_ samples: UnsafeBufferPointer<Float>) -> (rms: Float, peak: Float) {
    if samples.isEmpty { return (0, 0) }
    var sumSq = 0.0
    var peak = 0.0
    for sample in samples {
        let s = sample.isFinite ? abs(Double(sample)) : 0.0
        if s > peak { peak = s }
        sumSq += s * s
    }
    let rms = (sumSq / Double(samples.count)).squareRoot()
    return (min(max(Float(rms), 0), 1), min(max(Float(peak), 0), 1))
}

internal func audioInputChunkRmsPeak(_ samples: [Float]) -> (rms: Float, peak: Float) {
    samples.withUnsafeBufferPointer { audioInputChunkRmsPeak($0) }
}

/// Decodes little-endian `Float` PCM samples from `bytes` into `out`, reusing `out`'s capacity
/// and ignoring any trailing partial sample (< 4 bytes)
/// (`rune_media::audio::input::ring::decode_f32_le_into`). `bytes` may be unaligned.
internal func audioInputDecodeF32LE(_ bytes: UnsafeRawBufferPointer, into out: inout [Float]) {
    out.removeAll(keepingCapacity: true)
    let count = bytes.count / 4
    out.reserveCapacity(count)
    for i in 0..<count {
        let bits = bytes.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)
        out.append(Float(bitPattern: UInt32(littleEndian: bits)))
    }
}

internal func audioInputDecodeF32LE(_ bytes: [UInt8], into out: inout [Float]) {
    bytes.withUnsafeBytes { audioInputDecodeF32LE($0, into: &out) }
}

import Foundation

/// Random-access interleaved floating-point samples. Reads return a count of complete PCM frames.
public protocol PcmWindowSource: Sendable {
    var sampleRate: UInt32 { get }
    var channels: UInt16 { get }
    var totalFrames: UInt64 { get }
    func readWindow(startFrame: UInt64, into buffer: UnsafeMutableBufferPointer<Float>) throws -> Int
}

public enum ScrubError: Error, Sendable, Equatable {
    case invalidFormat(String)
    case invalidConfig(String)
    case source(String)

    @inline(never) static func sampleRate(_ rate: UInt32) -> Self {
        .invalidFormat("sample rate \(rate) Hz outside \(AUDIO_MIN_SAMPLE_RATE)..=\(AUDIO_MAX_SAMPLE_RATE)")
    }

    @inline(never) static func channelCount(_ channels: UInt16) -> Self {
        .invalidFormat("channel count \(channels) outside \(AUDIO_MIN_CHANNELS)..=\(AUDIO_MAX_CHANNELS)")
    }

    @inline(never) static func misaligned(_ samples: Int, channels: UInt16, input: Bool = false) -> Self {
        let label = input ? "sample slice" : "destination"
        return .invalidFormat("\(label) length \(samples) is not a multiple of \(channels) channels")
    }

    @inline(never) static func oversize(_ bytes: Int) -> Self {
        .invalidConfig("ring buffer size \(bytes) bytes exceeds cap of \(StreamingPcmRing.maximumBytes) bytes")
    }
}

func validateScrubFormat(_ rate: UInt32, _ channels: UInt16) throws {
    guard (AUDIO_MIN_SAMPLE_RATE...AUDIO_MAX_SAMPLE_RATE).contains(rate) else {
        throw ScrubError.sampleRate(rate)
    }
    guard (AUDIO_MIN_CHANNELS...AUDIO_MAX_CHANNELS).contains(channels) else {
        throw ScrubError.channelCount(channels)
    }
}

public struct CallbackPcmSource: PcmWindowSource {
    public let sampleRate: UInt32
    public let channels: UInt16
    public let totalFrames: UInt64
    private let reader: @Sendable (UInt64, UnsafeMutableBufferPointer<Float>) throws -> Int

    public init(sampleRate: UInt32, channels: UInt16, totalFrames: UInt64,
                reader: @escaping @Sendable (UInt64, UnsafeMutableBufferPointer<Float>) throws -> Int) throws {
        try validateScrubFormat(sampleRate, channels)
        self.sampleRate = sampleRate
        self.channels = channels
        self.totalFrames = totalFrames
        self.reader = reader
    }

    public init(sampleRate: UInt32, channels: UInt16, samples: [Float]) throws {
        try validateScrubFormat(sampleRate, channels)
        let count = Int(channels)
        guard samples.count.isMultiple(of: count) else {
            throw ScrubError.invalidFormat("Incomplete interleaved PCM frame")
        }
        let total = samples.count / count
        try self.init(sampleRate: sampleRate, channels: channels, totalFrames: UInt64(total)) { start, dst in
            guard start < UInt64(total) else { return 0 }
            let frames = min(total - Int(start), dst.count / count)
            let offset = Int(start) * count
            for i in 0..<(frames * count) { dst[i] = samples[offset + i] }
            return frames
        }
    }

    public func readWindow(startFrame: UInt64, into buffer: UnsafeMutableBufferPointer<Float>) throws -> Int {
        guard buffer.count.isMultiple(of: Int(channels)) else {
            throw ScrubError.misaligned(buffer.count, channels: channels)
        }
        guard startFrame < totalFrames else { return 0 }
        let frames = min(Int(clamping: totalFrames - startFrame), buffer.count / Int(channels))
        guard frames > 0 else { return 0 }
        let dst = UnsafeMutableBufferPointer(rebasing: buffer.prefix(frames * Int(channels)))
        return max(0, min(frames, try reader(startFrame, dst)))
    }
}

/// Polling-friendly errors. The async wait API still throws its original source or cancellation
/// error so callers can use Swift's standard structured-concurrency cancellation handling.
public enum WaveformError: Error, Sendable, Equatable {
    case invalidFormat(String)
    case invalidConfig(String)
    case source(ScrubError)
    case cancelled

    internal init(_ error: any Error) {
        if let error = error as? WaveformError { self = error }
        else if error is CancellationError { self = .cancelled }
        else if let error = error as? ScrubError { self = .source(error) }
        else { self = .source(.source(String(describing: error))) }
    }
}

public struct WaveformBin: Sendable, Equatable {
    public let min: Float
    public let max: Float
    public let rms: Float
    public var peak: Float { Swift.max(abs(min), abs(max)) }
    public static let silent = Self(min: 0, max: 0, rms: 0)

    public init(min: Float, max: Float, rms: Float) {
        self.min = min
        self.max = max
        self.rms = rms
    }
}

public struct WaveformLevel: Sendable, Equatable {
    public let samplesPerBin: Int
    public let bins: [WaveformBin]
    public var count: Int { bins.count }
    public var isEmpty: Bool { bins.isEmpty }
    public func get(_ index: Int) -> WaveformBin? { bins.indices.contains(index) ? bins[index] : nil }

    /// A short final bin contributes only the number of frames that were actually decoded.
    fileprivate func fold(_ range: ClosedRange<Int>, total: UInt64) -> WaveformBin {
        if range.lowerBound == range.upperBound { return bins[range.lowerBound] }
        var low = Float.infinity, high = -Float.infinity
        var energy = 0.0, frames = 0.0
        for i in range {
            let bin = bins[i]
            let width = UInt64(samplesPerBin)
            let weight = Double(min(width, total - UInt64(i) * width))
            low = min(low, bin.min)
            high = max(high, bin.max)
            energy += Double(bin.rms) * Double(bin.rms) * weight
            frames += weight
        }
        return WaveformBin(min: low, max: high, rms: Float(sqrt(energy / frames)))
    }
}

public struct WaveformConfig: Sendable, Equatable {
    public let baseSamplesPerBin: Int
    public let maxLevels: Int
    public let chunkFrames: Int
    public let detectBeats: Bool
    public let beatSensitivity: Float
    public let minBeatSpacingMs: Int

    public init(baseSamplesPerBin: Int = 256, maxLevels: Int = 16, chunkFrames: Int = 16_384,
                detectBeats: Bool = false, beatSensitivity: Float = 0.5, minBeatSpacingMs: Int = 200) {
        var width = 16
        while width < min(baseSamplesPerBin, 65_536) { width *= 2 }
        self.baseSamplesPerBin = width
        self.maxLevels = min(24, max(1, maxLevels))
        self.chunkFrames = min(131_072, max(256, chunkFrames))
        self.detectBeats = detectBeats
        self.beatSensitivity = beatSensitivity.isFinite ? min(1, max(0, beatSensitivity)) : 0.5
        self.minBeatSpacingMs = min(5_000, max(50, minBeatSpacingMs))
    }
}

public struct BeatMarker: Sendable, Equatable {
    public let frame: UInt64
    public let strength: Float
    public func timeSecs(sampleRate: UInt32) -> Double { sampleRate > 0 ? Double(frame) / Double(sampleRate) : 0 }
}

/// A peak in positive RMS flux over ~10 ms hops, compared with the preceding 43 hops.
private struct BeatDetector {
    let hop: Int
    let spacing: UInt64
    let multiplier: Float
    var markers: [BeatMarker] = []
    // Accumulate sample energy at double precision. The hop envelope,
    // adaptive threshold and marker strengths share the same Float units.
    var energy: Double = 0
    var previous: Float = 0, flux: Float = 0, priorFlux: Float = 0, threshold: Float = 0.015
    var count = 0, offset = 0
    var history: [Float] = []
    var historySum: Float = 0
    var position: UInt64 = 0, start: UInt64 = 0

    init(rate: UInt32, config: WaveformConfig) {
        hop = min(2_048, max(64, Int(rate) / 100))
        spacing = UInt64(rate) * UInt64(config.minBeatSpacingMs) / 1_000
        multiplier = 3.2 - 1.8 * config.beatSensitivity
    }

    mutating func push(_ mono: Double) {
        energy += mono * mono
        count += 1
        if count == hop { flush() }
    }

    mutating func flush() {
        guard count > 0 else { return }
        let rms = Float(sqrt(energy / Double(count)))
        let next = max(0, rms - previous)
        emit(next: next)
        threshold = max(0.015, historySum / Float(max(1, history.count)) * multiplier)
        if history.count < 43 {
            history.append(next)
        } else {
            historySum = max(0, historySum - history[offset])
            history[offset] = next
        }
        historySum += next
        offset = (offset + 1) % 43
        priorFlux = flux
        flux = next
        previous = rms
        position = start
        start += UInt64(count)
        count = 0
        energy = 0
    }

    mutating func emit(next: Float) {
        guard markers.count < 65_536, flux > threshold, flux >= priorFlux, flux >= next else { return }
        if let last = markers.last, position - last.frame < spacing { return }
        markers.append(BeatMarker(frame: position, strength: min(1, flux / (threshold * 3))))
    }
}

/// Immutable multiresolution extrema and RMS across all channels. Only a bounded PCM window
/// and the summary bins are retained while decoding.
public struct WaveformMipmap: Sendable {
    public let sampleRate: UInt32
    public let channels: UInt16
    public let totalFrames: UInt64
    public let baseSamplesPerBin: Int
    public let levels: [WaveformLevel]
    public let beatMarkers: [BeatMarker]
    public var levelCount: Int { levels.count }
    public func level(_ index: Int) -> WaveformLevel? { levels.indices.contains(index) ? levels[index] : nil }

    public static func fromPcmF32(sampleRate: UInt32, channels: UInt16, samples: [Float],
                                  config: WaveformConfig = .init()) throws -> Self {
        try buildFromSource(CallbackPcmSource(sampleRate: sampleRate, channels: channels, samples: samples), config: config)
    }

    /// A cancelled Swift task stops at the next chunk or mip level.
    public static func buildFromSource(_ source: any PcmWindowSource, config: WaveformConfig = .init(),
                                       progress: (UInt64, UInt64) -> Void = { _, _ in }) throws -> Self {
        try validateScrubFormat(source.sampleRate, source.channels)
        let channels = Int(source.channels)
        let monoScale = 1 / Double(channels)
        let total = source.totalFrames
        var scratch = [Float](repeating: 0, count: config.chunkFrames * channels)
        var cursor: UInt64 = 0
        var width = config.baseSamplesPerBin
        var bins: [WaveformBin] = []
        var low = Float.infinity, high = -Float.infinity, energy = 0.0, frames = 0
        var beats = BeatDetector(rate: source.sampleRate, config: config)
        func flushBin() {
            guard frames > 0 else { return }
            bins.append(WaveformBin(min: low, max: high, rms: Float(sqrt(energy / Double(frames * channels)))))
            low = .infinity
            high = -.infinity
            energy = 0
            frames = 0
        }
        if total == 0 { progress(0, 0) }
        while cursor < total {
            try Task.checkCancellation()
            let want = min(config.chunkFrames, Int(clamping: total - cursor))
            let read = try scratch.withUnsafeMutableBufferPointer { buffer in
                try source.readWindow(startFrame: cursor, into: .init(rebasing: buffer.prefix(want * channels)))
            }
            guard read > 0 else { break }
            let count = min(read, want)
            for frame in 0..<count {
                var mono = 0.0
                for channel in 0..<channels {
                    let raw = scratch[frame * channels + channel]
                    let sample = raw.isFinite ? raw : 0
                    low = min(low, sample)
                    high = max(high, sample)
                    energy += Double(sample) * Double(sample)
                    mono += Double(sample)
                }
                if config.detectBeats { beats.push(mono * monoScale) }
                frames += 1
                if frames == width { flushBin() }
            }
            cursor += UInt64(count)
            progress(cursor, total)
        }
        flushBin()
        beats.flush()
        beats.emit(next: 0)
        var levels: [WaveformLevel] = []
        while !bins.isEmpty {
            try Task.checkCancellation()
            let current = WaveformLevel(samplesPerBin: width, bins: bins)
            levels.append(current)
            guard bins.count > 1, levels.count < config.maxLevels, width <= Int.max / 2 else { break }
            bins = stride(from: 0, to: bins.count, by: 2).map {
                current.fold($0...min($0 + 1, current.bins.count - 1), total: cursor)
            }
            width *= 2
        }
        return Self(sampleRate: source.sampleRate, channels: source.channels, totalFrames: cursor,
                    baseSamplesPerBin: config.baseSamplesPerBin, levels: levels, beatMarkers: beats.markers)
    }

    public func levelForFramesPerPixel(_ frames: Double) -> WaveformLevel? {
        guard frames.isFinite else { return levels.first }
        return levels.last { Double($0.samplesPerBin) <= frames } ?? levels.first
    }

    @discardableResult
    public func queryRangeInto(startFrame: UInt64, endFrame: UInt64, out: inout [WaveformBin]) -> Int {
        out.withUnsafeMutableBufferPointer { queryRangeInto(startFrame: startFrame, endFrame: endFrame, out: $0) }
    }

    /// Fills an existing pixel-column buffer, including rebased subranges.
    @discardableResult
    public func queryRangeInto(
        startFrame: UInt64, endFrame: UInt64, out: UnsafeMutableBufferPointer<WaveformBin>
    ) -> Int {
        guard !out.isEmpty else { return 0 }
        let columns = UInt64(out.count)
        let span = endFrame > startFrame ? endFrame - startFrame : 0
        guard span > 0, let level = levelForFramesPerPixel(Double(span) / Double(columns)) else {
            for i in out.indices { out[i] = .silent }
            return out.count
        }
        let width = UInt64(level.samplesPerBin)
        var left = startFrame
        for i in out.indices {
            let product = UInt64(i + 1).multipliedFullWidth(by: span)
            let right = startFrame + columns.dividingFullWidth(product).quotient
            if left < totalFrames {
                let last = min(totalFrames, max(left + 1, right)) - 1
                out[i] = level.fold(Int(left / width)...Int(last / width), total: totalFrames)
            } else { out[i] = .silent }
            left = right
        }
        return out.count
    }

    public func queryRange(startFrame: UInt64, endFrame: UInt64, targetBins: Int) -> [WaveformBin] {
        var result = [WaveformBin](repeating: .silent, count: max(0, targetBins))
        queryRangeInto(startFrame: startFrame, endFrame: endFrame, out: &result)
        return result
    }
}

public struct WaveformProgress: Sendable, Equatable {
    public let processedFrames: UInt64
    public let totalFrames: UInt64
    public var fraction: Float {
        totalFrames == 0 ? 1 : min(1, Float(Double(processedFrames) / Double(totalFrames)))
    }
}

public enum WaveformState: Sendable, Equatable {
    case running, ready, cancelled, failed(String)
}

public struct WaveformBuilder: Sendable {
    public let source: any PcmWindowSource
    public var config: WaveformConfig
    public var waker: Waker?

    public init(source: any PcmWindowSource, config: WaveformConfig = .init(), waker: Waker? = nil) {
        self.source = source
        self.config = config
        self.waker = waker
    }

    public func start() throws -> WaveformJob {
        try validateScrubFormat(source.sampleRate, source.channels)
        return WaveformJob(self)
    }
}

/// A background build can be polled by a view or awaited by a Swift task. Releasing the
/// final reference cancels the build. The worker retains only its shared status.
public final class WaveformJob: Sendable {
    private final class Status: @unchecked Sendable {
        let lock = NSLock()
        var progress: WaveformProgress
        var outcome: Result<WaveformMipmap, any Error>?
        var waker: Waker?

        init(_ builder: WaveformBuilder) {
            progress = WaveformProgress(processedFrames: 0, totalFrames: builder.source.totalFrames)
            waker = builder.waker
        }

        func publish(_ update: () -> Void) {
            let notify = lock.withLock {
                update()
                return waker
            }
            notify?.wake()
        }
    }

    private let status: Status
    #if os(WASI)
    private let completed: Result<WaveformMipmap, any Error>
    #else
    private let worker: Task<WaveformMipmap, any Error>
    #endif

    fileprivate init(_ builder: WaveformBuilder) {
        let status = Status(builder)
        self.status = status
        let source = builder.source, config = builder.config
        #if os(WASI)
        // The single-threaded reactor has no worker thread to pump a job.
        completed = Result { try Self.build(source, config: config, status: status) }
        #else
        worker = Task.detached(priority: .utility) {
            try Self.build(source, config: config, status: status)
        }
        #endif
    }

    private static func build(
        _ source: any PcmWindowSource, config: WaveformConfig, status: Status
    ) throws -> WaveformMipmap {
        do {
            try Task.checkCancellation()
            let map = try WaveformMipmap.buildFromSource(source, config: config) { count, total in
                status.publish { status.progress = WaveformProgress(processedFrames: count, totalFrames: total) }
            }
            try Task.checkCancellation()
            status.publish { status.outcome = .success(map) }
            return map
        } catch {
            status.publish { status.outcome = .failure(error) }
            throw error
        }
    }

    deinit { cancel() }
    public func cancel() {
        #if !os(WASI)
        worker.cancel()
        #endif
    }

    public func setWaker(_ waker: Waker?) {
        let old = status.lock.withLock {
            let previous = status.waker
            status.waker = waker
            return previous
        }
        withExtendedLifetime(old) {}
    }
    public var error: WaveformError? {
        guard case .failure(let error) = result else { return nil }
        return WaveformError(error)
    }
    public var progress: WaveformProgress { status.lock.withLock { status.progress } }
    public var result: Result<WaveformMipmap, any Error>? { status.lock.withLock { status.outcome } }
    public var isDone: Bool { result != nil }
    public var mipmap: WaveformMipmap? { try? result?.get() }
    public var state: WaveformState {
        switch result {
        case nil: .running
        case .success: .ready
        case .failure(let error): error is CancellationError ? .cancelled : .failed(String(describing: error))
        }
    }
    public func wait() async throws -> WaveformMipmap {
        #if os(WASI)
        return try completed.get()
        #else
        return try await worker.value
        #endif
    }
}

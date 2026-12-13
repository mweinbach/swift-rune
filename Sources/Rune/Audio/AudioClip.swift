import Foundation

public enum AudioTrim: Sendable, Equatable { case auto, none }

public enum AudioClipError: Error, Sendable, Equatable {
    case invalidFormat(String)
    case invalidRange(String)
    case io(String)
    case unsupported(String)
    case decode(String)
    case tooLarge(String)

    #if !os(WASI)
    @inline(never) static func readFailure(_ url: URL, _ error: any Error) -> Self {
        .io("\(url.path): \(error)")
    }
    #endif

    @inline(never) static func invalidSlice(_ range: Range<UInt64>, total: UInt64) -> Self {
        .invalidRange("slice \(range.lowerBound)..\(range.upperBound) must satisfy start < end <= \(total)")
    }
}

/// Immutable interleaved PCM, shared by playback, waveform and multitrack jobs via array COW.
/// Decoding limits the PCM allocation to 256 MiB. Use a window source for longer material.
public struct AudioClip: PcmWindowSource, Sendable {
    internal static let maxSamples = 64 * 1_024 * 1_024
    public let sampleRate: UInt32
    public let channels: UInt16
    public let samples: [Float]
    public let trimmedLeadingFrames: UInt64
    public let trimmedTrailingFrames: UInt64

    public var totalFrames: UInt64 { UInt64(samples.count / Int(channels)) }
    /// Total time of the decoded frames, truncated to whole nanoseconds.
    public var playbackDuration: Duration { AudioMachine.framesToDuration(totalFrames, sampleRate: sampleRate) }
    public var duration: Double { Double(totalFrames) / Double(sampleRate) }

    internal static func validateFormat(rate: UInt32, channels: UInt16) throws {
        do { try validateScrubFormat(rate, channels) }
        catch { throw AudioClipError.invalidFormat(String(describing: error)) }
    }

    internal static func validate(rate: UInt32, channels: UInt16, count: Int) throws {
        try validateFormat(rate: rate, channels: channels)
        guard count <= maxSamples else { throw AudioClipError.tooLarge("PCM exceeds 256 MiB") }
        guard count > 0 && count.isMultiple(of: Int(channels)) else {
            throw AudioClipError.invalidFormat("Audio clip must contain one or more complete frames")
        }
    }

    internal init(rate: UInt32, channels: UInt16, samples: [Float], leading: UInt64 = 0, trailing: UInt64 = 0) {
        self.sampleRate = rate
        self.channels = channels
        self.samples = samples
        self.trimmedLeadingFrames = leading
        self.trimmedTrailingFrames = trailing
    }

    public static func fromPcmF32(sampleRate: UInt32, channels: UInt16, samples: [Float]) throws -> AudioClip {
        try validate(rate: sampleRate, channels: channels, count: samples.count)
        var finite = samples
        for i in finite.indices where !finite[i].isFinite { finite[i] = 0 }
        return .init(rate: sampleRate, channels: channels, samples: finite)
    }

    public static func fromPcmI16(sampleRate: UInt32, channels: UInt16, samples: [Int16]) throws -> AudioClip {
        try validate(rate: sampleRate, channels: channels, count: samples.count)
        return .init(rate: sampleRate, channels: channels, samples: samples.map { Float($0) / 32_768 })
    }

    public static func fromWavBytes(_ bytes: [UInt8]) throws -> AudioClip {
        try bytes.withUnsafeBytes(AudioWavDecoder.decode)
    }

    public static func decode(_ bytes: [UInt8], extensionHint: String? = nil, trim: AudioTrim = .auto) throws -> AudioClip {
        try bytes.withUnsafeBytes { try decodeRaw($0, hint: extensionHint, trim: trim) }
    }

    public static func decode(_ data: Data, extensionHint: String? = nil, trim: AudioTrim = .auto) throws -> AudioClip {
        try data.withUnsafeBytes { try decodeRaw($0, hint: extensionHint, trim: trim) }
    }

    private static func decodeRaw(_ data: UnsafeRawBufferPointer, hint: String?, trim: AudioTrim) throws -> AudioClip {
        if AudioWavDecoder.isWav(data) { return try AudioWavDecoder.decode(data) }
        return try CompressedClipDecoder.decode(data, extensionHint: hint, trim: trim)
    }

    public static func fromFile(_ url: URL, trim: AudioTrim = .auto) throws -> AudioClip {
        #if os(WASI)
        throw AudioClipError.unsupported("Use AudioClip.decode for web audio assets")
        #else
        guard url.isFileURL else { throw AudioClipError.io("Expected a file URL") }
        let data: Data
        do { data = try Data(contentsOf: url, options: .mappedIfSafe) }
        catch { throw AudioClipError.readFailure(url, error) }
        return try decode(data, extensionHint: url.pathExtension, trim: trim)
        #endif
    }

    public static func fromFile(_ path: String, trim: AudioTrim = .auto) throws -> AudioClip {
        try fromFile(URL(fileURLWithPath: path), trim: trim)
    }

    public func frame(_ index: UInt64) -> ArraySlice<Float>? {
        guard index < totalFrames else { return nil }
        let start = Int(index) * Int(channels)
        return samples[start..<(start + Int(channels))]
    }

    public func slice(_ range: Range<UInt64>) throws -> AudioClip {
        guard !range.isEmpty, range.upperBound <= totalFrames else {
            throw AudioClipError.invalidSlice(range, total: totalFrames)
        }
        let start = Int(range.lowerBound) * Int(channels)
        let end = Int(range.upperBound) * Int(channels)
        return .init(rate: sampleRate, channels: channels, samples: Array(samples[start..<end]),
                     leading: trimmedLeadingFrames + min(UInt64.max - trimmedLeadingFrames, range.lowerBound),
                     trailing: trimmedTrailingFrames + min(UInt64.max - trimmedTrailingFrames, totalFrames - range.upperBound))
    }

    public func readWindow(startFrame: UInt64, into buffer: UnsafeMutableBufferPointer<Float>) throws -> Int {
        guard buffer.count.isMultiple(of: Int(channels)) else {
            throw ScrubError.misaligned(buffer.count, channels: channels)
        }
        guard startFrame < totalFrames else { return 0 }
        let ch = Int(channels)
        let n = min(buffer.count / ch, Int(totalFrames - startFrame))
        if n > 0, let dst = buffer.baseAddress {
            samples.withUnsafeBufferPointer { src in
                dst.update(from: src.baseAddress!.advanced(by: Int(startFrame) * ch), count: n * ch)
            }
        }
        return n
    }
}

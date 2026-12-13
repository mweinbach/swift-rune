import Foundation

public let MIN_RECORD_SAMPLE_RATE: UInt32 = 8_000
public let MAX_RECORD_SAMPLE_RATE: UInt32 = 192_000
public let DEFAULT_RECORD_SAMPLE_RATE: UInt32 = 44_100
public let DEFAULT_RECORD_CHANNELS: UInt16 = 1
public let MAX_RECORD_CHANNELS: UInt16 = 2

extension RecordFormat {
    public var mimeType: String {
        switch self {
        case .aac: "audio/mp4"
        case .wav: "audio/wav"
        case .opusWebM: "audio/webm;codecs=opus"
        }
    }

    /// The browser can choose a different container when the requested one isn't available.
    public var webMimeCandidates: [String] {
        switch self {
        case .opusWebM: [mimeType, "audio/webm", "audio/mp4"]
        case .aac: ["audio/mp4;codecs=mp4a.40.2", mimeType, "audio/webm;codecs=opus", "audio/webm"]
        case .wav: [mimeType, "audio/webm;codecs=opus", "audio/webm", "audio/mp4"]
        }
    }

    public static func fromPath(_ url: URL) -> Self {
        switch url.pathExtension.lowercased() {
        case "wav": .wav
        case "webm", "weba": .opusWebM
        default: .aac
        }
    }

    public static func fromPath(_ path: String) -> Self { fromPath(URL(fileURLWithPath: path)) }
}

/// A validated recording target. The fluent setters preserve the requested sample rate and
/// channel count until validation, so a malformed configuration can be reported to its author.
public struct RecorderConfig: Sendable, Equatable {
    public var format: RecordFormat
    public var sampleRate: UInt32
    public var channels: UInt16
    public var deviceId: String?

    public init(format: RecordFormat = .aac, sampleRate: UInt32 = DEFAULT_RECORD_SAMPLE_RATE,
                channels: UInt16 = DEFAULT_RECORD_CHANNELS, deviceId: String? = nil) {
        self.format = format
        self.sampleRate = sampleRate
        self.channels = channels
        self.deviceId = deviceId
    }

    public init(_ format: RecordFormat) { self.init(format: format) }

    public func format(_ value: RecordFormat) -> Self {
        var copy = self
        copy.format = value
        return copy
    }

    public func sampleRate(_ value: UInt32) -> Self {
        var copy = self
        copy.sampleRate = value
        return copy
    }

    public func channels(_ value: UInt16) -> Self {
        var copy = self
        copy.channels = value
        return copy
    }

    public func deviceId(_ id: String) -> Self {
        var copy = self
        let cleaned = audioInputCleanDeviceString(id)
        copy.deviceId = cleaned.isEmpty ? nil : cleaned
        return copy
    }

    public func validate() throws {
        guard (MIN_RECORD_SAMPLE_RATE...MAX_RECORD_SAMPLE_RATE).contains(sampleRate) else {
            throw RecorderError("invalid sample rate \(sampleRate) Hz (expected \(MIN_RECORD_SAMPLE_RATE)..=\(MAX_RECORD_SAMPLE_RATE))")
        }
        guard (1...MAX_RECORD_CHANNELS).contains(channels) else {
            throw RecorderError("invalid channel count \(channels) (expected 1..=\(MAX_RECORD_CHANNELS))")
        }
        if let deviceId {
            guard !deviceId.utf8.contains(0) else {
                throw RecorderError("device_id must not contain NUL bytes")
            }
            guard !deviceId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw RecorderError("device_id must not be empty or whitespace")
            }
        }
    }
}

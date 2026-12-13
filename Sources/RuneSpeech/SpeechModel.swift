/// Per-utterance byte limit, measured before trimming or mapping into platform encodings.
public let MAX_UTTERANCE_BYTES = 1_048_576

/// A nonzero identifier unique within one speech queue.
public struct UtteranceID: Sendable, Hashable, Comparable, CustomStringConvertible {
    public let rawValue: UInt64

    init(_ rawValue: UInt64) {
        precondition(rawValue != 0)
        self.rawValue = rawValue
    }

    public func get() -> UInt64 { rawValue }
    public var description: String { String(rawValue) }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

public typealias UtteranceId = UtteranceID

public enum SpeechVoiceQuality: Sendable, Hashable {
    case standard, enhanced, premium
}

public struct SpeechVoice: Sendable, Equatable {
    public var id: String
    public var name: String
    public var language: String
    public var quality: SpeechVoiceQuality
    public var isDefault: Bool
    public var localService: Bool

    public init(id: String, name: String, language: String, quality: SpeechVoiceQuality = .standard,
                isDefault: Bool = false, localService: Bool = true) {
        self.id = id
        self.name = name
        self.language = language
        self.quality = quality
        self.isDefault = isDefault
        self.localService = localService
    }

    public static func new(_ id: String, _ name: String, _ language: String) -> Self {
        Self(id: id, name: name, language: language)
    }

    public func quality(_ value: SpeechVoiceQuality) -> Self {
        var copy = self
        copy.quality = value
        return copy
    }

    public func isDefault(_ value: Bool) -> Self {
        var copy = self
        copy.isDefault = value
        return copy
    }

    public func localService(_ value: Bool) -> Self {
        var copy = self
        copy.localService = value
        return copy
    }
}

public struct SpeechOptions: Sendable, Equatable {
    public private(set) var voiceID: String?
    public private(set) var languageTag: String?
    public private(set) var rateValue: Float = 1
    public private(set) var pitchValue: Float = 1
    public private(set) var volumeValue: Float = 1

    public init() {}
    public static func new() -> Self { Self() }

    /// An explicit voice takes priority over the preferred language.
    public func voice(_ id: String) -> Self {
        var copy = self
        copy.voiceID = id.isEmpty ? nil : id
        return copy
    }

    public func language(_ language: String) -> Self {
        var copy = self
        copy.languageTag = language.isEmpty ? nil : language
        return copy
    }

    public func rate(_ rate: Float) -> Self {
        var copy = self
        if rate.isFinite { copy.rateValue = min(4, max(0.1, rate)) }
        return copy
    }

    public func pitch(_ pitch: Float) -> Self {
        var copy = self
        if pitch.isFinite { copy.pitchValue = min(2, max(0.5, pitch)) }
        return copy
    }

    public func volume(_ volume: Float) -> Self {
        var copy = self
        if volume.isFinite { copy.volumeValue = min(1, max(0, volume)) }
        return copy
    }
}

public enum SpeechState: Sendable, Hashable {
    case idle, speaking, paused
}

public enum SpeechError: Error, Equatable, CustomStringConvertible {
    case unsupported
    case unavailable(String)
    case invalidInput(String)
    case backend(String)

    public var description: String {
        switch self {
        case .unsupported: "text-to-speech is not supported on this platform"
        case .unavailable(let message): "speech service unavailable: \(message)"
        case .invalidInput(let message): "invalid speech input: \(message)"
        case .backend(let message): "speech backend error: \(message)"
        }
    }
}

/// Ranges address UTF-8 bytes of the original, unescaped utterance.
public enum SpeechEvent: Sendable, Equatable {
    case voicesChanged
    case started(id: UtteranceID)
    case word(id: UtteranceID, byteRange: Range<Int>)
    case sentence(id: UtteranceID, byteRange: Range<Int>)
    case paused(id: UtteranceID)
    case resumed(id: UtteranceID)
    case finished(id: UtteranceID)
    case cancelled(id: UtteranceID)
    case failed(id: UtteranceID, error: SpeechError)

    var isBoundary: Bool {
        switch self {
        case .word, .sentence: true
        default: false
        }
    }
}

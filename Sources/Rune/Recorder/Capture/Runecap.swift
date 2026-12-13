import Foundation

/// A bounded, privacy-filtered diagnostic recording interoperable with Rust Rune's
/// .runecap v1. It describes the geometry observed by Rewind, not an input macro.
public struct Runecap: Sendable, Equatable {
    public static let magic: [UInt8] = Array("RUNECAP\0".utf8)
    public static let version: UInt16 = 1
    public static let headerLength = 68
    public static let minBytes = 512
    public static let defaultMaxBytes = 512 * 1024
    public static let maxDecodeBytes = 16 * 1024 * 1024
    public static let maxFrames = 16_384
    public static let maxElements = 32_768
    public static let maxSemanticNodes = 32_768
    public static let maxSemanticDeltas = 256
    public static let maxIntervals = 1_024
    public static let maxPerfObservations = 256
    public static let maxObservedEvents = 512
    public static let maxUnsupportedFeatures = 128
    public static let maxIDTableEntries = 65_536
    public static let idleGapThresholdMS: Float = 500

    public var schemaVersion: UInt16 = Self.version
    public var captureKind = "observed_diagnostic"
    public var exactReplaySupported = false
    public var identity = Identity()
    public var privacy = PrivacyReport()
    public var coverage = Coverage()
    public var truncation = Truncation()
    public var timelineElements: [TimelineElement] = []
    public var timelineFrames: [TimelineFrame] = []
    public var semantic = SemanticSnapshot()
    public var semanticDeltas: [SemanticDelta] = []
    public var frameIntervals: [FrameInterval] = []
    public var surfaceCounts: SurfaceCounts?
    public var perfObservations: [PerfObservation] = []
    public var observedEvents: [ObservedEvent] = []
    public var unsupportedFeatures: [UnsupportedFeature] = []

    public init() {}

    public struct Header: Sendable, Equatable {
        public let version: UInt16
        public let flags: UInt16
        public let payloadLength: UInt32
        public let frameCount: UInt32
        public let elementCount: UInt32
        public let semanticNodeCount: UInt32
        public let semanticDeltaCount: UInt32
        public let blake3: [UInt8]
        public var isPrivacyStrict: Bool { flags & 1 != 0 }
        public var isTruncated: Bool { flags & 2 != 0 }
    }

    public enum PrivacyPolicy: Sendable, Equatable {
        case strict
        case allowlist(keys: [String])

        /// Match equality to the byte-exact visibility rule used for ingestion.
        /// A different Unicode spelling can expose a different set of keys.
        public static func == (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case (.strict, .strict): return true
            case (.allowlist(let a), .allowlist(let b)):
                return a.elementsEqual(b, by: TextUTF8Key.equalBytes)
            default: return false
            }
        }

        public var isStrict: Bool {
            if case .allowlist(let keys) = self { return keys.isEmpty }
            return true
        }

        public var mode: String { isStrict ? "strict_allowlist" : "explicit_key_allowlist" }

        public func allowsKey(_ key: String) -> Bool {
            guard case .allowlist(let keys) = self else { return false }
            // Match upstream by exact UTF-8 bytes, including the normalization form.
            return keys.contains { TextUTF8Key.equalBytes($0, key) }
        }

        public func filterName(secure: Bool, traceName: String?, key: String?) -> (name: String?, omitted: Bool) {
            guard !secure else { return (nil, traceName != nil || key != nil) }
            if let traceName, !traceName.isEmpty { return (traceName, false) }
            if let key, !key.isEmpty { return allowsKey(key) ? (key, false) : (nil, true) }
            return (nil, false)
        }
    }

    public struct Options: Sendable, Equatable {
        public var maxBytes: Int
        public var privacy: PrivacyPolicy
        public var buildID: String?
        public var windowLabel: String?
        public var extraUnsupported: [String]

        public init(maxBytes: Int = Runecap.defaultMaxBytes, privacy: PrivacyPolicy = .strict,
                    buildID: String? = nil, windowLabel: String? = nil, extraUnsupported: [String] = []) {
            self.maxBytes = maxBytes
            self.privacy = privacy
            self.buildID = buildID
            self.windowLabel = windowLabel
            self.extraUnsupported = extraUnsupported
        }
    }

    public struct OmittedInputs: Sendable, Equatable {
        public var imeTextEvents: UInt64 = 0
        public var keyEvents: UInt64 = 0
        public var secureEvents: UInt64 = 0
        public var unmarkedKeys: UInt64 = 0
        public var secureNodes: UInt64 = 0
        public var externalPayloads: UInt64 = 0
        public init() {}
    }

    public struct PrivacyReport: Sendable, Equatable {
        public var mode = "strict_allowlist"
        public var rawTextExcluded = true
        public var dynamicKeysExcluded = true
        public var secureInputExcluded = true
        public var imeTextEventsExcluded = true
        public var externalEffectsExcluded = true
        public var omitted = OmittedInputs()
        public var isStrict: Bool {
            mode == "strict_allowlist" && rawTextExcluded && dynamicKeysExcluded &&
                secureInputExcluded && imeTextEventsExcluded && externalEffectsExcluded
        }
        public init() {}
    }

    public struct Identity: Sendable, Equatable {
        public var runeVersion = ""
        public var targetOS = ""
        public var targetArch = ""
        public var viewportPt: SIMD2<Float> = .zero
        public var deviceScale: Float = 1
        public var darkSystem = false
        public var reducedMotion = false
        public var commitRevision: UInt64 = 0
        public var presentedFrame: UInt64 = 0
        public var windowLabel: String?
        public var buildID: String?
        public init() {}
    }

    public struct SurfaceCounts: Sendable, Equatable {
        public var redraws: UInt64 = 0
        public var unpaced: UInt64 = 0
        public var presents: UInt64 = 0
        public var skipped: UInt64 = 0
        public var occluded: UInt64 = 0
        public var timeouts: UInt64 = 0
        public var outdated: UInt64 = 0
        public var configures: UInt64 = 0
        public init() {}
    }

    public struct FrameInterval: Sendable, Equatable {
        public var frameIndex: UInt64
        public var dtMS: Float
        public init(frameIndex: UInt64, dtMS: Float) {
            self.frameIndex = frameIndex
            self.dtMS = dtMS
        }
    }

    public struct PerfObservation: Sendable, Equatable {
        public var frameIndex: UInt32
        public var kind: String
        public var valueMS: Float?
        public var detailCode: String
        public init(frameIndex: UInt32, kind: String, valueMS: Float? = nil, detailCode: String = "") {
            self.frameIndex = frameIndex
            self.kind = kind
            self.valueMS = valueMS
            self.detailCode = detailCode
        }
    }

    public enum EventKind: Sendable, Equatable {
        case pointerButton(pressed: Bool)
        case pointerMove, wheel, touch, gesture
        case focused(Bool), occluded(Bool)
        case resized(width: UInt32, height: UInt32)
        case scaleFactorChanged(scaleQ: UInt32)
        case closeRequested
    }

    public struct ObservedEvent: Sendable, Equatable {
        public var frameIndex: UInt32
        public var kind: EventKind
        public init(frameIndex: UInt32, kind: EventKind) {
            self.frameIndex = frameIndex
            self.kind = kind
        }
    }

    public struct UnsupportedFeature: Sendable, Equatable {
        public var feature: String
        public var count: UInt32
        public var sampleCaptureID: UInt32?
        public init(feature: String, count: UInt32 = 1, sampleCaptureID: UInt32? = nil) {
            self.feature = feature
            self.count = count
            self.sampleCaptureID = sampleCaptureID
        }
    }

    public struct Coverage: Sendable, Equatable {
        public var observedFrames: UInt64 = 0
        public var retainedFrames: UInt32 = 0
        public var droppedOldestFrames: UInt64 = 0
        public var observedWindowSecs: Double = 0
        public var retainedWindowSecs: Double = 0
        public var observedElements: UInt64 = 0
        public var retainedElements: UInt32 = 0
        public var observedSemanticNodes: UInt64 = 0
        public var retainedSemanticNodes: UInt32 = 0
        public var droppedSemanticNodes: UInt64 = 0
        public var observedSemanticDeltas: UInt64 = 0
        public var retainedSemanticDeltas: UInt32 = 0
        public var droppedSemanticDeltas: UInt64 = 0
        public var observedIntervals: UInt64 = 0
        public var retainedIntervals: UInt32 = 0
        public var droppedIntervals: UInt64 = 0
        public var observedPerfObservations: UInt64 = 0
        public var retainedPerfObservations: UInt32 = 0
        public var droppedPerfObservations: UInt64 = 0
        public var observedEvents: UInt64 = 0
        public var retainedEvents: UInt32 = 0
        public var droppedEvents: UInt64 = 0
        public init() {}
    }

    public enum TruncationReason: String, Sendable, Equatable {
        case rewindRingEvicted = "rewind_ring_evicted"
        case timelineBudget = "timeline_budget"
        case intervalsBudget = "intervals_budget"
        case perfObservationsBudget = "perf_observations_budget"
        case eventsBudget = "events_budget"
        case semanticDeltasBudget = "semantic_deltas_budget"
        case semanticNodesBudget = "semantic_nodes_budget"
    }

    public struct Truncation: Sendable, Equatable {
        public var truncated = false
        public var byteBudget = 0
        public var encodedBytes = 0
        public var reasons: [TruncationReason] = []
        public init() {}

        mutating func mark(_ reason: TruncationReason) {
            truncated = true
            if !reasons.contains(reason) { reasons.append(reason) }
        }
    }
}

public enum RunecapError: Error, Sendable, Equatable, CustomStringConvertible {
    case budgetTooSmall(required: Int, limit: Int)
    case truncatedHeader(actual: Int)
    case badMagic
    case unsupportedVersion(UInt16)
    case unknownFlags(UInt16)
    case nonZeroReserved(UInt32)
    case payloadTooLarge(size: Int, limit: Int)
    case countOutOfBounds(field: String, count: UInt32, max: Int)
    case payloadLengthMismatch(declared: Int, actual: Int)
    case checksumMismatch
    case headerCountMismatch(field: String, header: UInt32, actual: Int)
    case headerFlagMismatch(String)
    case invalidPayload(String)

    public var description: String {
        switch self {
        case .budgetTooSmall(let required, let limit): "Capture requires \(required) bytes, limit \(limit)"
        case .truncatedHeader(let actual): "Truncated .runecap header (\(actual) of \(Runecap.headerLength) bytes)"
        case .badMagic: "Invalid .runecap magic"
        case .unsupportedVersion(let version): "Unsupported .runecap version \(version)"
        case .unknownFlags(let flags): "Unknown .runecap flags \(flags)"
        case .nonZeroReserved(let word): "Nonzero reserved word \(word)"
        case .payloadTooLarge(let size, let limit): "Capture size \(size) exceeds limit \(limit)"
        case .countOutOfBounds(let field, let n, let max): "\(field) count \(n) exceeds limit \(max)"
        case .payloadLengthMismatch(let n, let actual): "Header declares \(n) bytes, payload has \(actual)"
        case .checksumMismatch: "Invalid .runecap BLAKE3 checksum"
        case .headerCountMismatch(let field, let n, let actual): "\(field) mismatch (\(n) in header, \(actual) in payload)"
        case .headerFlagMismatch(let flag): "Header flag \(flag) does not match payload"
        case .invalidPayload(let detail): "Invalid .runecap payload (\(detail))"
        }
    }
}

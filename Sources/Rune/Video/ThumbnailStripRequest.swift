import Foundation

public struct StripScopeId: Sendable, Hashable, ExpressibleByIntegerLiteral {
    public let rawValue: UInt64
    public init(_ value: UInt64) { rawValue = value }
    public init(integerLiteral value: UInt64) { rawValue = value }
}

/// A token holds generation counters independently of the pool. An in-flight decoder may
/// continue polling after the application releases its final pool or batch handle.
internal final class StripGeneration: @unchecked Sendable {
    private let lock = NSLock()
    private var generation: UInt64 = 0
    var current: UInt64 { lock.withLock { generation } }
    @discardableResult
    func advance() -> UInt64 {
        lock.withLock {
            generation &+= 1
            return generation
        }
    }
}

public final class StripCancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private let global: (StripGeneration, UInt64)?
    private let scope: (StripGeneration, UInt64)?

    internal init(global: (StripGeneration, UInt64)?, scope: (StripGeneration, UInt64)?) {
        self.global = global
        self.scope = scope
    }
    public static func newDetached() -> StripCancelToken { .init(global: nil, scope: nil) }
    public func cancel() { lock.withLock { cancelled = true } }
    public var isCancelled: Bool {
        if lock.withLock({ cancelled }) { return true }
        if let (counter, expected) = global, counter.current != expected { return true }
        if let (counter, expected) = scope, counter.current != expected { return true }
        return false
    }
}

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public enum ThumbnailSlotState: Sendable {
    case pending, cancelled
    case preview(ThumbnailSample)
    case ready(ThumbnailSample)
    case failed(ThumbnailStripError)

    public var isPending: Bool { if case .pending = self { true } else { false } }
    public var isPreview: Bool { if case .preview = self { true } else { false } }
    public var isReady: Bool { if case .ready = self { true } else { false } }
    public var isSettled: Bool { !isPending && !isPreview }

    public var sample: ThumbnailSample? {
        switch self {
        case .preview(let sample), .ready(let sample): sample
        default: nil
        }
    }
    public var exactSample: ThumbnailSample? { if case .ready(let sample) = self { sample } else { nil } }
    public var error: ThumbnailStripError? { if case .failed(let error) = self { error } else { nil } }
}

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public enum StripSampleEvent: Sendable {
    case preview(slot: Int, sample: ThumbnailSample)
    case ready(slot: Int, sample: ThumbnailSample)
    case failed(slot: Int, error: ThumbnailStripError)
    case cancelled(slot: Int)
    case batchFinished(generation: UInt64, ready: Int, failed: Int, cancelled: Int)
}

/// Initial cache hits are delivered by the caller. Subsequent events arrive on the decode
/// worker. Failure of a presentation callback does not abort the rest of a batch.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public typealias StripSampleCallback = @Sendable (StripSampleEvent) throws -> Void

public struct StripBatchStats: Sendable, Equatable {
    public internal(set) var totalSlots = 0
    public internal(set) var cacheHits = 0
    public internal(set) var previewHits = 0
    public internal(set) var gopBatchesPlanned = 0
    public internal(set) var gopBatchesDecoded = 0
    public internal(set) var seeksSaved = 0
    public internal(set) var framesDecoded = 0
    public internal(set) var previewsDelivered = 0
    public internal(set) var cancelled = false
}

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public struct ThumbnailStripRequest: Sendable {
    public let assetId: ThumbnailAssetId
    public private(set) var timestamps: [RationalTime] = []
    public private(set) var sizeSpec = ThumbnailSizeSpec()
    public private(set) var scope: StripScopeId?
    public private(set) var replacesScope = false
    public private(set) var progressive: Bool?
    public private(set) var priority: UInt32 = 0
    public private(set) var viewportCenter: RationalTime?
    internal private(set) var onSample: StripSampleCallback?
    internal private(set) var waker: Waker?

    public init(_ assetId: ThumbnailAssetId) { self.assetId = assetId }
    public static func new(_ assetId: ThumbnailAssetId) -> Self { .init(assetId) }

    private func updating(_ body: (inout Self) -> Void) -> Self {
        var copy = self
        body(&copy)
        return copy
    }

    public func timestamps(_ times: [RationalTime]) -> Self { updating { $0.timestamps.append(contentsOf: times) } }
    public func at(_ pts: RationalTime) -> Self { updating { $0.timestamps.append(pts) } }
    public func timestampsSecs(_ seconds: [Double]) -> Self { timestamps(seconds.map(Self.time)) }
    public func atSecs(_ seconds: Double) -> Self { at(Self.time(seconds)) }
    public func sizeSpec(_ spec: ThumbnailSizeSpec) -> Self { updating { $0.sizeSpec = spec } }
    public func maxSize(_ side: UInt32) -> Self { sizeSpec(.fitSquare(side)) }
    public func scope(_ scope: StripScopeId) -> Self { updating { $0.scope = scope; $0.replacesScope = false } }
    public func replaceScope(_ scope: StripScopeId) -> Self { updating { $0.scope = scope; $0.replacesScope = true } }
    public func progressive(_ enabled: Bool) -> Self { updating { $0.progressive = enabled } }
    public func priority(_ priority: UInt32) -> Self { updating { $0.priority = priority } }
    public func viewportCenter(_ center: RationalTime) -> Self { updating { $0.viewportCenter = center } }
    public func onSample(_ callback: @escaping StripSampleCallback) -> Self { updating { $0.onSample = callback } }
    public func waker(_ waker: Waker?) -> Self { updating { $0.waker = waker } }

    private static func time(_ seconds: Double) -> RationalTime {
        let micros = (seconds * 1_000_000).rounded()
        guard seconds >= 0, let value = Int64(exactly: micros) else { return RationalTime(-1, 1)! }
        return RationalTime(Int128(value), 1_000_000)!
    }
}

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public struct ThumbnailPoolConfig: Sendable, Hashable {
    public var maxWorkers: Int
    public var cacheBudget: ThumbnailCacheBudget
    public var maxIdleDecoders: Int
    public var progressiveKeyframes: Bool
    public var fallbackGopWindow: RationalTime

    public init(maxWorkers: Int = 4, cacheBudget: ThumbnailCacheBudget = .init(), maxIdleDecoders: Int = 8,
                progressiveKeyframes: Bool = true, fallbackGopWindow: RationalTime = DEFAULT_FALLBACK_GOP_WINDOW) {
        self.maxWorkers = max(1, maxWorkers)
        self.cacheBudget = cacheBudget
        self.maxIdleDecoders = max(0, maxIdleDecoders)
        self.progressiveKeyframes = progressiveKeyframes
        self.fallbackGopWindow = fallbackGopWindow
    }

    public func withMaxWorkers(_ count: Int) -> Self { var c = self; c.maxWorkers = max(1, count); return c }
    public func withCacheBudget(_ budget: ThumbnailCacheBudget) -> Self { var c = self; c.cacheBudget = budget; return c }
    public func withMaxIdleDecoders(_ count: Int) -> Self { var c = self; c.maxIdleDecoders = max(0, count); return c }
    public func withProgressiveKeyframes(_ enabled: Bool) -> Self {
        var config = self
        config.progressiveKeyframes = enabled
        return config
    }
    public func withFallbackGopWindow(_ duration: RationalTime) -> Self {
        var config = self
        config.fallbackGopWindow = duration
        return config
    }
}

public struct ThumbnailPoolStats: Sendable, Equatable {
    public internal(set) var activeWorkers = 0
    public internal(set) var queuedBatches = 0
    public internal(set) var idleDecoders = 0
    public internal(set) var globalGeneration: UInt64 = 0
    public internal(set) var totalBatchesSubmitted: UInt64 = 0
    public internal(set) var totalBatchesCompleted: UInt64 = 0
    public internal(set) var totalBatchesCancelled: UInt64 = 0
    public internal(set) var totalGopBatchesExecuted: UInt64 = 0
    public internal(set) var totalSeeksSaved: UInt64 = 0
    public internal(set) var cache = ThumbnailCacheStats()
}

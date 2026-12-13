// rune-image/src/lottie/handle.rs and config.rs
import Foundation

public typealias LottieId = ImageId

public struct LottieCacheConfig: Sendable, Hashable {
    public var maxEntries: Int
    public var maxBytes: Int
    public var limits: DotLottieLimits
    public var imageLimits: ImageLimits
    public var urlPolicy: LottieUrlPolicy

    public init(maxEntries: Int = 64, maxBytes: Int = 32 * 1024 * 1024,
                limits: DotLottieLimits = .init(),
                imageLimits: ImageLimits = .init(maxSide: 2048, maxPixels: 2048 * 2048,
                                                 maxAlloc: 16 * 1024 * 1024, streamAnimationsOver: nil),
                urlPolicy: LottieUrlPolicy = .strict()) {
        self.maxEntries = maxEntries
        self.maxBytes = maxBytes
        self.limits = limits
        self.imageLimits = imageLimits
        self.urlPolicy = urlPolicy
    }
}

public struct LottieCacheStats: Sendable, Equatable {
    public let liveEntries, lruEntries, lruBytes: Int
    public let hits, misses, evictions: UInt64
}

public enum LottieStatus: Sendable {
    case pending
    case ready(LottieAnimation)
    case error(LottieError)
}

struct LoadedLottie: Sendable {
    var animation: LottieAnimation
    var images: [(String, CachedImage)]
    var estimatedBytes: Int
}

/// The cache and callers share one handle. Workers keep only weak references
/// so dropping the last caller cancels a pending load, including a web fetch.
public final class Lottie: @unchecked Sendable {
    public let id: LottieId
    public let sourceUrl: String?
    public let animationId: String?

    private let condition = NSCondition()
    private var result: Result<LoadedLottie, LottieError>?
    #if os(WASI)
    var fetchId: UInt32 = 0
    deinit {
        if fetchId != 0 { BrowserLottieLoader.cancel(fetchId) }
    }
    #endif

    init(id: LottieId, sourceUrl: String?, animationId: String?, error: LottieError? = nil) {
        self.id = id
        self.sourceUrl = sourceUrl
        self.animationId = animationId
        self.result = error.map(Result.failure)
    }

    /// Publish the LRU update before waiters can observe a successful load.
    /// Drop the worker's temporary strong reference before waking a waiter
    /// that may immediately trim the unmounted entries.
    static func finish(_ handle: consuming Lottie?,
                       _ outcome: Result<LoadedLottie, LottieError>, cache: LottieCache?) -> Bool {
        guard let signal = handle?.condition else { return false }
        signal.lock()
        defer { signal.unlock() }
        guard handle?.result == nil else { return false }
        if case .success(let loaded) = outcome, let owner = handle {
            cache?.retain(owner, loaded: loaded)
        }
        handle?.result = outcome
        _ = consume handle
        signal.broadcast()
        return true
    }

    private var snapshot: Result<LoadedLottie, LottieError>? {
        condition.lock()
        defer { condition.unlock() }
        return result
    }
    private var loaded: LoadedLottie? { try? snapshot?.get() }
    public var isReady: Bool { snapshot != nil }
    public var isPending: Bool { snapshot == nil }
    public var status: LottieStatus {
        switch snapshot {
        case nil: .pending
        case .success(let value): .ready(value.animation)
        case .failure(let error): .error(error)
        }
    }
    public var animation: LottieAnimation? { loaded?.animation }
    public func control() -> LottieControl? { animation.map { LottieControl($0) } }
    public var error: LottieError? {
        if case .failure(let error) = snapshot { return error }
        return nil
    }
    public var images: [(String, CachedImage)] { loaded?.images ?? [] }
    public func image(_ assetId: String) -> CachedImage? { images.first { $0.0 == assetId }?.1 }
    public var estimatedBytes: Int { loaded?.estimatedBytes ?? 0 }

    public func wait() throws(LottieError) -> LottieAnimation {
        condition.lock()
        defer { condition.unlock() }
        #if os(WASI)
        guard let result else {
            throw .io("Lottie.wait cannot block on web before load finishes. Use isReady and the cache waker")
        }
        return try result.get().animation
        #else
        while result == nil { condition.wait() }
        return try result!.get().animation
        #endif
    }
}

// rune-image/src/lottie/cache.rs
import Foundation
import RunePerf

/// Single-flight parsing with weak lookup for mounted handles and a bounded
/// strong LRU for detached animations. An evicted mount stays usable.
public final class LottieCache: @unchecked Sendable {
    private struct WeakHandle {
        weak var value: Lottie?
    }
    private final class Slot {
        var handle: Lottie
        let bytes: Int
        let gaugeBytes: Int
        var lastUsed: UInt64
        var unmounted: Bool { isKnownUniquelyReferenced(&handle) }

        init(_ handle: Lottie, loaded: LoadedLottie, lastUsed: UInt64) {
            self.handle = handle
            bytes = loaded.estimatedBytes
            gaugeBytes = loaded.animation.estimatedBytes
            self.lastUsed = lastUsed
        }
    }

    private static let gauge = MemoryGauge.heap("rune.image.lottie")
    private let lease = MemoryLease.empty(gauge: LottieCache.gauge)
    private let lock = NSLock()
    private var handles: [LottieId: WeakHandle] = [:]
    private var slots: [LottieId: Slot] = [:]
    private var bytes = 0
    private var animationBytes = 0
    private var tick: UInt64 = 0
    private var hits: UInt64 = 0
    private var misses: UInt64 = 0
    private var evictions: UInt64 = 0
    private var inserts = 0
    private var maxEntries, maxBytes: Int

    let config: LottieCacheConfig
    let wake: @Sendable () -> Void
    public let imageCache: ImageCache

    public init(wake: @escaping @Sendable () -> Void = {}, images: ImageCache? = nil,
                config: LottieCacheConfig = .init()) {
        self.config = config
        self.wake = wake
        imageCache = images ?? ImageCache(wake: wake)
        maxBytes = max(0, config.maxBytes)
        maxEntries = max(0, config.maxEntries)
    }

    public var stats: LottieCacheStats {
        lock.withLock {
            .init(liveEntries: handles.values.lazy.filter { $0.value != nil }.count, lruEntries: slots.count,
                  lruBytes: bytes, hits: hits, misses: misses, evictions: evictions)
        }
    }
    public var len: Int { lock.withLock { slots.count } }
    public var isEmpty: Bool { len == 0 }
    public var cachedBytes: Int { lock.withLock { bytes } }
    var gaugeBytes: Int { Int(lease.bytes) }
    var weakMapLen: Int { lock.withLock { handles.count } }

    public func setBudget(maxEntries: Int, maxBytes: Int) {
        lock.withLock {
            self.maxEntries = max(0, maxEntries)
            self.maxBytes = max(0, maxBytes)
            enforceBudget()
        }
    }

    @discardableResult
    public func evict(_ id: LottieId) -> Bool {
        lock.withLock {
            let removed = removeSlot(id)
            lease.set(Int64(animationBytes))
            return handles.removeValue(forKey: id) != nil || removed
        }
    }

    public func clear() {
        lock.withLock {
            slots.removeAll()
            handles.removeAll()
            bytes = 0
            animationBytes = 0
            inserts = 0
            lease.set(0)
        }
    }

    /// Drop all unmounted entries. The stale weak keys are swept at the same time.
    public func rest() { trimUnused(to: 0) }
    public func trimUnused() { trimUnused(to: 4 * 1024 * 1024) }

    func trimUnused(to budget: Int) {
        lock.withLock {
            let free = slots.compactMap { key, slot -> (LottieId, Int, UInt64)? in
                slot.unmounted ? (key, slot.bytes, slot.lastUsed) : nil
            }
            var unused = free.reduce(0) { $0 + $1.1 }
            for (key, cost, _) in free.sorted(by: { $0.2 < $1.2 }) {
                guard unused > budget || budget == 0 else { break }
                if removeSlot(key) {
                    unused -= cost
                    evictions &+= 1
                }
            }
            if budget == 0 || slots.capacity > max(64, 4 * slots.count) {
                slots = Dictionary(uniqueKeysWithValues: slots.map { ($0.key, $0.value) })
            }
            sweep()
            lease.set(Int64(animationBytes))
        }
    }

    private func sweep() {
        handles = handles.filter { $0.value.value != nil }
        inserts = 0
    }

    @discardableResult
    private func removeSlot(_ id: LottieId) -> Bool {
        guard let slot = slots.removeValue(forKey: id) else { return false }
        bytes -= slot.bytes
        animationBytes -= slot.gaugeBytes
        return true
    }

    private func enforceBudget(protecting id: LottieId? = nil) {
        while slots.count > maxEntries || bytes > maxBytes {
            guard let victim = slots.lazy.filter({ $0.key != id })
                    .min(by: { $0.value.lastUsed < $1.value.lastUsed })?.key else { break }
            removeSlot(victim)
            evictions &+= 1
        }
        lease.set(Int64(animationBytes))
    }

    /// A job finishing after clear/evict may still complete its caller's handle,
    /// but cannot displace a more recent load under the same key.
    func retain(_ handle: Lottie, loaded: LoadedLottie) {
        lock.withLock {
            guard handles[handle.id]?.value === handle, maxEntries > 0, maxBytes > 0,
                  loaded.estimatedBytes <= maxBytes else { return }
            tick &+= 1
            let slot = Slot(handle, loaded: loaded, lastUsed: tick)
            slots[handle.id] = slot
            bytes += slot.bytes
            animationBytes += slot.gaugeBytes
            enforceBudget(protecting: handle.id)
        }
    }

    func dispatch(_ id: LottieId, sourceUrl: String? = nil, animationId: String?,
                  limits: DotLottieLimits, input: () -> LottieLoadInput) -> Lottie {
        let (handle, start) = lock.withLock { () -> (Lottie, Bool) in
            if let previous = handles[id]?.value {
                tick &+= 1
                slots[id]?.lastUsed = tick
                hits &+= 1
                return (previous, false)
            }
            misses &+= 1
            inserts += 1
            if inserts >= max(64, handles.count / 8) { sweep() }
            let handle = Lottie(id: id, sourceUrl: sourceUrl, animationId: animationId)
            handles[id] = WeakHandle(value: handle)
            return (handle, true)
        }
        if start {
            // Call lazy byte providers, decoders and wakers outside the cache lock.
            let job = LottieLoad(input: input(), animationId: animationId, limits: limits,
                                 imageLimits: config.imageLimits, images: imageCache)
            job.schedule(handle, cache: self, wake: wake)
        }
        return handle
    }
}

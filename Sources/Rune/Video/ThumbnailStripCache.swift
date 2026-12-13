import Foundation

/// Stable across processes and Swift's randomized hash seeds. Use a take-specific label if
/// two revisions of the same URL can appear in the strip cache at once.
public struct ThumbnailAssetId: Sendable, Hashable, ExpressibleByIntegerLiteral, CustomStringConvertible {
    public let rawValue: UInt64
    public init(_ id: UInt64) { rawValue = id }
    public init(integerLiteral id: UInt64) { rawValue = id }
    public static func fromStringHash(_ label: String) -> Self {
        var value: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in label.utf8 { value = (value ^ UInt64(byte)) &* 0x0100_0000_01b3 }
        return Self(value)
    }
    public var description: String { "asset:\(rawValue)" }
}

public enum ThumbnailQuality: UInt8, Sendable, Hashable {
    case keyframePreview, exact
    public var isExact: Bool { self == .exact }
    public var isPreview: Bool { self == .keyframePreview }
}

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public struct ThumbnailCacheKey: Sendable, Hashable {
    public let assetId: ThumbnailAssetId
    public let pts: RationalTime
    public let sizeSpec: ThumbnailSizeSpec
    public let quality: ThumbnailQuality

    public init(assetId: ThumbnailAssetId, pts: RationalTime, sizeSpec: ThumbnailSizeSpec, quality: ThumbnailQuality) {
        self.assetId = assetId
        self.pts = pts
        self.sizeSpec = sizeSpec
        self.quality = quality
    }

    public static func exact(_ assetId: ThumbnailAssetId, _ pts: RationalTime, _ spec: ThumbnailSizeSpec) -> Self {
        .init(assetId: assetId, pts: pts, sizeSpec: spec, quality: .exact)
    }

    public static func preview(_ assetId: ThumbnailAssetId, _ pts: RationalTime, _ spec: ThumbnailSizeSpec) -> Self {
        .init(assetId: assetId, pts: pts, sizeSpec: spec, quality: .keyframePreview)
    }
}

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public struct ThumbnailSample: Sendable {
    public let assetId: ThumbnailAssetId
    public let requestedPts: RationalTime
    public let actualPts: RationalTime
    public let frame: VideoFrame
    public let layout: ThumbnailLayout
    public let quality: ThumbnailQuality

    public init(assetId: ThumbnailAssetId, requestedPts: RationalTime, actualPts: RationalTime,
                frame: VideoFrame, layout: ThumbnailLayout, quality: ThumbnailQuality) {
        self.assetId = assetId
        self.requestedPts = requestedPts
        self.actualPts = actualPts
        self.frame = frame
        self.layout = layout
        self.quality = quality
    }

    public var memory: FrameMemory { frame.memory }
    public var byteSize: UInt64 { frame.byteSize }
    public var outputSize: SIMD2<UInt32> { layout.outputSize }
}

/// A zero byte limit leaves that dimension unconstrained. Set maxEntries to zero to disable storage.
public struct ThumbnailCacheBudget: Sendable, Hashable {
    public var maxEntries: Int
    public var maxBytes, maxGPUBytes, maxCPUBytes: UInt64

    public init(maxEntries: Int = 512, maxBytes: UInt64 = 64 * 1_024 * 1_024,
                maxGPUBytes: UInt64 = 0, maxCPUBytes: UInt64 = 0) {
        self.maxEntries = maxEntries
        self.maxBytes = maxBytes
        self.maxGPUBytes = maxGPUBytes
        self.maxCPUBytes = maxCPUBytes
    }

    public func withMaxEntries(_ count: Int) -> Self { var b = self; b.maxEntries = count; return b }
    public func withMaxBytes(_ bytes: UInt64) -> Self { var b = self; b.maxBytes = bytes; return b }
    public func withMaxGPUBytes(_ bytes: UInt64) -> Self { var b = self; b.maxGPUBytes = bytes; return b }
    public func withMaxCPUBytes(_ bytes: UInt64) -> Self { var b = self; b.maxCPUBytes = bytes; return b }

    fileprivate func allows(_ memory: FrameMemory) -> Bool {
        (maxBytes == 0 || memory.totalBytes <= maxBytes)
            && (maxGPUBytes == 0 || memory.gpuBytes <= maxGPUBytes)
            && (maxCPUBytes == 0 || memory.cpuBytes <= maxCPUBytes)
    }
}

public enum ThumbnailCacheInsert: Sendable, Equatable {
    case cached(evicted: Int)
    case rejectedOverBudget
}

public struct ThumbnailCacheStats: Sendable, Equatable {
    public fileprivate(set) var residentEntries = 0
    public fileprivate(set) var residentMemory = FrameMemory.zero
    public fileprivate(set) var hits: UInt64 = 0
    public fileprivate(set) var previewHits: UInt64 = 0
    public fileprivate(set) var misses: UInt64 = 0
    public fileprivate(set) var evictions: UInt64 = 0
    public fileprivate(set) var rejectedOverBudget: UInt64 = 0
}

/// A shared LRU of downscaled video frames. Dictionary entries form a doubly linked list
/// by key so both cache hits and eviction are constant time without retaining cycles.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public final class ThumbnailStripCache: @unchecked Sendable {
    private struct Entry {
        let sample: ThumbnailSample
        var previous: ThumbnailCacheKey?
        var next: ThumbnailCacheKey?
    }

    private let lock = NSLock()
    private var limit: ThumbnailCacheBudget
    private var entries: [ThumbnailCacheKey: Entry] = [:]
    private var oldest: ThumbnailCacheKey?
    private var newest: ThumbnailCacheKey?
    private var counters = ThumbnailCacheStats()
    private var cpu: UInt128 = 0
    private var gpu: UInt128 = 0

    public init(budget: ThumbnailCacheBudget = .init()) { limit = budget }
    public var budget: ThumbnailCacheBudget { lock.withLock { limit } }
    public var stats: ThumbnailCacheStats {
        lock.withLock {
            var snapshot = counters
            snapshot.residentEntries = entries.count
            snapshot.residentMemory = resident
            return snapshot
        }
    }

    private var resident: FrameMemory {
        .init(cpuBytes: UInt64(clamping: cpu), gpuBytes: UInt64(clamping: gpu))
    }

    private func unlink(_ entry: Entry) {
        if let previous = entry.previous { entries[previous]?.next = entry.next }
        else { oldest = entry.next }
        if let next = entry.next { entries[next]?.previous = entry.previous }
        else { newest = entry.previous }
    }

    private func append(_ key: ThumbnailCacheKey, sample: ThumbnailSample) {
        if let newest { entries[newest]?.next = key }
        else { oldest = key }
        entries[key] = Entry(sample: sample, previous: newest)
        newest = key
    }

    private func touch(_ key: ThumbnailCacheKey) -> ThumbnailSample? {
        guard let entry = entries[key] else { return nil }
        if key != newest {
            unlink(entry)
            append(key, sample: entry.sample)
        }
        if key.quality == .exact { counters.hits &+= 1 } else { counters.previewHits &+= 1 }
        return entry.sample
    }

    public func get(_ key: ThumbnailCacheKey) -> ThumbnailSample? {
        lock.withLock {
            if let value = touch(key) { return value }
            counters.misses &+= 1
            return nil
        }
    }

    public func getBest(
        _ assetId: ThumbnailAssetId, pts: RationalTime, sizeSpec: ThumbnailSizeSpec, allowPreview: Bool
    ) -> ThumbnailSample? {
        lock.withLock {
            if let exact = touch(.exact(assetId, pts, sizeSpec)) { return exact }
            if allowPreview, let preview = touch(.preview(assetId, pts, sizeSpec)) { return preview }
            counters.misses &+= 1
            return nil
        }
    }

    public func peek(_ key: ThumbnailCacheKey) -> ThumbnailSample? { lock.withLock { entries[key]?.sample } }
    public func contains(_ key: ThumbnailCacheKey) -> Bool { lock.withLock { entries[key] != nil } }

    /// Client release callbacks may reenter this cache. Keep retired samples alive until unlock.
    private func mutate<T>(_ body: (inout [ThumbnailSample]) -> T) -> T {
        var retired: [ThumbnailSample] = []
        let result = lock.withLock { body(&retired) }
        withExtendedLifetime(retired) {}
        return result
    }

    private func remove(_ key: ThumbnailCacheKey, retired: inout [ThumbnailSample]) {
        guard let entry = entries.removeValue(forKey: key) else { return }
        unlink(entry)
        cpu -= UInt128(entry.sample.memory.cpuBytes)
        gpu -= UInt128(entry.sample.memory.gpuBytes)
        retired.append(entry.sample)
    }

    private func trim(reserving memory: FrameMemory?, retired: inout [ThumbnailSample]) -> Int {
        var count = 0
        let allowedCount = max(0, limit.maxEntries) - (memory == nil ? 0 : 1)
        while let victim = oldest,
              entries.count > allowedCount || !limit.allows(resident.saturatingAdd(memory ?? .zero)) {
            remove(victim, retired: &retired)
            count += 1
        }
        counters.evictions &+= UInt64(count)
        return count
    }

    @discardableResult
    public func setBudget(_ budget: ThumbnailCacheBudget) -> Int {
        mutate { retired in
            limit = budget
            return trim(reserving: nil, retired: &retired)
        }
    }

    @discardableResult
    public func insert(_ key: ThumbnailCacheKey, sample: ThumbnailSample) -> ThumbnailCacheInsert {
        mutate { retired in
            let memory = sample.memory
            guard limit.maxEntries > 0, limit.allows(memory) else {
                counters.rejectedOverBudget &+= 1
                return .rejectedOverBudget
            }
            remove(key, retired: &retired)
            if key.quality == .exact {
                remove(.preview(key.assetId, key.pts, key.sizeSpec), retired: &retired)
            }
            let count = trim(reserving: memory, retired: &retired)
            append(key, sample: sample)
            cpu += UInt128(memory.cpuBytes)
            gpu += UInt128(memory.gpuBytes)
            return .cached(evicted: count)
        }
    }

    @discardableResult
    public func evictAsset(_ assetId: ThumbnailAssetId) -> Int {
        mutate { retired in
            let keys = entries.keys.filter { $0.assetId == assetId }
            for key in keys { remove(key, retired: &retired) }
            counters.evictions &+= UInt64(keys.count)
            return keys.count
        }
    }

    @discardableResult
    public func clear() -> Int {
        mutate { retired in
            retired = entries.values.map(\.sample)
            entries.removeAll()
            newest = nil
            oldest = nil
            cpu = 0
            gpu = 0
            return retired.count
        }
    }
}

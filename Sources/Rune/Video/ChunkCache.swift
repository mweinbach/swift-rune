import Foundation

public let MIN_CHUNK_SIZE = 64
public let DEFAULT_CHUNK_SIZE = 256 * 1024
public let MAX_CHUNK_SIZE = 16 * 1024 * 1024
public let DEFAULT_MAX_MEMORY_BYTES = 32 * 1024 * 1024
public let DEFAULT_MAX_CHUNKS = 256
public let DEFAULT_MAX_DISK_BYTES: UInt64 = 128 * 1024 * 1024

public struct ChunkCacheConfig: Sendable, Equatable {
    public var chunkSize: Int
    public var maxMemoryBytes: Int
    public var maxChunks: Int
    public var diskCacheDir: URL?
    public var maxDiskBytes: UInt64
    public var staleWhileOffline: Bool

    public init(
        chunkSize: Int = DEFAULT_CHUNK_SIZE, maxMemoryBytes: Int = DEFAULT_MAX_MEMORY_BYTES,
        maxChunks: Int = DEFAULT_MAX_CHUNKS, diskCacheDir: URL? = nil,
        maxDiskBytes: UInt64 = DEFAULT_MAX_DISK_BYTES, staleWhileOffline: Bool = true
    ) {
        self.chunkSize = chunkSize
        self.maxMemoryBytes = maxMemoryBytes
        self.maxChunks = maxChunks
        self.diskCacheDir = diskCacheDir
        self.maxDiskBytes = maxDiskBytes
        self.staleWhileOffline = staleWhileOffline
    }

    public func validate() throws {
        guard (MIN_CHUNK_SIZE...MAX_CHUNK_SIZE).contains(chunkSize),
              (chunkSize...(512 * 1024 * 1024)).contains(maxMemoryBytes),
              (1...16_384).contains(maxChunks),
              diskCacheDir == nil || maxDiskBytes >= UInt64(chunkSize) else { throw RemoteError.invalidConfig }
    }
}

public struct ChunkCacheStats: Sendable, Equatable {
    public internal(set) var memoryBytes = 0
    public internal(set) var memoryChunks = 0
    public internal(set) var diskBytes: UInt64 = 0
    public internal(set) var diskChunks = 0
    public internal(set) var memoryHits = 0
    public internal(set) var diskHits = 0
    public internal(set) var misses = 0
    public internal(set) var evictions = 0
    public internal(set) var diskEvictions = 0
    public internal(set) var invalidations = 0

    public var totalHits: Int { memoryHits + min(Int.max - memoryHits, diskHits) }
    public var hitRate: Double {
        let all = Double(totalHits) + Double(misses)
        return all == 0 ? 0 : Double(totalHits) / all
    }
    public internal(set) var hits: Int {
        get { totalHits }
        set { memoryHits = max(0, newValue - diskHits) }
    }
    public internal(set) var chunks: Int {
        get { memoryChunks }
        set { memoryChunks = newValue }
    }

    public init() {}
}

public enum ChunkInsertOutcome: Sendable, Equatable {
    case inserted, replaced, tooLarge
}

/// Index-linked LRU. Keys are chunk numbers, so touch, replace and eviction
/// stay constant-time without retaining a chain of reference-counted objects.
internal struct ChunkLRU<Value> {
    private struct Entry {
        var value: Value
        var older: UInt64?
        var newer: UInt64?
    }

    private var entries: [UInt64: Entry] = [:]
    private var oldest: UInt64?
    private var newest: UInt64?

    var count: Int { entries.count }
    func contains(_ index: UInt64) -> Bool { entries[index] != nil }

    mutating func remove(_ index: UInt64) -> Value? {
        guard let entry = entries.removeValue(forKey: index) else { return nil }
        if let older = entry.older { entries[older]?.newer = entry.newer }
        else { oldest = entry.newer }
        if let newer = entry.newer { entries[newer]?.older = entry.older }
        else { newest = entry.older }
        return entry.value
    }

    mutating func popOldest() -> (UInt64, Value)? {
        guard let index = oldest, let value = remove(index) else { return nil }
        return (index, value)
    }

    mutating func touch(_ index: UInt64) -> Value? {
        if index == newest { return entries[index]?.value }
        guard let item = remove(index) else { return nil }
        append(index, item)
        return item
    }

    mutating func append(_ index: UInt64, _ value: Value) {
        if let newest { entries[newest]?.newer = index }
        else { oldest = index }
        entries[index] = Entry(value: value, older: newest, newer: nil)
        newest = index
    }
}

/// Two-tier random-access chunk storage. A disk hit promotes its buffer to
/// memory, where it shares the same eviction budgets as an origin response.
public final class ChunkCache: @unchecked Sendable {
    public let config: ChunkCacheConfig
    public var chunkSize: Int { config.chunkSize }
    private let lock = NSLock()
    private var memory = ChunkLRU<Data>()
    private let disk: RemoteDiskCache?
    private var counters = ChunkCacheStats()

    public init(config: ChunkCacheConfig = .init(), cacheKey: String) throws {
        try config.validate()
        self.config = config
        self.disk = try config.diskCacheDir.map {
            try RemoteDiskCache(directory: $0, key: cacheKey, maxBytes: config.maxDiskBytes)
        }
    }

    public func contains(_ index: UInt64) -> Bool {
        lock.withLock { memory.contains(index) || disk?.contains(index) == true }
    }

    public func containsInMemory(_ index: UInt64) -> Bool { lock.withLock { memory.contains(index) } }

    public var hasCachedChunks: Bool {
        lock.withLock { memory.count != 0 || (disk?.count ?? 0) != 0 }
    }

    public var stats: ChunkCacheStats {
        lock.withLock {
            var value = counters
            value.memoryChunks = memory.count
            value.diskChunks = disk?.count ?? 0
            value.diskBytes = disk?.bytes ?? 0
            value.diskEvictions = disk?.evictions ?? 0
            return value
        }
    }

    public func get(_ index: UInt64) -> Data? {
        lock.withLock {
            if let hit = memory.touch(index) {
                if counters.memoryHits < .max { counters.memoryHits += 1 }
                return hit
            }
            if let data = disk?.read(index) {
                if counters.diskHits < .max { counters.diskHits += 1 }
                _ = insertMemory(index, data: data)
                return data
            }
            if counters.misses < .max { counters.misses += 1 }
            return nil
        }
    }

    @discardableResult
    public func insert(_ index: UInt64, data: Data) -> ChunkInsertOutcome {
        lock.withLock {
            guard data.count <= config.maxMemoryBytes else { return .tooLarge }
            // Replacing a promoted entry must not leave a stale copy on disk.
            disk?.discard(index)
            // Slices of a larger response must not keep that entire allocation.
            let independent = data.withUnsafeBytes { Data($0) }
            return insertMemory(index, data: independent)
        }
    }

    public func invalidateAll() {
        lock.withLock {
            memory = ChunkLRU()
            disk?.clear()
            counters.memoryBytes = 0
            if counters.invalidations < .max { counters.invalidations += 1 }
        }
    }

    private func insertMemory(_ index: UInt64, data: Data) -> ChunkInsertOutcome {
        let replaced = memory.remove(index)
        counters.memoryBytes -= replaced?.count ?? 0
        while counters.memoryBytes > config.maxMemoryBytes - data.count || memory.count >= config.maxChunks {
            guard let (evicted, bytes) = memory.popOldest() else { break }
            counters.memoryBytes -= bytes.count
            if counters.evictions < .max { counters.evictions += 1 }
            disk?.write(evicted, data: bytes)
        }
        memory.append(index, data)
        counters.memoryBytes += data.count
        return replaced == nil ? .inserted : .replaced
    }
}

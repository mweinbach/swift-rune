import Foundation
import Testing
@testable import Rune

@Suite("Bounded remote chunk cache and seek planner")
struct RemoteCacheTests {
    private func bytes(_ value: UInt8, _ count: Int = 64) -> Data { Data(repeating: value, count: count) }

    @Test func memoryLimitsAndLeastRecentEviction() throws {
        let config = ChunkCacheConfig(chunkSize: 64, maxMemoryBytes: 192, maxChunks: 10)
        let cache = try ChunkCache(config: config, cacheKey: "stream")
        #expect(cache.insert(0, data: bytes(1)) == .inserted)
        #expect(cache.insert(1, data: bytes(2)) == .inserted)
        #expect(cache.insert(2, data: bytes(3)) == .inserted)
        #expect(cache.get(0) == bytes(1))
        #expect(cache.insert(3, data: bytes(4)) == .inserted)
        #expect(cache.containsInMemory(0))
        #expect(!cache.containsInMemory(1))
        #expect(cache.containsInMemory(2) && cache.containsInMemory(3))
        let stats = cache.stats
        #expect(stats.memoryBytes == 192 && stats.memoryChunks == 3)
        #expect(stats.evictions == 1 && stats.memoryHits == 1)
        #expect(cache.insert(9, data: bytes(9, 256)) == .tooLarge)
        #expect(cache.stats.memoryBytes == 192)
        #expect(cache.insert(2, data: bytes(8, 32)) == .replaced)
        #expect(cache.stats.memoryBytes == 160)
        #expect(cache.get(8) == nil)
        #expect(cache.stats.hitRate == 0.5)
        cache.invalidateAll()
        #expect(cache.stats.memoryBytes == 0 && cache.stats.chunks == 0)
        #expect(cache.stats.invalidations == 1 && !cache.hasCachedChunks)
    }

    @Test func configLimits() throws {
        try ChunkCacheConfig().validate()
        for bad in [
            ChunkCacheConfig(chunkSize: 63), ChunkCacheConfig(chunkSize: 16 * 1024 * 1024 + 1),
            ChunkCacheConfig(maxMemoryBytes: 512 * 1024 * 1024 + 1),
            ChunkCacheConfig(maxChunks: 0), ChunkCacheConfig(maxChunks: 16_385),
            ChunkCacheConfig(diskCacheDir: URL(fileURLWithPath: "/unused"), maxDiskBytes: 1),
        ] {
            #expect(throws: RemoteError.invalidConfig) { try bad.validate() }
        }
        #expect(throws: RemoteError.invalidConfig) { try PrefetchConfig(lookaheadChunks: 17).validate() }
        #expect(throws: RemoteError.invalidConfig) { try PrefetchConfig(maxCoalesceChunks: 0).validate() }
    }

    #if !os(WASI)
    @Test func diskBudgetPromotionAndIndependentLifetimes() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: directory) }
        let config = ChunkCacheConfig(
            chunkSize: 64, maxMemoryBytes: 128, maxChunks: 2, diskCacheDir: directory, maxDiskBytes: 128
        )
        let peer = try ChunkCache(config: config, cacheKey: "https://example.com?secret")
        for i in 0..<3 { peer.insert(UInt64(i), data: bytes(1)) }
        do {
            let cache = try ChunkCache(config: config, cacheKey: "https://example.com?secret")
            for i in 0..<3 { cache.insert(UInt64(i), data: bytes(UInt8(10 + i))) }
            #expect(!cache.containsInMemory(0) && cache.contains(0))
            #expect(cache.stats.diskChunks == 1 && cache.stats.diskBytes == 64)
            #expect(cache.get(0) == bytes(10))
            #expect(cache.stats.diskHits == 1 && cache.containsInMemory(0))
            for i in 3..<6 {
                cache.insert(UInt64(i), data: bytes(UInt8(i)))
                #expect(cache.stats.diskBytes <= 128)
            }
            #expect(cache.stats.diskEvictions >= 1)
        }
        let retained = try files.contentsOfDirectory(atPath: directory.path)
        #expect(retained.count == 1 && retained.allSatisfy { !$0.contains("secret") })
        #expect(peer.get(0) == bytes(1))
        peer.invalidateAll()
        #expect(try files.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func changedSizeAndSwappedSymlinkAreMisses() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: directory) }
        let config = ChunkCacheConfig(
            chunkSize: 64, maxMemoryBytes: 64, maxChunks: 1, diskCacheDir: directory, maxDiskBytes: 256
        )
        let cache = try ChunkCache(config: config, cacheKey: "tamper")
        cache.insert(0, data: bytes(7))
        cache.insert(1, data: bytes(8))
        func spill() throws -> URL {
            try #require(files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .first { $0.lastPathComponent.hasPrefix("rune_chunk_") })
        }
        let path = try spill()
        #if !os(Windows)
        let attrs = try files.attributesOfItem(atPath: path.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #endif
        try bytes(7, 128).write(to: path)
        #expect(cache.get(0) == nil)
        #expect(cache.stats.diskChunks == 0)
        #if !os(Windows)
        cache.insert(2, data: bytes(9))
        let target = directory.appendingPathComponent("victim.bin")
        try bytes(8).write(to: target)
        let next = try spill()
        try files.removeItem(at: next)
        try files.createSymbolicLink(at: next, withDestinationURL: target)
        #expect(cache.get(1) == nil)
        #expect(cache.stats.diskChunks == 0)
        #expect(try Data(contentsOf: target) == bytes(8))
        #endif
    }
    #endif

    @Test func sequentialLookaheadAndSeekGeneration() throws {
        var planner = SeekCoalescer(config: .init(lookaheadChunks: 2, maxCoalesceChunks: 4, maxCoalesceGapBytes: 128))
        func request(_ offset: UInt64, cached: UInt64) -> PrefetchPlan {
            planner.planRead(offset: offset, length: 64, totalLength: 1024, chunkSize: 64,
                             maxSingleFetchBytes: 4096, isCached: { $0 < cached })
        }
        let first = request(0, cached: 0)
        #expect(!first.isSeek)
        #expect(first.fetchRanges.map(\.headerValue) == ["bytes=0-63"])
        let next = request(64, cached: 1)
        #expect(!next.isSeek && next.generation == first.generation)
        #expect(next.fetchRanges.map(\.headerValue) == ["bytes=64-255"])
        let seek = request(768, cached: 4)
        #expect(seek.isSeek && seek.generation != next.generation)
        #expect(seek.fetchRanges.map(\.headerValue) == ["bytes=768-831"])
        #expect(planner.notifySeek(512) != seek.generation)
        let tail = planner.planRead(offset: .max - 8, length: 12, totalLength: .max,
                                    chunkSize: 64, maxSingleFetchBytes: 4096, isCached: { _ in false })
        #expect(tail.fetchRanges.last?.endExclusive == UInt64.max)
    }

    @Test func adjacentSpansMergeAndLargeSpansSplit() {
        let spans = [RangeSpan(offset: 500, length: 100), RangeSpan(offset: 0, length: 100),
                     RangeSpan(offset: 120, length: 80)]
        let merged = coalesceSpans(spans, maxGapBytes: 64, maxSpanBytes: 256, totalLength: 1000)
        #expect(merged.map(\.headerValue) == ["bytes=0-199", "bytes=500-599"])
        let split = coalesceSpans([.init(offset: 0, length: 600)], maxGapBytes: 0, maxSpanBytes: 256, totalLength: 1000)
        #expect(split.map(\.headerValue) == ["bytes=0-255", "bytes=256-511", "bytes=512-599"])
        let tail = coalesceSpans([.init(offset: .max - 4, length: 8)], maxGapBytes: 0,
                                 maxSpanBytes: .max, totalLength: .max)
        #expect(tail.first?.length == 4)
    }
}

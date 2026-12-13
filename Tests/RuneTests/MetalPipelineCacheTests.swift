#if !os(WASI)
import Foundation
import Testing
@testable import Rune
#if canImport(Dispatch)
import Dispatch
#endif

@Suite("Device and OS scoped pipeline archives")
struct MetalPipelineCacheTests {
    private enum Failure: Error { case miss, malformed, unsupported }

    /// Archive double backed by a real file so loading, temporary-file
    /// lifetime, concurrent saves and retry transitions run on all desktops.
    private final class Archive: @unchecked Sendable {
        let file: URL?
        let lock = NSLock()
        private var keys = Set<UInt8>()

        init(_ url: URL?) throws {
            file = url
            if let url {
                let data = try Data(contentsOf: url)
                guard let count = data.first, count == data.count - 1 else { throw Failure.malformed }
                keys = Set(data.dropFirst())
            }
        }

        func hit(_ key: UInt8) -> Bool { lock.withLock { keys.contains(key) } }
        func add(_ key: UInt8) { _ = lock.withLock { keys.insert(key) } }
        func serialize(_ file: URL) throws {
            let all = lock.withLock { keys.sorted() }
            try Data([UInt8(all.count)] + all).write(to: file)
        }
    }

    private typealias Store = MetalArchiveStore<Archive>

    private static func make(
        _ data: [UInt8]? = nil, fallback: Bool = true, scopes: GpuErrorScopeStack? = nil
    ) throws -> Store {
        try Store(name: "GPU", os: "build", data: data, fallback: fallback, label: "test",
                  scopes: scopes, open: Archive.init)
    }

    @discardableResult
    private static func compile(_ key: UInt8, _ store: Store, reject: Bool = false) throws -> UInt8 {
        var attached: Archive?
        return try store.make(attach: { attached = $0 }, make: { failOnMiss in
            if failOnMiss && attached?.hit(key) != true { throw Failure.miss }
            return key
        }, add: {
            if reject { throw Failure.unsupported }
            $0.add(key)
        })
    }

    private static func bytes(_ cache: Store) -> [UInt8]? {
        cache.getData { try $0.serialize($1) }
    }

    @Test func loadedDataRemainsCleanUntilMutationAndTemporaryFilesFollowOwnership() throws {
        let fresh = try Self.make()
        let openBytes = fresh.wgpuCpuLeasedBytes
        #expect(openBytes >= WGPU_CPU_PIPELINE_CACHE_BYTES)
        try Self.compile(11, fresh)
        try Self.compile(12, fresh)
        #expect(fresh.missCount == 2)
        var snapshotPath: URL?
        let bytes = try #require(fresh.getData { archive, path in
            snapshotPath = path
            try archive.serialize(path)
        })
        let url = try #require(snapshotPath)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(bytes.starts(with: "RUNEMPC1".utf8))
        #expect(bytes.count == 40 + 3)
        #expect(fresh.wgpuCpuLeasedBytes == openBytes + bytes.capacity)
        try Self.compile(13, fresh)
        #expect(fresh.wgpuCpuLeasedBytes == openBytes)
        var loadedPath: URL?
        do {
            let cache = try Self.make(bytes)
            try Self.compile(11, cache)
            try Self.compile(12, cache)
            #expect(cache.missCount == 0)
            _ = try cache.make(attach: { loadedPath = $0.file }, make: { _ in 1 }, add: { _ in })
            let file = try #require(loadedPath)
            #expect(FileManager.default.fileExists(atPath: file.path))
            try Self.compile(99, cache, reject: true)
            #expect(cache.getData { _, _ in throw Failure.unsupported } == bytes)
            try Self.compile(42, cache)
            #expect(cache.getData { _, _ in throw Failure.unsupported } == nil)
            let freshBytes = try #require(Self.bytes(cache))
            #expect(freshBytes.suffix(4) == [3, 11, 12, 42])
            #expect(cache.missCount == 2)
        }
        let file = try #require(loadedPath)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func staleForeignAndRejectedFilesRespectTheFallbackPolicy() throws {
        let fresh = try Self.make()
        try Self.compile(8, fresh)
        let good = try #require(Self.bytes(fresh))
        var foreign = good
        foreign[8] ^= 0xff
        for bytes in [[], [42], foreign, Array(good.dropLast())] {
            let scopes = GpuErrorScopeStack()
            let scope = scopes.push(.validation)
            let strict = try Self.make(bytes, fallback: false, scopes: scopes)
            #expect(scopes.pop(scope)?.filter == .validation)
            try Self.compile(8, strict)
            #expect(strict.missCount == 1)
            #expect(throws: GpuValidationError.self) { try Self.make(bytes, fallback: false) }
            let noErrors = scopes.push(.validation)
            let fallback = try Self.make(bytes, scopes: scopes)
            #expect(scopes.pop(noErrors) == nil)
            try Self.compile(8, fallback)
            #expect(fallback.missCount == 1)
            #expect(Self.bytes(fallback) == good)
        }
    }

    @Test func unavailableArchivesBypassProbesAndFailingPipelinesRemainUncached() throws {
        let unavailable = try Store(name: "GPU", os: "build", data: nil, fallback: true,
                                    label: "test", scopes: nil) { _ in throw Failure.unsupported }
        #expect(!unavailable.available)
        let result = try Self.compile(4, unavailable)
        #expect(result == 4 && unavailable.missCount == 0)
        #expect(Self.bytes(unavailable) == nil)
        let fresh = try Self.make()
        #expect(throws: Failure.self) {
            try fresh.make(attach: { _ in }, make: { _ in throw Failure.unsupported }, add: { $0.add(3) })
        }
        let data = try #require(Self.bytes(fresh))
        #expect(data.suffix(1) == [0])
    }

    #if canImport(Dispatch)
    @Test func concurrentSavesDoNotHideLaterPipelines() throws {
        let store = try Self.make()
        DispatchQueue.concurrentPerform(iterations: 32) { i in
            if i.isMultiple(of: 3) { _ = Self.bytes(store) }
            do { try Self.compile(UInt8(i), store) }
            catch { Issue.record(error) }
        }
        let bytes = try #require(Self.bytes(store))
        let loaded = try Self.make(bytes)
        for key: UInt8 in 0..<32 { try Self.compile(key, loaded) }
        #expect(loaded.missCount == 0)
    }
    #endif
}
#endif

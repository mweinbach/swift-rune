import Foundation
import Testing
import RuneRef
@testable import Rune

private let moving = Data(LottieFixtures.movingBox.utf8)
private let key = LottieId(bytes: [UInt8](repeating: 0x42, count: 32))

@Suite("Lottie cache and retained state", .serialized)
struct LottieCacheTests {
    @Test func rustCacheKeys() {
        // Generated from rune-image at e2efa0e02 using its default Lottie limits and hash_limits.
        let c = LottieCache()
        let b = Data("{}".utf8)
        let values = [
            c.load(b),
            c.loadAnimation(b, animationId: "x"),
            c.loadKeyed(key, bytes: b),
            c.loadAsset("anim/spinner", bytes: b),
            c.url("HTTPS://CDN.EXAMPLE.COM:443/anim/hero.json"),
            c.loadAsync(key) { b }
        ]
        let expected = [
            "7c733fc87ae65169026617bea684d5086df515f4ce5479c03f52dccddd1770d3",
            "096edf6af7d17f277d1729a4775cdfa521cf1ad0bec436d575403dd6a7d91ee0",
            "478da67eadfc7bbc6143412cd13d960d664e5ec2f750367538229275a4887dfd",
            "4f9ac482077d327e53162506be7e2f0b3151d483026580dd79c3a36203543331",
            "de9acc3ed876df8cece6bf0746c27cc7f326c3b39977dd9fa33d59f314885446",
            "0a3fd16ba41bf878b3cd7004aeda5c806f9471eced7ff73ca022ef4ef168354e"
        ]
        #expect(values.map { $0.id.bytes.map { String(format: "%02x", $0) }.joined() } == expected)
        var tight = DotLottieLimits()
        tight.lottie.maxTotalVertices -= 1
        #expect(c.loadWithLimits(b, limits: tight).id != values[0].id)
        var config = LottieCacheConfig()
        config.imageLimits.firstFrameOnly = true
        #expect(LottieCache(config: config).load(b).id != values[0].id)
        config.imageLimits.firstFrameOnly = false
        config.imageLimits.mips = false
        let noMips = LottieCache(config: config).load(b)
        config.imageLimits.mips = true
        config.imageLimits.gpuOnly = true
        let gpu = LottieCache(config: config).load(b)
        #expect(Set([values[0].id, noMips.id, gpu.id]).count == 3)
    }

    @Test func singleFlightAndLazyProviders() throws {
        let cache = LottieCache()
        let first = cache.load(moving)
        let second = cache.load(moving)
        let animation = try first.wait()
        #expect(first === second)
        #expect(try second.wait() === animation)
        #expect(first.isReady && !first.isPending && first.error == nil)
        if case .ready(let result) = first.status { #expect(result === animation) }
        else { Issue.record("expected a ready animation") }
        let keyed = cache.loadKeyed(key, bytes: moving)
        var calls = 0
        func expensive() -> Data { calls += 1; return Data() }
        let hit = cache.loadKeyed(key, bytes: expensive())
        #expect(keyed === hit && calls == 0)
        _ = try keyed.wait()
        let asset = cache.loadAsset("a", bytes: moving)
        let reused = cache.loadAsset("a", bytes: expensive())
        #expect(asset === reused && calls == 0)
        _ = try asset.wait()
        #expect(cache.stats.hits == 3)
        #expect(cache.stats.misses == 3)
        #expect(cache.stats.liveEntries == 3)
        #expect(cache.stats.lruEntries == 3)
        #expect(cache.cachedBytes == 3 * animation.estimatedBytes)
        #expect(cache.gaugeBytes == cache.cachedBytes)
        #expect(cache.evict(hit.id))
        #expect(!cache.evict(hit.id))
        #expect(cache.len == 2 && cache.gaugeBytes == 2 * animation.estimatedBytes)
        cache.clear()
        #expect(cache.isEmpty && cache.gaugeBytes == 0)
        #expect(try asset.wait().name == "Moving Box")
    }

    @Test func completedWorkerDoesNotPinAnUnmountedHandle() throws {
        let cache = LottieCache(config: .init(maxEntries: 2))
        let mounted = cache.loadAsset("mounted", bytes: moving)
        let cost = try mounted.wait().estimatedBytes
        func loadAndDrop(_ i: Int) throws {
            _ = try cache.loadAsset("detached-\(i)", bytes: moving).wait()
        }
        for i in 0..<32 {
            try loadAndDrop(i)
            cache.rest()
            #expect(cache.len == 1 && cache.weakMapLen == 1)
            #expect(cache.gaugeBytes == cost)
            #expect(cache.loadAsset("mounted", bytes: Data()) === mounted)
        }
    }

    @Test func leastRecentlyUsedAndMountedLifetime() throws {
        let cache = LottieCache(config: .init(maxEntries: 2))
        let a = cache.loadAsset("a", bytes: moving)
        let animation = try a.wait()
        func insert(_ name: String) throws {
            _ = try cache.loadAsset(name, bytes: moving).wait()
        }
        try insert("b")
        #expect(cache.loadAsset("a", bytes: Data()) === a)
        try insert("c")
        #expect(cache.len == 2 && cache.stats.evictions == 1)
        #expect(cache.stats.liveEntries == 2)
        #expect(cache.cachedBytes == animation.estimatedBytes * 2)
        cache.trimUnused(to: animation.estimatedBytes - 1)
        #expect(cache.stats.evictions == 2 && cache.len == 1)
        #expect(cache.gaugeBytes == animation.estimatedBytes)
        try insert("d")
        cache.rest()
        #expect(cache.len == 1 && cache.weakMapLen == 1)
        cache.setBudget(maxEntries: 100, maxBytes: 1)
        #expect(cache.isEmpty && cache.cachedBytes == 0 && cache.gaugeBytes == 0)
        #expect(cache.loadAsset("a", bytes: Data()) === a)
        let tooBig = cache.load(moving)
        _ = try tooBig.wait()
        #expect(cache.isEmpty)
        #expect(cache.load(moving) === tooBig)
        cache.setBudget(maxEntries: 0, maxBytes: 10_000_000)
        try insert("e")
        #expect(cache.isEmpty)
        cache.clear()
        #expect(cache.stats.liveEntries == 0)
    }

    @Test func limitsAndErrorsDoNotPoisonTheLru() throws {
        let cache = LottieCache()
        var limits = DotLottieLimits()
        limits.lottie.maxBytes = 16
        let capped = cache.loadWithLimits(moving, limits: limits)
        #expect(throws: LottieError.inputTooLarge(bytes: moving.count, max: 16)) { try capped.wait() }
        #expect(capped.isReady && capped.estimatedBytes == 0 && cache.isEmpty)
        #expect(capped.control() == nil && capped.images.isEmpty)
        let full = cache.load(moving)
        #expect(try full.wait().name == "Moving Box")
        limits.maxArchiveBytes = 12
        let small = LottieCache(config: .init(limits: limits))
        let big = small.loadAsync(key) { moving }
        #expect(throws: LottieError.archiveSizeLimitExceeded(bytes: moving.count, max: 12)) { try big.wait() }
        let failed = cache.loadAsync(key) { throw LottieError.io("broken") }
        #expect(throws: LottieError.io("broken")) { try failed.wait() }
        #expect(cache.len == 1 && failed.error == .io("broken"))
        if case .error(.io("broken")) = failed.status {} else { Issue.record("loader error was lost") }
    }

    @Test func resolvedAssetsUseOneDecodeAndFullMipBudget() throws {
        let png = try PortablePNG.encode(width: 64, height: 64, rgba: [UInt8](repeating: 255, count: 64 * 64 * 4))
        let json = Data(#"{"w":64,"h":64,"fr":30,"ip":0,"op":10,"assets":[{"id":"p","w":64,"h":64,"u":"i/","p":"p.png","e":0},{"id":"q","w":64,"h":64,"u":"i/","p":"q.png","e":0}],"layers":[]}"#.utf8)
        let cache = LottieCache()
        let resolved = cache.loadWithResolver(key, bytes: json) { _ in Array(png) }
        let animation = try resolved.wait()
        #expect(animation.imageAssets.count == 2)
        #expect(animation.imageAssets.allSatisfy { $0.bytes == Array(png) })
        #expect(resolved.images.isEmpty && resolved.image("p") == nil)
        #expect(cache.imageCache.liveEntryCount == 0)
        func load(_ budget: Int, _ limits: ImageLimits = .new()) throws -> LoadedLottie {
            try LottieLoad.buildLoaded(animation, drawableIds: ["p", "q"], images: cache.imageCache,
                                       imageLimits: limits, maxDecodedImageBytes: budget)
        }
        #expect(throws: LottieError.imageAssetLimitExceeded(max: 4096)) { try load(4096) }
        #expect(throws: LottieError.self) { try load(65536, .new().withMaxSide(2)) }
        #expect(cache.imageCache.liveEntryCount == 0)
        // 64x64 RGBA plus all six smaller mips.
        let loaded = try load(21_844)
        #expect(loaded.images.count == 2)
        #expect(loaded.estimatedBytes == animation.estimatedBytes + 21_844)
        let image = loaded.images[0].1
        let size = try image.wait().get()
        #expect(size == (64, 64))
        #expect(image.id == loaded.images[1].1.id)
        #expect(cache.imageCache.liveEntryCount == 1)
        #expect(cache.gaugeBytes == animation.estimatedBytes)
    }

    @Test func svgBombRejectedBeforeRasterization() throws {
        let assets = (0..<16).map { i in
            #"{"id":"svg_\#(i)","w":2048,"h":2048,"u":"i/","p":"\#(i).svg","e":0}"#
        }.joined(separator: ",")
        let raw = Data(#"{"w":100,"h":100,"fr":30,"ip":0,"op":10,"assets":[\#(assets)],"layers":[]}"#.utf8)
        let cache = LottieCache()
        let handle = cache.loadWithResolver(key, bytes: raw) { asset in
            Array(#"<svg xmlns="http://www.w3.org/2000/svg" width="2048" height="2048"><rect id="\#(asset.id)" width="2048" height="2048"/></svg>"#.utf8)
        }
        let animation = try handle.wait()
        #expect(animation.imageAssets.count == 16 && handle.images.isEmpty)
        #expect(handle.estimatedBytes < 64 * 1024)
        let cap = 32 * 1024 * 1024
        #expect(throws: LottieError.imageAssetLimitExceeded(max: cap)) {
            try LottieLoad.buildLoaded(animation, drawableIds: animation.imageAssets.map(\.id),
                                       images: cache.imageCache, imageLimits: .new(), maxDecodedImageBytes: cap)
        }
        #expect(cache.imageCache.liveEntryCount == 0)
    }
}

#if !os(WASI)
private final class CacheObserver: @unchecked Sendable {
    weak var cache: LottieCache?
    private let mutex = NSLock()
    private var ids: [Lottie] = []
    let wake = DispatchSemaphore(value: 0)
    func observe() {
        // The waker must be free to re-enter the cache.
        _ = cache?.stats
        wake.signal()
    }
    func append(_ value: Lottie) { mutex.withLock { ids.append(value) } }
    var snapshot: [Lottie] { mutex.withLock { ids } }
}

extension LottieCacheTests {
    @Test func racingCallersShareOnePendingResult() throws {
        let observer = CacheObserver()
        let cache = LottieCache(wake: { observer.observe() })
        observer.cache = cache
        let release = DispatchSemaphore(value: 0)
        DispatchQueue.concurrentPerform(iterations: 32) { _ in
            observer.append(cache.loadAsync(key) {
                if release.wait(timeout: .now() + 10) != .success { throw LottieError.cancelled }
                return moving
            })
        }
        let calls = observer.snapshot
        let first = try #require(calls.first)
        #expect(calls.count == 32 && calls.allSatisfy { $0 === first })
        #expect(cache.stats.misses == 1 && cache.stats.hits == 31)
        #expect(first.isPending && !first.isReady && cache.isEmpty)
        if case .pending = first.status {} else { Issue.record("expected a pending load") }
        release.signal()
        #expect(observer.wake.wait(timeout: .now() + 10) == .success)
        #expect(first.isReady)
        #expect(try first.wait().name == "Moving Box")
        #expect(cache.len == 1)
        #expect(observer.wake.wait(timeout: .now()) == .timedOut)
    }

    @Test func oldCompletionCannotReplaceFreshEntry() throws {
        for clearAll in [false, true] {
            let cache = LottieCache()
            let release = DispatchSemaphore(value: 0)
            let old = cache.loadAsync(key) {
                if release.wait(timeout: .now() + 10) != .success { throw LottieError.cancelled }
                return moving
            }
            if clearAll { cache.clear() } else { #expect(cache.evict(old.id)) }
            let newer = cache.loadAsync(key) { Data(LottieFixtures.triangle.utf8) }
            release.signal()
            let first = try old.wait()
            let next = try newer.wait()
            #expect(first !== next)
            #expect(cache.loadAsync(key) { Data() } === newer)
            #expect(cache.gaugeBytes == next.estimatedBytes && cache.cachedBytes == next.estimatedBytes)
            #expect(cache.stats.misses == 2 && cache.stats.hits == 1)
        }
    }

    @Test func droppedLoadCancelsWithoutWake() throws {
        let wake = DispatchSemaphore(value: 0)
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let cache = LottieCache(wake: { wake.signal() })
        var pending: Lottie? = cache.loadAsync(key) {
            entered.signal()
            _ = release.wait(timeout: .now() + 10)
            finished.signal()
            return moving
        }
        weak let weakHandle = pending
        #expect(entered.wait(timeout: .now() + 10) == .success)
        pending = nil
        #expect(weakHandle == nil)
        release.signal()
        #expect(finished.wait(timeout: .now() + 10) == .success)
        #expect(wake.wait(timeout: .now() + 0.05) == .timedOut)
        #expect(cache.isEmpty && cache.stats.liveEntries == 0)
        cache.rest()
        #expect(cache.weakMapLen == 0)
    }

    @Test func releasedCacheStillDeliversResultToLiveHandle() throws {
        let release = DispatchSemaphore(value: 0)
        var cache: LottieCache? = LottieCache()
        weak let weakCache = cache
        let handle = try #require(cache?.loadAsync(key) {
            if release.wait(timeout: .now() + 10) != .success { throw LottieError.cancelled }
            return moving
        })
        cache = nil
        #expect(weakCache == nil)
        release.signal()
        #expect(try handle.wait().name == "Moving Box")
    }
}
#endif

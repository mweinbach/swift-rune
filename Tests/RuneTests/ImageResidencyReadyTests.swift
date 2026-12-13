#if DEBUG && !os(WASI)
import Foundation
import RuneRef
import Testing
@testable import Rune

private final class ReadyWakeCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func signal() { lock.withLock { count += 1 } }
}

/// Emulates only a tail-capable uploader. Keeping an actual lease in
/// PublishedTail detects either premature retirement or a second publication.
private final class ReadyTailUploader: GpuImageUploader, @unchecked Sendable {
    private final class Lease: Sendable {}
    private let lock = NSLock()
    private let caller = Thread.current
    private let lifetime = GpuImageLifetime()
    private weak var lease: Lease?
    private var attempts = 0
    private var onCaller = false
    private let accept: Bool

    let deviceKey: UInt64
    let maxTextureDim: UInt32 = 8192
    var isLive: Bool { lifetime.isLive }
    var count: Int { lock.withLock { attempts } }
    var usedCaller: Bool { lock.withLock { onCaller } }
    var leased: Bool { lock.withLock { lease != nil } }

    init(accept: Bool = true) {
        self.accept = accept
        self.deviceKey = accept ? 11 : 12
    }

    func enqueue(_ payload: GpuUploadPayload) -> Bool { false }

    func publishTailSync(_ payload: GpuUploadPayload) -> Bool {
        lock.withLock {
            attempts += 1
            onCaller = onCaller || Thread.current === caller
        }
        guard accept, let tail = ImageResidency.firstTailLevel(
            baseSize: payload.size, mipCount: payload.mipCount
        ) else { return false }
        let kind: TailPageMeta = payload.blockInfo.map {
            .block(format: $0.format, srgb: $0.srgb, premultiplied: $0.premultiplied)
        } ?? .rgba8
        let token = Lease()
        lock.withLock { lease = token }
        return payload.publishTail(PublishedTail(
            deviceKey: deviceKey, generation: payload.generation, level: tail.level, pageID: 1,
            pageSize: kind.size, rect: [0, 0, tail.width, tail.height], meta: kind,
            gamut: .srgb, pageTexture: deviceKey, lease: token, lifetime: lifetime
        ))
    }
}

@Suite("Budgeted image decode, display readiness and cold mip coalescing")
struct ImageResidencyReadyTests {
    private func eventually(_ condition: () -> Bool) -> Bool {
        let end = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition(), ContinuousClock.now < end { Thread.sleep(forTimeInterval: 0.001) }
        return condition()
    }

    private func withBudget(_ test: () throws -> Void) rethrows {
        try ImageResidency.$testCoordinator.withValue(ImageBudgetCoordinator()) {
            ImageCache.setGpuBudget(.init(resident: 16 * 1024 * 1024))
            defer { ImageCache.setGpuBudget(nil) }
            try test()
        }
    }

    private func png() throws -> Data {
        try PortablePNG.encode(width: 128, height: 128, rgba: [UInt8](repeating: 255, count: 128 * 128 * 4))
    }

    private func withCompressedFile(_ run: (URL) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ktx2")
        try KTX2ImageTests().fixture(width: 256, height: 256, count: 9).bytes.write(to: url)
        defer {
            try? FileManager.default.removeItem(at: url)
            ImageDecodeCounters.shared.stopWatching(url.path)
        }
        try run(url)
    }

    @Test func coldFileScaledDoesNoCallerThreadFileIO() throws {
        try withCompressedFile { url in
            let cache = ImageCache()
            takeFSOpsOnCurrentThread()
            var images: [CachedImage] = []
            for i in 0..<1_000 {
                let file = i.isMultiple(of: 4) ? url : url.appendingPathExtension("missing-\(i)")
                images.append(cache.fileScaled(file, sizePt: Float(16 + (i % 64)), scale: 1))
            }
            withExtendedLifetime(images) { #expect(takeFSOpsOnCurrentThread() == 0) }
        }
    }

    @Test func concurrentColdWidthsShareOneBodyAndOneTailLease() throws {
        try withBudget {
            let uploader = ReadyTailUploader()
            registerGpuUploader(uploader)
            defer { unregisterGpuUploader(uploader.deviceKey) }
            try withCompressedFile { url in
                let cache = ImageCache()
                let bodies = ktx2BodyDecodes(forPath: url.path)
                try run {
                    var images = (33...52).map { cache.fileScaled(url, sizePt: Float($0), scale: 1) }
                    for image in images {
                        let size = try image.wait(timeout: 10).get()
                        #expect(size.0 == 64 && size.1 == 64)
                        #expect(image.isReady)
                    }
                    #expect(uploader.leased)
                    let last = images.removeLast()
                    images.removeAll()
                    try withExtendedLifetime(last) {
                        #expect(uploader.leased)
                        let extra = cache.fileScaled(url, sizePt: 48, scale: 1)
                        _ = try extra.wait().get()
                        #expect(extra.isReady)
                        #expect(ktx2BodyDecodes(forPath: url.path) == bodies + 1)
                        #expect(uploader.count == 1)
                    }
                }
                #expect(eventually { !uploader.leased })
                #expect(!uploader.usedCaller)
            }
        }
    }

    @Test func preDeviceImagesWaitForOnePublication() throws {
        try withBudget {
            let wakes = ReadyWakeCounter()
            let cache = ImageCache(wake: wakes.signal)
            let image = cache.load(try png())
            let size = try image.wait().get()
            #expect(size.0 == 128 && size.1 == 128)
            #expect(!image.isReady && wakes.value == 0)
            let uploader = ReadyTailUploader()
            registerGpuUploader(uploader)
            defer { unregisterGpuUploader(uploader.deviceKey) }
            #expect(eventually { image.isReady && wakes.value == 1 })
            #expect(uploader.count == 1 && !uploader.usedCaller)
            registerGpuUploader(uploader)
            #expect(uploader.count == 1 && wakes.value == 1)
        }
    }

    @Test func clearingBudgetReleasesPendingWaiters() throws {
        try withBudget {
            let wakes = ReadyWakeCounter()
            let cache = ImageCache(wake: wakes.signal)
            let image = cache.load(try png())
            _ = try image.wait().get()
            #expect(!image.isReady && wakes.value == 0)
            ImageCache.setGpuBudget(nil)
            #expect(image.isReady && wakes.value == 1)
        }
    }

    @Test func inlineBlocksAndSmallRGBARemainSynchronousExceptForBudgetedPublication() throws {
        try ImageResidency.$testCoordinator.withValue(ImageBudgetCoordinator()) {
            let uploader = ReadyTailUploader()
            registerGpuUploader(uploader)
            defer { unregisterGpuUploader(uploader.deviceKey) }
            let bytes = [UInt8](repeating: 255, count: 32 * 32 * 4)
            let blocks = Blocks(format: .astc(w: 4, h: 4), size: [64, 64], levels: [bytes])
            let key = ImageId.contentHash(Data([1]))
            for useBudget in [false, true] {
                let wakes = ReadyWakeCounter()
                let cache = ImageCache(wake: wakes.signal)
                if useBudget { ImageCache.setGpuBudget(.init(resident: 16 * 1024 * 1024)) }
                let compressed = cache.blocks(key, blocks)
                let rgba = cache.rgba(width: 32, height: 32, data: bytes)
                if useBudget {
                    _ = try compressed.wait().get()
                    _ = try rgba.wait().get()
                    #expect(eventually { wakes.value == 2 })
                    #expect(uploader.count == 2 && !uploader.usedCaller)
                } else {
                    #expect(wakes.value == 2 && uploader.count == 0)
                }
                #expect(compressed.isReady && rgba.isReady)
            }
        }
    }

    @Test func preDeviceFollowersReceiveBytesThenExactlyOneReadyWakePerHandle() throws {
        try withBudget {
            try withCompressedFile { url in
                let wakes = ReadyWakeCounter()
                let cache = ImageCache(wake: wakes.signal)
                let images = (33...44).map { cache.fileScaled(url, sizePt: Float($0), scale: 1) }
                for image in images {
                    let size = try image.wait().get()
                    #expect(size.0 == 64 && size.1 == 64)
                    #expect(!image.isReady)
                }
                #expect(wakes.value == 0)
                let expected = Set(images.map(ObjectIdentifier.init)).count
                let uploader = ReadyTailUploader()
                registerGpuUploader(uploader)
                defer { unregisterGpuUploader(uploader.deviceKey) }
                #expect(eventually { images.allSatisfy(\.isReady) && wakes.value == expected })
                #expect(uploader.count == 1 && uploader.leased)
            }
        }
    }

    @Test func rejectingDeviceKeepsTailPendingUntilAccepted() throws {
        try withBudget {
            let wakes = ReadyWakeCounter()
            let cache = ImageCache(wake: wakes.signal)
            let reject = ReadyTailUploader(accept: false)
            registerGpuUploader(reject)
            defer { unregisterGpuUploader(reject.deviceKey) }
            let image = cache.load(try png())
            #expect(eventually { reject.count == 1 && image.size?.width == 128 })
            #expect(!image.isReady && wakes.value == 0)
            let accept = ReadyTailUploader()
            registerGpuUploader(accept)
            defer { unregisterGpuUploader(accept.deviceKey) }
            #expect(eventually { image.isReady && wakes.value == 1 })
            #expect(accept.count == 1 && !accept.usedCaller)
        }
    }
}

private func run(_ work: () throws -> Void) rethrows { try work() }
#endif

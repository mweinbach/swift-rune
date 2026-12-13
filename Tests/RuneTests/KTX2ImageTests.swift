import Foundation
import RuneRef
import Testing
@testable import Rune

private func little<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
    withUnsafeBytes(of: value.littleEndian) { Array($0) }
}

private let zstdMagic = little(UInt32(0xfd2f_b528))

private func rawFrame(_ bytes: [UInt8]) -> [UInt8] {
    var frame = zstdMagic + [0xa4] + little(UInt32(bytes.count))
    var start = 0
    repeat {
        let next = min(start + 128 * 1024, bytes.count)
        let header = UInt32(next - start) * 8 + (next == bytes.count ? 1 : 0)
        frame += little(header).prefix(3)
        frame += bytes[start..<next]
        start = next
    } while start < bytes.count
    frame += little(UInt32(truncatingIfNeeded: KTX2Zstd.xxh64(bytes[...])))
    return frame
}

@Suite("KTX2 image admission and block residency")
struct KTX2ImageTests {
    func fixture(
        width: Int = 4, height: Int = 4, count: Int = 1, vk: UInt32 = 158,
        zstd: Bool = false, primaries: UInt8 = 1, transfer: UInt8 = 2,
        premultiplied: Bool = false, orientation: String? = "rd"
    ) -> (bytes: Data, ends: [Int]) {
        let dfd = 80 + 24 * count
        var bytes = [UInt8](repeating: 0, count: dfd + 28)
        func set(_ pos: Int, _ value: UInt32) {
            bytes.replaceSubrange(pos..<(pos + 4), with: little(value))
        }
        bytes.replaceSubrange(0..<12, with: KTX2Codec.signature)
        set(12, vk)
        set(16, 1)
        set(20, UInt32(width))
        set(24, UInt32(height))
        set(36, 1)
        set(40, UInt32(count))
        set(44, zstd ? 2 : 0)
        set(48, UInt32(dfd))
        set(52, 28)
        set(dfd, 28)
        set(dfd + 8, (24 << 16) | 2)
        bytes[dfd + 13] = primaries
        bytes[dfd + 14] = transfer
        bytes[dfd + 15] = premultiplied ? 1 : 0
        if let orientation {
            var key = Array("KTXorientation\0".utf8) + orientation.utf8 + [0]
            let length = UInt32(key.count)
            while !key.count.isMultiple(of: 4) { key.append(0) }
            set(56, UInt32(bytes.count))
            set(60, UInt32(4 + key.count))
            bytes += little(length) + key
        }
        var ends = [Int](repeating: 0, count: count)
        for level in (0..<count).reversed() {
            var block: [UInt8] = [0xfc, 0xfd, 255, 255, 255, 255, 255, 255]
            for color in [UInt8(level * 25), 128, UInt8(255 - level * 20), 255] { block += [color, color] }
            let columns = (max(1, width >> level) + 3) / 4
            let rows = (max(1, height >> level) + 3) / 4
            let raw = Array(repeating: block, count: columns * rows).flatMap { $0 }
            let stored = zstd ? rawFrame(raw) : raw
            while !bytes.count.isMultiple(of: 16) { bytes.append(0) }
            let index = 80 + level * 24
            set(index, UInt32(bytes.count))
            set(index + 8, UInt32(stored.count))
            set(index + 16, UInt32(raw.count))
            bytes += stored
            ends[level] = bytes.count
        }
        return (Data(bytes), ends)
    }

    @Test func fullAndPartialMipChains() throws {
        let (bytes, ends) = fixture(width: 512, height: 288, count: 10, zstd: true)
        let shortened = bytes.prefix(ends[3])
        let cache = ImageCache()
        let full = cache.load(bytes)
        let partial = cache.loadScaled(shortened, sizePt: 64, scale: 1)
        let upper = cache.loadScaled(bytes, sizePt: 80, scale: 1)
        let only = cache.loadScaledWithLimits(shortened, sizePt: 64, scale: 1, limits: .new().withMips(false))
        for image in [full, partial, upper, only] { _ = try image.wait(timeout: 10).get() }
        #expect(full.size?.width == 512 && full.size?.height == 288)
        #expect(full.mipCount == 10 && full.decodedBytes == 196_752)
        #expect(partial.size?.width == 64 && partial.size?.height == 36)
        #expect(partial.mipCount == 7 && partial.decodedBytes == 3_216)
        #expect(partial.mipToRGBA(0)?.rgba == full.mipToRGBA(3)?.rgba)
        #expect(partial.toRGBA()?.rgba.prefix(4) == [75, 128, 195, 255])
        #expect(upper.size?.width == 128 && upper.size?.height == 72 && upper.mipCount == 8)
        #expect(only.mipCount == 1 && only.decodedBytes == 64 * 36)
        #expect(try probeRaster(bytes.prefix(80)).encodedSize == [512, 288])
        #expect(try probeRasterWithFormat(bytes.prefix(80)).format == .ktx2)
        let missing = cache.load(shortened)
        #expect(throws: ImageLoadError.self) { try missing.wait().get() }
        let tight = ImageLimits.new().withMaxSourceSide(512).withMaxSide(64).withMaxAlloc(3_216)
        let limited = cache.loadScaledWithLimits(bytes, sizePt: 64, scale: 1, limits: tight)
        _ = try limited.wait().get()
        #expect(limited.decodedBytes == 3_216 && limited.toRGBA() == nil)
        for budget in [tight.withMaxAlloc(3_215), tight.withMaxSourceSide(511), tight.withMaxSide(63)] {
            let tooLarge = cache.loadScaledWithLimits(bytes, sizePt: 64, scale: 1, limits: budget)
            #expect(throws: ImageLoadError.self) { try tooLarge.wait().get() }
        }
    }

    @Test func colorTransferAlphaAndMagic() throws {
        let p3 = fixture(primaries: 10, premultiplied: true).bytes
        let image = try DecodedImage.decode(data: p3, id: "P3")
        #expect(image.isBlocks && image.gamut == .displayP3 && image.decodedBytes == 16)
        let info = try #require(image.blockInfo)
        #expect(info.srgb && info.premultiplied && info.format == .astc(w: 4, h: 4))
        for (vk, expected) in [(145, false), (146, true), (157, false), (158, true)] {
            let bytes = fixture(vk: UInt32(vk), primaries: 4, transfer: 0, orientation: nil).bytes
            let decoded = try DecodedImage.decode(data: bytes, id: "texture")
            #expect(decoded.blockInfo?.srgb == expected && decoded.gamut == .bt2020)
            #expect(decoded.blockInfo?.format.isBC7 == (vk < 157))
        }
        let linear = try DecodedImage.decode(data: fixture(transfer: 1).bytes, id: "linear")
        #expect(linear.blockInfo?.srgb == false)
        let sliced = (Data([0x83]) + p3).dropFirst()
        let again = try DecodedImage.decode(data: sliced, id: "sliced")
        #expect(again.blockInfo == image.blockInfo)
        for data in [fixture(orientation: "ru").bytes, fixture(transfer: 3).bytes, fixture(vk: 1).bytes] {
            #expect(throws: ImageError.self) { try DecodedImage.decode(data: data, id: "unsupported") }
        }
    }

    @Test func boundedMetadataAndOffsets() throws {
        let fixture = fixture().bytes
        for (offset, word) in [(16, UInt32(2)), (20, 0), (24, 0), (28, 3), (32, 1), (36, 2), (40, 4),
                               (44, 1), (48, .max), (52, 0), (52, 1_048_577), (56, .max), (60, 23),
                               (88, 64 * 1024 * 1024), (96, 0), (104, 12), (108, 42), (112, 16 << 16)] {
            var damaged = fixture
            damaged.replaceSubrange(offset..<(offset + 4), with: little(word))
            #expect(throws: ImageError.self) { try DecodedImage.decode(data: damaged, id: "invalid") }
        }
        for metadata in [[1, 0, 0], [5, 0, 0, 0, 65, 0, 66, 67, 68], [4, 0, 0, 0, 65, 66, 67, 68],
                         [4, 0, 0, 0, 0, 65, 66, 67], [3, 0, 0, 0, 65, 0, 66, 1]] as [[UInt8]] {
            #expect(throws: ImageError.self) { try KTX2Codec.validateMetadata(metadata) }
        }
        var overflow = fixture
        overflow.replaceSubrange(80..<88, with: little(UInt64.max - 8))
        #expect(throws: ImageError.self) { try DecodedImage.decode(data: overflow, id: "overflow") }
        #expect(throws: ImageError.self) {
            try KTX2Codec.decode(fixture, id: "cancel", maxPx: nil, limits: .new(), alive: { false })
        }

        let truncated = fixture.prefix(100)
        #expect(throws: ImageError.self) { try DecodedImage.decode(data: truncated, id: "short") }
    }

    #if !os(WASI)
    @Test func scaledFileIdentityUsesTheSelectedMipAfterWorkerAdmission() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try fixture(width: 512, height: 341, count: 10, zstd: true).bytes.write(to: url)
        let cache = ImageCache()
        let limits = ImageLimits.new().withGpuOnly(true)
        func request(_ px: Float) -> CachedImage {
            cache.fileScaledWithLimits(url, sizePt: px * 0.5, scale: 2, limits: limits)
        }

        // Width-specific handles can be returned before the worker has
        // inspected the header. Their selected levels then share one body.
        #if DEBUG
        let bodies = ktx2BodyDecodes(forPath: url.path)
        defer { ImageDecodeCounters.shared.stopWatching(url.path) }
        takeFSOpsOnCurrentThread()
        #endif
        let held = (0..<20).map { step in request(400 + Float(step) * (112 / 19)) }
        #if DEBUG
        #expect(takeFSOpsOnCurrentThread() == 0)
        #endif
        for hit in held {
            _ = try hit.wait(timeout: 10).get()
            #expect(hit.isReady)
            #expect(hit.size?.width == 512 && hit.size?.height == 341)
        }
        let first = request(512)
        #expect(held.contains(where: { $0 === first }))
        #expect(request(411) === first)
        #if DEBUG
        #expect(ktx2BodyDecodes(forPath: url.path) == bodies + 1)
        #endif
        do {
            let level = request(256)
            _ = try level.wait(timeout: 10).get()
            #expect(level.size?.width == 256 && level.size?.height == 170)
            #expect(level.id != first.id)
            for px: Float in [250, 220, 180, 140, 129] {
                #expect(request(px) === level)
            }
            let regular = cache.fileScaled(url, sizePt: 512, scale: 1)
            _ = try regular.wait(timeout: 10).get()
            #expect(regular.id != first.id)
            #expect(cache.fileScaled(url, sizePt: 461, scale: 1) === regular)
        }

        // One live level keeps the in-memory header. Even a fresh source probe
        // is impossible after unlink, so this also exercises the warm path.
        try FileManager.default.removeItem(at: url)
        #expect(request(460) === first)
        #expect(request(257).pixels.id == first.pixels.id)
    }

    @Test func scaledCacheDiscardsDeadHeaderHintsAndKeepsRasterWidthKeys() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ktx2")
        defer { try? FileManager.default.removeItem(at: url) }
        let cache = ImageCache()
        try fixture(width: 512, height: 341, count: 10).bytes.write(to: url)
        do {
            let first = cache.fileScaled(url, sizePt: 496, scale: 1)
            _ = try first.wait(timeout: 10).get()
            #expect(first === cache.fileScaled(url, sizePt: 464, scale: 1))
        }
        try PortablePNG.encode(width: 1, height: 1, rgba: [10, 20, 30, 255]).write(to: url)
        let a = cache.fileScaled(url, sizePt: 496, scale: 1)
        let b = cache.fileScaled(url, sizePt: 464, scale: 1)
        _ = try a.wait(timeout: 10).get()
        _ = try b.wait(timeout: 10).get()
        #expect(a.id != b.id && !a.isBlocks && !b.isBlocks)
        #expect(a.toRGBA()?.rgba == b.toRGBA()?.rgba)
    }

    @Test func scaledFileReloadMovesTheMipAliasWhileKeepingMountedHandles() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try fixture(width: 128, height: 96, count: 8).bytes.write(to: url)
        let cache = ImageCache()
        func scaled(_ px: Float) -> CachedImage { cache.fileScaled(url, sizePt: px, scale: 1) }
        let small = scaled(128)
        _ = try small.wait(timeout: 10).get()
        let mountedID = small.id
        #expect(small.size?.width == 128)

        try fixture(width: 256, height: 192, count: 9).bytes.write(to: url)
        #expect(try cache.reloadFile(url).get() == 1)
        #expect(scaled(110) === small)
        #expect(small.id == mountedID && small.size?.width == 128)
        var large: CachedImage? = scaled(256)
        _ = try large?.wait(timeout: 10).get()
        #expect(large?.id != mountedID && large?.size?.width == 256)
        #expect(scaled(211) === large)
        #expect(cache.liveEntryCount == 2)

        // Both mounted owners now point at level zero. Releasing the larger
        // owner must not cause a third copy of the remaining level.
        try fixture(width: 128, height: 96, count: 8).bytes.write(to: url)
        #expect(try cache.reloadFile(url).get() == 2)
        #expect(large?.size?.width == 128)
        large = nil
        #expect(scaled(120) === small)
        #expect(cache.liveEntryCount == 1)
    }

    @Test func scaledFileReadsOnlySelectedPayloadsAndRecognizesRenamedPNG() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (bytes, ends) = fixture(width: 512, height: 288, count: 10, zstd: true)
        let complete = directory.appendingPathComponent("photo.bin")
        let reduced = directory.appendingPathComponent("truncated.ktx2")
        try bytes.write(to: complete)
        try bytes.prefix(ends[3]).write(to: reduced)
        let cache = ImageCache()
        let all = cache.file(complete, sizePt: 32, scale: 1)
        _ = try all.wait().get()
        #expect(all.decodedBytes == 196_752 && all.mipCount == 10)
        let regular = cache.fileScaled(complete, sizePt: 64, scale: 1)
        let prefix = cache.fileScaled(reduced, sizePt: 64, scale: 1)
        _ = try regular.wait().get()
        _ = try prefix.wait().get()
        #expect(regular.toRGBA()?.rgba == prefix.toRGBA()?.rgba)
        #expect(prefix.decodedBytes == 3_216 && prefix.mipCount == 7)
        let disguised = directory.appendingPathComponent("still.ktx2")
        try PortablePNG.encode(width: 1, height: 1, rgba: [3, 7, 9, 255]).write(to: disguised)
        let png = cache.file(disguised, sizePt: 1, scale: 1)
        _ = try png.wait().get()
        #expect(!png.isBlocks && png.toRGBA()?.rgba == [3, 7, 9, 255])
        for (index, change) in [(88, little(UInt64(64 << 20))), (80, little(UInt64.max - 8)),
                                (52, little(UInt32(512 << 10)))].enumerated() {
            let url = directory.appendingPathComponent("bad-\(index).ktx2")
            var damaged = fixture(zstd: true).bytes
            damaged.replaceSubrange(change.0..<(change.0 + change.1.count), with: change.1)
            try damaged.write(to: url)
            let invalid = cache.file(url, sizePt: 4, scale: 1)
            #expect(throws: ImageLoadError.self) { try invalid.wait().get() }
        }
    }

    @Test func releasedBlockPyramidReloadsAfterLoss() throws {
        let wake = DispatchSemaphore(value: 0)
        let cache = ImageCache(wake: { wake.signal() })
        let bytes = fixture(width: 32, height: 16, count: 5, zstd: true).bytes
        let image = cache.loadWithLimits(bytes, limits: .new().withGpuOnly(true))
        _ = try image.wait().get()
        try #require(wake.wait(timeout: .now() + 10) == .success)
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        let placement = atlas.place(image.pixels, drawnSize: [8, 4])
        let page = try #require(placement?.page)
        let upload = try #require(atlas.takeBlockUpload(page))
        #expect(upload.level(2)?.bytes.count == 32)
        atlas.finishBlockUpload(page, upload: upload)
        #expect(image.isBlocks && image.decodedBytes == 0 && image.toRGBA() == nil)
        atlas.invalidate()
        atlas.requestBlockReload(page)
        try #require(wake.wait(timeout: .now() + 10) == .success)
        #expect(image.mipCount == 5 && image.decodedBytes > 0)
        let next = atlas.place(image.pixels, drawnSize: [8, 4])
        let second = try #require(next?.page)
        let renewed = try #require(atlas.takeBlockUpload(second))
        #expect(renewed.level(2)?.bytes == upload.level(2)?.bytes)
        atlas.finishBlockUpload(second, upload: renewed)
        #expect(image.decodedBytes == 0)
    }
    #endif
}

@Suite("KTX2 Zstandard frames and entropy tables")
struct KTX2ZstdTests {
    @Test func independentEncodedStreamsAndChecksums() throws {
        // RFC 8878 streams from libzstd with content checksums, using
        // predefined and dynamically encoded entropy tables respectively.
        let compressed = try #require(Data(base64Encoded: "KLUv/WSQAKUAAGgAAQIDBAUGBwgJCgsMAQCAoM4vMsgdvA=="))
        let expected = (0..<400).map { UInt8($0 % 13) }
        #expect(try KTX2Zstd.decompress(Array(compressed), maxOutput: expected.count) == expected)
        var corrupt = Array(compressed)
        corrupt[corrupt.count - 1] ^= 0xff
        #expect(throws: ImageError.self) { try KTX2Zstd.decompress(corrupt, maxOutput: expected.count) }

        let packed = try #require(Data(base64Encoded: """
        KLUv/WQAD0UHALIJD4UhERHKEE5LSA4V4bpvsEIjVDfwdGwUwGjsXVZuDjckg4V9MPKUdEe7ZKHEu1BwxFZF
        TYaxnLL5lHzaAVCocaKpmWky7GcwQmIcQh8SoIZRx6ShtIX1f+u/AXiFU2veNNB7S4rBkomNqPKwH2Mx9OLK
        iOQDKSR9pkEiKSUKAnTS9sRfbkGwB7WnXyAYMnCKHvl3QcLS2J8VP0wUwY1w9GcIEpFpSIILokYK36M3cLkp
        IsSy/QreaLbBMakZpKLCZpefd2TCu0Qnb92rFmEfEP2uRnin2pjI2+3oxd9kTcII/akUdlOZbgcR
        """, options: .ignoreUnknownCharacters))
        let source = (0..<4096).map { i in UInt8(((i + 3) * i % 621) % 7) }
        #expect(try KTX2Zstd.decompress(Array(packed), maxOutput: 4096) == source)
        #expect(throws: ImageError.self) { try KTX2Zstd.decompress(Array(packed), maxOutput: 4095) }
        for n in [0, 1, 4, 6, 12, 20, 89, packed.count - 2] {
            let truncated = Array(packed.prefix(n))
            #expect(throws: ImageError.self) { try KTX2Zstd.decompress(truncated, maxOutput: 4096) }
        }
    }

    @Test func concatenatedFramesResetHistoryAndIgnoreSkippableData() throws {
        let head = rawFrame(Array("ABCDEFGH".utf8))
        let skip = little(UInt32(0x184d_2a5b)) + little(UInt32(4)) + [123, 0, 1, 255]
        func joined(_ distance: UInt8, _ bits: UInt8) -> [UInt8] {
            let body: [UInt8] = [0, 0, 69, 0, 0, 8, 90, 1, 0x54, 1, distance, 0, bits]
            return head + skip + zstdMagic + body
        }
        #expect(try KTX2Zstd.decompress(joined(2, 4), maxOutput: 64) == Array("ABCDEFGHZZZZ".utf8))
        #expect(throws: ImageError.self) { try KTX2Zstd.decompress(joined(3, 8), maxOutput: 64) }
        #expect(throws: ImageError.self) { try KTX2Zstd.decompress(skip, maxOutput: 64) }
        let rle = zstdMagic + [0x20, 5, 43, 0, 0, 123]
        #expect(try KTX2Zstd.decompress(rle, maxOutput: 5) == [123, 123, 123, 123, 123])
    }

    @Test func blockSizeAndWindowBoundDecodedLength() throws {
        func frame(_ window: UInt8, _ code: UInt8, _ bits: [UInt8]) -> [UInt8] {
            let block: [UInt8] = [8, 65, 1, 0x54, 1, 2, code] + bits
            return zstdMagic + [0, window, UInt8(block.count * 8 + 5), 0, 0] + block
        }
        let limit = 256 * 1024
        let full = frame(0x50, 52, [0xfc, 0xff, 4])
        #expect(try KTX2Zstd.decompress(full, maxOutput: limit).count == 128 * 1024)
        let small = frame(0, 45, [0xfc, 9])
        #expect(try KTX2Zstd.decompress(small, maxOutput: limit).count == 1024)
        let huge = zstdMagic + [0xe0] + little(UInt64(512 << 20))
        let overflow = zstdMagic + [0x20, 4, 65, 0, 0] + [UInt8](repeating: 0, count: 8)
        for bad in [frame(0x50, 52, [0xfd, 0xff, 4]), frame(0, 45, [0xfd, 9]), huge, overflow] {
            #expect(throws: ImageError.self) { try KTX2Zstd.decompress(bad, maxOutput: 512 << 20) }
        }
    }
}

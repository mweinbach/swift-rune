import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Shared image page patch proofs")
struct ImageRingPublicationTests {
    private func pixels() -> Pixels {
        .fromRGBA(width: 16, height: 16, rgba: [UInt8](repeating: 255, count: 1_024))
    }

    @Test func peekingIsNonconsumingAndOnlyNewSlotsAreDisjoint() throws {
        let first = pixels()
        let next = pixels()
        defer { withExtendedLifetime((first, next)) {} }
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        let aPlacement = atlas.place(first, drawnSize: [16, 16])
        let a = try #require(aPlacement)
        #expect(atlas.pageNeedsUpload(a.page))
        atlas.drainPageUploads(at: a.page) { _, _, _, _, _ in }
        #expect(!atlas.pageNeedsUpload(a.page))
        var writes: [SIMD4<UInt32>] = [.zero]
        #expect(!atlas.peekPendingWriteRects(a.page, &writes))
        #expect(writes.isEmpty)
        let bPlacement = atlas.place(next, drawnSize: [16, 16])
        let b = try #require(bPlacement)
        #expect(a.page == b.page)
        #expect(atlas.pageWritesAllDisjoint(b.page))
        for _ in 0..<2 {
            #expect(atlas.peekPendingWriteRects(b.page, &writes))
            #expect(writes == [b.rect])
            #expect(!atlas.pageSlotsCoveredBy(b.page, writes))
            #expect(atlas.pageSlotsCoveredBy(b.page, [a.rect, b.rect]))
        }
        #expect(atlas.pageUsedRows(b.page) >= 16)
        atlas.drainPageUploads(at: b.page) { _, _, _, _, _ in }
        let update: SIMD4<UInt32> = [2, 4, 3, 6]
        first.updateRects(width: 16, height: 16, src: [UInt8](repeating: 64, count: 1_024), rects: [update])
        let updatedPlacement = atlas.place(first, drawnSize: [16, 16])
        let updated = try #require(updatedPlacement)
        #expect(updated.rect == a.rect)
        #expect(!atlas.pageWritesAllDisjoint(a.page))
        #expect(atlas.peekPendingWriteRects(a.page, &writes))
        #expect(writes == [[a.rect.x + 2, a.rect.y + 4, 3, 6]])
        var uploaded: [SIMD4<UInt32>] = []
        atlas.drainPageUploads(at: a.page) { x, y, w, h, _ in uploaded.append([x, y, w, h]) }
        #expect(uploaded == writes)
        #expect(!atlas.pageNeedsUpload(a.page))
        #expect(!atlas.pageNeedsUpload(-1))
        #expect(!atlas.peekPendingWriteRects(Int.max, &writes))
        #expect(writes.isEmpty)
    }

    #if DEBUG && !os(WASI)
    private final class Writer: ImageTextureWriter, @unchecked Sendable {
        let features: GpuRequiredFeatures = []
        let workerCount = 1
        private let lock = NSLock()
        private var colors: [SIMD2<UInt32>: UInt8] = [:]

        func color(at rect: SIMD4<UInt32>) -> UInt8? {
            lock.withLock { colors[[rect.x, rect.y]] }
        }

        func encode(_ input: ImageTextureInput, plan: ImageTexturePlan, worker: Int?,
                    halfWritten: (@Sendable () -> Void)?, shouldContinue: () -> Bool) -> [any Sendable]? { nil }

        func encodeDeviceTail(_ tile: DeviceTailTile, origin: SIMD2<UInt32>,
                              target: UploadedImageTexture?, worker: Int) -> (any Sendable)? {
            guard tile.size == [64, 64], let value = tile.bytes.first else { return nil }
            lock.withLock { colors[origin] = value }
            return worker
        }
    }

    @Test func aBusyYoungerReadAllowsTheFirstEightSlotsToBeReused() throws {
        try ImageResidency.$testCoordinator.withValue(ImageBudgetCoordinator()) {
            let writer = Writer()
            let key: UInt64 = 328
            let pool = DeviceTailPool(deviceKey: key, maxTextureDim: 4096, writer: writer)
            let lifetime = GpuImageLifetime()
            defer { pool.clear() }
            func add(_ color: UInt8) throws -> PublishedTail {
                let state = CachedImageState(id: ImageId(bytes: [UInt8](repeating: color, count: 32)))
                let pixels = Pixels()
                defer { withExtendedLifetime(pixels) {} }
                let mip = ImageMipLevel(width: 64, height: 64, rgba: Data(repeating: color, count: 16_384))
                let decoded = DecodedImage(id: "tile", width: 64, height: 64, mips: [mip])
                pixels.setDecoded(decoded)
                let payload = GpuUploadPayload(state: state, pixels: pixels, generation: pixels.generation,
                                               decoded: decoded, gpuOnly: nil)
                let published = pool.publish(payload, worker: 0, alive: lifetime, disabled: [])
                try #require(published)
                return try #require(state.gpu.liveTail(device: key, generation: payload.generation))
            }
            var tails = try (1...16).map { try add(UInt8($0)) }
            let pageID = tails[0].pageID
            let vacated = Set(tails.prefix(8).map(\.rect))
            #expect(vacated.count == 8)
            #expect(tails.allSatisfy { $0.pageID == pageID })
            let texture = try #require(tails[15].pageTexture as? UploadedImageTexture)
            let readers = try #require(texture.tailReaders)
            var initial: DeviceTailRead? = DeviceTailRead(readers: [readers])
            withExtendedLifetime(initial) { tails.removeFirst(8) }
            let younger = DeviceTailRead(readers: [readers])
            initial = nil
            try withExtendedLifetime(younger) {
                #expect(!readers.idle)
                for color in 17...24 { tails.append(try add(UInt8(color))) }
                #expect(tails.allSatisfy { $0.pageID == pageID })
                #expect(Set(tails.suffix(8).map(\.rect)) == vacated)
                for (index, tail) in tails.enumerated() {
                    #expect(writer.color(at: tail.rect) == UInt8(9 + index))
                }
            }
        }
    }
    #endif
}

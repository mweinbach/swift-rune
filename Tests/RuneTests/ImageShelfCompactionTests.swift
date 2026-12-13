import Testing
@testable import Rune

@Suite("Image shelf relocation, aging and content receipts")
struct ImageShelfCompactionTests {
    private func make(_ w: UInt32, _ h: UInt32, _ byte: UInt8 = 129) -> Pixels {
        .fromRGBA(width: w, height: h, rgba: [UInt8](repeating: byte, count: Int(w * h) * 4))
    }

    @discardableResult
    private func place(_ source: Pixels, in atlas: inout ImageAtlas) throws -> SIMD4<UInt32> {
        let size = source.size
        let result = atlas.place(source, drawnSize: [Float(size.width), Float(size.height)])
        return try #require(result?.rect)
    }

    private func paint(_ images: [Pixels], in atlas: inout ImageAtlas) throws {
        for image in images { try place(image, in: &atlas) }
        atlas.endFrame()
    }

    @Test func pageContentReceiptsFollowWritesAndDivergingCopies() {
        var a = ImagePage(width: 4, height: 4)
        var b = a
        var gpu = ImagePage(width: 4, height: 4, retainCpu: false)
        #expect(a.contentGen == 1 && a.pageId != 0 && b.pageId == a.pageId)
        #expect(gpu.pageId != a.pageId)
        _ = a.data.first
        #expect(a.contentGen == 1)
        a.data[0] = 17
        b.data[0] = 99
        #expect(a.contentGen == 2 && b.contentGen > a.contentGen)
        _ = gpu.allocate(width: 4, height: 4)
        let start = gpu.contentGen
        gpu.write([UInt8](repeating: 1, count: 64), x: 0, y: 0, w: 4, h: 4)
        #expect(gpu.contentGen > start)
        let written = gpu.contentGen
        gpu.freeRect(x: 0, y: 0, w: 4)
        #expect(gpu.contentGen > written && gpu.pending.isEmpty)
    }

    @Test func pageZeroRetainsHiddenImagesForExactlyTheirGraceAndRefreshesHolds() throws {
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        let pinned = make(32, 32), flicker = make(32, 32), hidden = make(64, 64, 77)
        let first = atlas.placeAtFilteredHeld(pinned, drawnSize: [32, 32])
        let held = try #require(first?.held)
        try paint([hidden, flicker], in: &atlas)
        #expect(atlas.pages[0].shelves.usedRows == 96)
        for frame in 1...600 {
            let accepted = atlas.holdAll([held])
            #expect(accepted)
            if frame == 300 { try place(flicker, in: &atlas) }
            atlas.endFrame()
            if frame == 599 { #expect(atlas.hasSlot(hidden)) }
        }
        #expect(atlas.hasSlot(flicker) && atlas.canHold(held))
        #expect(!atlas.hasSlot(hidden) && atlas.pages[0].shelves.usedRows == 32)
        atlas.clearPageUploads(at: 0)
        let new = try place(hidden, in: &atlas)
        var writes: [SIMD4<UInt32>] = []
        atlas.drainPageUploads(at: 0) { x, y, w, h, rgba in
            writes.append([x, y, w, h])
            #expect(rgba == hidden.rgbaBytes())
        }
        #expect(writes == [new])
        withExtendedLifetime((pinned, flicker)) {}
    }

    @Test func armedHalfHeightShrinkWaitsForQueuedPatches() throws {
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        let low = make(1_024, 100), burst = make(1_024, 100)
        try paint([low, burst], in: &atlas)
        atlas.drainPageUploads(at: 0) { _, _, _, _, _ in }
        try paint([low], in: &atlas)
        atlas.trimUnused()
        #expect(atlas.pages[0].height == 256)
        low.updateRects(width: 1_024, height: 100, src: [UInt8](repeating: 42, count: 409_600),
                        rects: [[0, 0, 8, 8]])
        try paint([low], in: &atlas)
        atlas.trimUnused()
        #expect(atlas.pages[0].height == 256 && !atlas.pages[0].fullUpload)
        var writes: [SIMD4<UInt32>] = []
        atlas.drainPageUploads(at: 0) { x, y, w, h, bytes in
            writes.append([x, y, w, h])
            #expect(bytes.first == 42)
        }
        #expect(writes == [[0, 0, 8, 8]])
        atlas.trimUnused()
        #expect(atlas.pages[0].height == 128 && atlas.pages[0].fullUpload)
        withExtendedLifetime((low, burst)) {}
    }

    @Test func sparseShelfCanUseSpaceAboveCrowdedFirstBand() throws {
        for (heights, w, h, y) in [([320, 320, 256], 700, 8, 960), ([157], 640, 32, 221)] {
            let low = make(400, 64), high = make(UInt32(w), UInt32(h), 42)
            let spacers = heights.map { make(1_024, UInt32($0)) }
            var atlas = ImageAtlas()
            atlas.setBacking(.gpu)
            try paint([low] + spacers + [high], in: &atlas)
            let initial = try place(high, in: &atlas)
            #expect(initial.y == UInt32(y))
            try paint([low], in: &atlas)
            atlas.trimUnused()
            #expect(!atlas.allShownCurrent)
            try place(low, in: &atlas)
            let new = try place(high, in: &atlas)
            #expect(new == [0, 64, UInt32(w), UInt32(h)])
            atlas.endFrame()
            atlas.trimUnused()
            if y == 221 {
                #expect(atlas.pages[0].height == 256)
                let burst = make(1_024, 80)
                try paint([low, high, burst], in: &atlas)
                low.set(width: 400, height: 64, rgba: [UInt8](repeating: 61, count: 102_400))
                try paint([low, high], in: &atlas)
                atlas.trimUnused()
                #expect(atlas.pages[0].height == 256)
                atlas.trimUnused()
                #expect(atlas.readPageRGBA(at: 0).first == 61)
            }
            #expect(atlas.pages[0].height == 128)
            #expect(atlas.readPageRGBA(at: 0)[64 * 4_096] == 42)
            try paint([low], in: &atlas)
            atlas.trimUnused()
            atlas.trimUnused()
            #expect(atlas.pages[0].height == 64)
            withExtendedLifetime((low, high, spacers)) {}
        }
    }

    @Test func activeCrossfadeOnlyMovesAfterFirstImageLeaves() throws {
        let a = make(640, 360), b = make(640, 360, 72)
        var atlas = ImageAtlas()
        for _ in 0..<6 {
            try paint([a, b], in: &atlas)
            atlas.trimUnused()
            #expect(atlas.allShownCurrent && atlas.pages[0].height == 1_024)
        }
        try paint([b], in: &atlas)
        atlas.trimUnused()
        #expect(!atlas.allShownCurrent)
        let rect = try place(b, in: &atlas)
        #expect(rect.y == 0)
        atlas.endFrame()
        atlas.trimUnused()
        atlas.trimUnused()
        #expect(atlas.pages[0].height == 512 && atlas.readPageRGBA(at: 0).first == 72)
        withExtendedLifetime((a, b)) {}
    }

    @Test func restingBandSlidePreservesPatchesAndInvalidatesOldHolds() throws {
        for backing in [ImageAtlas.Backing.cpu, .gpu] {
            var atlas = ImageAtlas()
            atlas.setBacking(backing)
            let a = make(640, 360), b = make(640, 360, 72)
            try paint([a, b], in: &atlas)
            let bytes = [UInt8](repeating: 95, count: 640 * 360 * 4)
            b.updateRects(width: 640, height: 360, src: bytes, rects: [[2, 3, 4, 5]])
            let next = atlas.placeAtFilteredHeld(b, drawnSize: [640, 360])
            let old = try #require(next?.held)
            atlas.endFrame()
            let changes = atlas.restWithMoves()
            #expect(changes == [RelocatedSlot(page: 0, old: [0, 360, 640, 360], new: [0, 0, 640, 360])])
            #expect(atlas.layoutGen == 1 && !atlas.canHold(old))
            #expect(atlas.pages[0].height == 512 && atlas.pages[0].dirty == 0..<512)
            let rgba = atlas.readPageRGBA(at: 0)
            #expect(rgba.first == 72 && rgba[(3 * 1_024 + 2) * 4] == 95)
            #expect(atlas.pages[0].pending.allSatisfy { $0.slot.y == 0 })
            let unchanged = atlas.restWithMoves()
            #expect(unchanged.isEmpty && atlas.layoutGen == 1)
            withExtendedLifetime((a, b)) {}
        }
    }

    @Test func repackFragmentedShelvesOnlyWhenRoundedHeightImproves() throws {
        let a = make(640, 360), b = make(640, 360, 67), thumb = make(200, 200, 83)
        var atlas = ImageAtlas()
        try paint([a, thumb, b], in: &atlas)
        try paint([thumb, b], in: &atlas)
        let moved = atlas.restWithMoves()
        #expect(moved == [RelocatedSlot(page: 0, old: [0, 360, 640, 360], new: [0, 0, 640, 360])])
        #expect(atlas.pages[0].height == 512 && atlas.pages[0].shelves.usedRows == 360)
        let rgba = atlas.readPageRGBA(at: 0)
        #expect(rgba[0] == 67 && rgba[640 * 4] == 83)
        var small = ImageAtlas()
        let left = make(640, 24), right = make(640, 24)
        try paint([left, right], in: &small)
        try paint([right], in: &small)
        let same = small.restWithMoves()
        let rect = try place(right, in: &small)
        #expect(same.isEmpty && small.layoutGen == 0 && rect.y == 24)
        withExtendedLifetime((a, b, thumb, left, right)) {}
    }
}

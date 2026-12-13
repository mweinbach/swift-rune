import Testing
@testable import Rune

@Suite("Image atlas pressure and growth")
struct ImageAtlasTrimTests {
    private func make(_ w: UInt32, _ h: UInt32) -> Pixels {
        .fromRGBA(width: w, height: h, rgba: [UInt8](repeating: 129, count: Int(w * h) * 4))
    }

    @discardableResult
    private func place(_ source: Pixels, in atlas: inout ImageAtlas) -> PlacedImage? {
        let size = source.size
        return atlas.place(source, drawnSize: SIMD2(Float(size.width), Float(size.height)))
    }

    @Test func sustainedDrawingShrinksAtFourTimesRoundedHeightOnly() {
        for (keptRows, otherRows, expected) in [(18, 768, 64), (160, 200, 512)] {
            let kept = make(1_024, UInt32(keptRows)), other = make(1_024, UInt32(otherRows))
            var atlas = ImageAtlas()
            atlas.setBacking(.gpu)
            place(kept, in: &atlas)
            place(other, in: &atlas)
            atlas.endFrame()
            let before = atlas.pages[0].height
            place(kept, in: &atlas)
            atlas.endFrame()
            atlas.clearPageUploads(at: 0)
            atlas.trimUnused()
            #expect(atlas.pages[0].height == UInt32(expected))
            #expect(atlas.hasSlot(kept) && !atlas.hasSlot(other))
            let bounds = SIMD4<UInt32>(0, 0, IMAGE_ATLAS_SIZE, UInt32(expected))
            let page = DirtyAtlasRect(page: 0, rect: bounds, slot: bounds)
            #expect(atlas.dirtyImages == (before != UInt32(expected) ? .rects([page]) : .none))
            withExtendedLifetime(other) {}
        }
    }

    @Test func droppedOwnerOfShownSlotPreventsUnrecoverableGpuShrink() {
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        var transient: Pixels? = make(18, 18)
        let large = make(1_024, 768)
        place(transient!, in: &atlas)
        place(large, in: &atlas)
        atlas.endFrame()
        place(transient!, in: &atlas)
        atlas.endFrame()
        transient = nil
        atlas.clearPageUploads(at: 0)
        atlas.trimUnused()
        #expect(atlas.slotCount == 1 && atlas.pages[0].height == 1_024)
        #expect(atlas.dirtyImages.isNone)
    }

    @Test func sparseHighSlotRelocationDefersOldRegionAndForcesCompleteUpload() throws {
        let fillers = (0..<3).map { _ in make(1_024, 256) }
        let kept = make(32, 32)
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        for filler in fillers { place(filler, in: &atlas) }
        let first = place(kept, in: &atlas)
        #expect(first?.rect.y == 768)
        atlas.endFrame()
        place(kept, in: &atlas)
        atlas.endFrame()
        atlas.clearPageUploads(at: 0)
        atlas.trimUnused()
        #expect(!atlas.allShownCurrent && atlas.pages[0].height == 1_024)
        kept.updateRects(width: 32, height: 32, src: [UInt8](repeating: 42, count: 4_096),
                         rects: [SIMD4(0, 0, 2, 2)])
        let next = place(kept, in: &atlas)
        let placement = try #require(next)
        #expect(placement.rect == SIMD4(0, 0, 32, 32))
        #expect(atlas.pages[0].shelves.usedRows == 800)
        var uploads: [SIMD4<UInt32>] = []
        atlas.drainPageUploads(at: 0) { x, y, w, h, bytes in
            uploads.append(SIMD4(x, y, w, h))
            #expect(bytes == kept.rgbaBytes())
        }
        #expect(uploads == [placement.rect])
        atlas.endFrame()
        #expect(atlas.pages[0].shelves.usedRows == 32)
        atlas.trimUnused()
        #expect(atlas.pages[0].height == IMAGE_PAGE_START_ROWS && atlas.hasSlot(kept))
        withExtendedLifetime(fillers) {}
    }

    @Test func unmovableHighSlotNeverInvalidatesRetainedPlacement() throws {
        // Keep band zero too narrow *and* occupy the entire lower half.
        // Empty intervening bands can now be reused on trim.
        let low = make(400, 512), high = make(700, 8)
        let fillers = [make(1_024, 448)]
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        place(low, in: &atlas)
        for filler in fillers { place(filler, in: &atlas) }
        let first = place(high, in: &atlas)
        atlas.endFrame()
        place(low, in: &atlas)
        #expect(first?.rect == SIMD4(0, 960, 700, 8))
        #expect(atlas.pages[0].height == IMAGE_ATLAS_SIZE)
        let highPlacement = atlas.placeAtFilteredHeld(high, drawnSize: SIMD2(700, 8))
        let token = try #require(highPlacement?.held)
        atlas.endFrame()
        atlas.trimUnused()
        #expect(token.placed == first && atlas.canHold(token) && atlas.allShownCurrent)
        withExtendedLifetime((low, high, fillers)) {}
    }

    @Test func highSlotAboveAnEmptyBandRegainsItsReceiptAtTheNewPosition() throws {
        let low = make(1_000, 256), high = make(64, 64)
        let fillers = [make(1_024, 256), make(1_024, 256), make(1_024, 192)]
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        let fixed = place(low, in: &atlas)
        for filler in fillers { place(filler, in: &atlas) }
        let first = place(high, in: &atlas)
        atlas.endFrame()
        #expect(place(low, in: &atlas) == fixed)
        let highPlacement = atlas.placeAtFilteredHeld(high, drawnSize: SIMD2(64, 64))
        let token = try #require(highPlacement?.held)
        atlas.endFrame()
        #expect(token.placed == first && atlas.canHold(token) && atlas.allShownCurrent)
        atlas.trimUnused()
        #expect(!atlas.canHold(token) && !atlas.allShownCurrent)
        #expect(place(low, in: &atlas) == fixed)
        let second = atlas.placeAtFilteredHeld(high, drawnSize: SIMD2(64, 64))
        let moved = try #require(second?.held)
        #expect(moved.placed.rect == SIMD4(0, 256, 64, 64))
        atlas.endFrame()
        #expect(atlas.allShownCurrent && atlas.canHold(moved) && !atlas.canHold(token))
        withExtendedLifetime((low, high, fillers)) {}
    }

    @Test func growthCopyIsValidForOneRendererDrain() {
        let first = make(64, 64), second = make(256, 256)
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        place(first, in: &atlas)
        #expect(!atlas.canCopyRowsOnGrow(at: 0))
        atlas.clearPageUploads(at: 0)
        place(second, in: &atlas)
        #expect(atlas.pages[0].height == 512 && atlas.canCopyRowsOnGrow(at: 0))
        var partial: [UInt32] = []
        atlas.drainPageUploads(at: 0) { _, _, w, _, _ in partial.append(w) }
        #expect(partial == [256] && !atlas.canCopyRowsOnGrow(at: 0))
        var full: [UInt32] = []
        atlas.drainPageUploads(at: 0, forceFull: true) { _, _, w, _, _ in full.append(w) }
        #expect(full.sorted() == [64, 256])
        withExtendedLifetime((first, second)) {}
    }
}

import Testing
@testable import Rune

@Suite("Retained image cache limits", .serialized)
struct ImageAtlasBudgetTests {
    private func pixels(_ side: Int, _ marker: UInt8) -> Pixels {
        var rgba = [UInt8](repeating: 255, count: 4 * side * side)
        rgba[0] = marker
        return .fromRGBA(width: UInt32(side), height: UInt32(side), rgba: rgba)
    }

    @discardableResult
    private func place(_ image: Pixels, in atlas: inout ImageAtlas) throws -> PlacedImage {
        let dimensions = image.size
        let result = atlas.place(image, drawnSize: SIMD2(Float(dimensions.width), Float(dimensions.height)))
        return try #require(result)
    }

    private func expectReupload(
        _ image: Pixels, marker: UInt8, in atlas: inout ImageAtlas
    ) throws {
        #expect(!atlas.hasSlot(image))
        for page in atlas.pages.indices { atlas.clearPageUploads(at: page) }
        let placement = try place(image, in: &atlas)
        let page = atlas.pages[placement.page]
        #expect(page.dirty != nil)
        let offset = Int((placement.rect.y * page.width + placement.rect.x) * 4)
        #expect(Array(page.data[offset..<(offset + 4)]) == [marker, 255, 255, 255])
    }

    @Test func shelfUsageTracksShownFramesAndExcludesSpareRows() throws {
        let image = pixels(20, 17)
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        try place(image, in: &atlas)
        #expect(atlas.pages[0].isShown)
        #expect(atlas.pages[0].usedPixelBytes == 1_024 * 20 * 4)
        #expect(atlas.pages[0].pixelBytes == 1_024 * 64 * 4)
        #expect(atlas.pages[0].cpuBytes == 0)
        atlas.endFrame()
        #expect(atlas.pages[0].isShown)
        atlas.endFrame()
        #expect(!atlas.pages[0].isShown && atlas.pages[0].usedPixelBytes == 1_024 * 20 * 4)
        atlas.rest()
        #expect(atlas.pages.isEmpty)
        #expect(ImagePage(width: .max, height: .max, retainCpu: false).pixelBytes == Int.max)
        withExtendedLifetime(image) {}
    }

    @Test func burstMayExceedCapacityOnlyUntilItStopsBeingDisplayed() throws {
        #expect(IMAGE_ATLAS_MAX_PAGES == 10 && IMAGE_ATLAS_MAX_BYTES == 40 * 1_024 * 1_024)
        let count = IMAGE_ATLAS_MAX_PAGES + 4
        let pins = (0..<count).map { pixels(64, UInt8($0)) }
        let large = (0..<count).map { pixels(900, UInt8($0 + 55)) }
        var atlas = ImageAtlas()
        for i in pins.indices {
            try place(pins[i], in: &atlas)
            try place(large[i], in: &atlas)
        }
        atlas.endFrame()
        #expect(atlas.pages.count >= count)
        #expect(large.allSatisfy { atlas.hasSlot($0) })
        for _ in 0..<2 {
            for pin in pins { try place(pin, in: &atlas) }
            atlas.endFrame()
            #expect(atlas.pages.reduce(0) { $0 + $1.cpuBytes } <= IMAGE_ATLAS_MAX_BYTES)
        }
        #expect(atlas.pages.count <= IMAGE_ATLAS_MAX_PAGES)
        try expectReupload(large[0], marker: 55, in: &atlas)
        withExtendedLifetime((pins, large)) {}
    }

    @Test func keepingEarlierThumbnailsAliveDoesNotPinTheirPage() throws {
        var atlas = ImageAtlas()
        let pins = (0..<IMAGE_ATLAS_MAX_PAGES).map { pixels(64, UInt8($0)) }
        var live: [Pixels] = []
        for pin in pins {
            try place(pin, in: &atlas)
            for _ in 0..<12 {
                let item = pixels(256, UInt8(live.count))
                try place(item, in: &atlas)
                live.append(item)
            }
        }
        atlas.endFrame()
        for pin in pins { try place(pin, in: &atlas) }
        atlas.endFrame()
        for _ in 0..<10 {
            for pin in pins { try place(pin, in: &atlas) }
            for _ in 0..<4 {
                let item = pixels(256, UInt8(live.count))
                try place(item, in: &atlas)
                live.append(item)
            }
            atlas.endFrame()
            #expect(atlas.pages.count <= IMAGE_ATLAS_MAX_PAGES)
            #expect(atlas.pages.reduce(0) { $0 + $1.cpuBytes } <= IMAGE_ATLAS_MAX_BYTES)
        }
        withExtendedLifetime((pins, live)) {}
    }

    @Test func iconSlotPressureEvictsOldestUnshownHandles() throws {
        #expect(IMAGE_ATLAS_MAX_SLOTS == 2_560)
        var atlas = ImageAtlas()
        let anchor = pixels(16, 255)
        var live: [Pixels] = []
        for _ in 0..<40 {
            try place(anchor, in: &atlas)
            for i in 0..<128 {
                let item = pixels(16, UInt8(i))
                try place(item, in: &atlas)
                live.append(item)
            }
            atlas.endFrame()
            #expect(atlas.hasSlot(anchor))
            #expect(atlas.slotCount <= IMAGE_ATLAS_MAX_SLOTS)
            #expect(atlas.pages.count <= IMAGE_ATLAS_MAX_PAGES)
            #expect(atlas.pages.reduce(0) { $0 + $1.cpuBytes } <= IMAGE_ATLAS_MAX_BYTES)
        }
        try expectReupload(live[0], marker: 0, in: &atlas)
        withExtendedLifetime((anchor, live)) {}
    }
}

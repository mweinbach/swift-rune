import Testing
@testable import Rune

@Suite("Per-frame glyph slot accounting")
struct GlyphShelfResidencyTests {
    private func reserve(_ atlas: GlyphAtlas, _ side: Int) throws -> GlyphAtlas.Entry {
        try #require(atlas.placeMask(width: side, height: side, bitmap: [UInt8](repeating: 255, count: side * side)))
    }

    private func fillThreePages(_ atlas: GlyphAtlas) throws {
        for _ in 0..<3 { _ = try reserve(atlas, 96) }
        try #require(atlas.pageCount == 3)
    }

    @Test func repeatedMasksDoNotKeepAnOverflowPageAlive() throws {
        let atlas = GlyphAtlas(width: 128, height: 128)
        let small = try reserve(atlas, 8)
        try fillThreePages(atlas)
        atlas.beginFrame()
        try #require(atlas.pageCount == 3)
        for _ in 0..<4600 { atlas.touchMask(small) }
        #expect(atlas.liveMaskTexels(on: 0) == 64)
        atlas.beginFrame()
        #expect(atlas.pageCount == GlyphAtlas.maxSteadyPages)
    }

    @Test func equalSizesAndEqualColumnsOnDifferentRowsAreSeparateSlots() throws {
        let atlas = GlyphAtlas(width: 38, height: 96)
        let a = try reserve(atlas, 16), b = try reserve(atlas, 16), c = try reserve(atlas, 16)
        #expect(a.pixelOrigin != b.pixelOrigin)
        #expect(a.pixelOrigin.x == c.pixelOrigin.x && a.pixelOrigin.y != c.pixelOrigin.y)
        atlas.touchMask(a)
        atlas.touchMask(b)
        #expect(atlas.liveMaskTexels(on: 0) == 768)
        atlas.beginFrame()
        atlas.touchMask(c)
        atlas.touchMask(a)
        atlas.touchMask(c)
        #expect(atlas.liveMaskTexels(on: 0) == 512)
        atlas.evictPage(0)
        _ = try reserve(atlas, 16)
        #expect(atlas.liveMaskTexels(on: 0) == 256)
    }

    @Test func discardingAnUntouchedSlotDoesNotReduceTheLiveArea() {
        let slots = GlyphShelfTouches(width: 2048)
        for x in [1, 129, 2045] { slots.insert(x: x, y: 1, area: 2) }
        slots.endFrame()
        slots.touch(x: 1, y: 1, area: 2)
        slots.touch(x: 2045, y: 1, area: 2)
        slots.forget(x: 129, y: 1, area: 2)
        #expect(slots.packed == 4 && slots.live == 4)
        slots.forget(x: 1, y: 1, area: 2)
        #expect(slots.packed == 2 && slots.live == 2)
        slots.estimate(.max)
        #expect(slots.live == 2)
    }

    @Test func denseReplayKeepsThreePagesWithoutCountingDuplicates() throws {
        let atlas = GlyphAtlas(width: 128, height: 128)
        try fillThreePages(atlas)
        let resets = atlas.resets
        for _ in 0..<6 {
            atlas.beginFrame()
            #expect(atlas.pageCount == 3 && atlas.resets == resets)
            for page: UInt16 in 0..<3 {
                atlas.touch(page: page, texels: 96 * 96)
                atlas.touch(page: page, texels: 96 * 96)
                #expect(atlas.liveMaskTexels(on: Int(page)) == 96 * 96)
            }
        }
        atlas.beginFrame()
        atlas.beginFrame()
        #expect(atlas.pageCount == GlyphAtlas.maxSteadyPages)
    }

    @Test func aggregateEstimatesNeverExceedPackedMasks() throws {
        let atlas = GlyphAtlas(width: 128, height: 128)
        let small = try reserve(atlas, 24)
        atlas.beginFrame()
        atlas.touch(page: 0, texels: .max)
        atlas.touch(page: 0, texels: 24 * 24)
        atlas.touchMask(small)
        #expect(atlas.liveMaskTexels(on: 0) == 24 * 24)
    }

    @Test func onlyIdleUnpinnedSecondaryPagesCanBeDiscarded() throws {
        let atlas = GlyphAtlas(width: 128, height: 128)
        try fillThreePages(atlas)
        #expect(!atlas.gpuPageEvictable(2))
        atlas.beginFrame()
        #expect(!atlas.gpuPageEvictable(1))
        atlas.touch(page: 0, texels: 96 * 96)
        atlas.beginFrame()
        #expect(atlas.gpuPageEvictable(1) && atlas.gpuPageEvictable(2))
        atlas.touch(page: 2, texels: 96 * 96)
        #expect(!atlas.gpuPageEvictable(2))
        atlas.beginFrame(pinnedMask: 1 << 2)
        #expect(!atlas.gpuPageEvictable(2))
        atlas.beginFrame(pinnedMask: 1 << 2)
        #expect(!atlas.gpuPageEvictable(2))
        #expect(!atlas.gpuPageEvictable(0))
        atlas.beginFrame()
        #expect(atlas.pageCount == GlyphAtlas.maxSteadyPages)
        #expect(atlas.gpuPageEvictable(2))
    }

    @Test func animatedIconRewriteAndRepeatedReadsKeepOneBorderedSlot() throws {
        let atlas = GlyphAtlas(width: 64, height: 64)
        let px = [UInt8](repeating: 255, count: 64)
        let slot = try #require(atlas.putBordered(px: 8, coverage: px))
        _ = try reserve(atlas, 10)
        atlas.beginFrame()
        for _ in 0..<10 {
            #expect(atlas.writeBordered(slot: slot, px: 8, coverage: px))
            atlas.touchMask(slot)
        }
        #expect(atlas.liveMaskTexels(on: 0) == 100)
    }

    @Test func directAndCachedGlyphsUseTheSameSlots() throws {
        let system = TextSystem()
        let atlas = system.glyphAtlas
        func layout() -> TextLayoutBox {
            system.layoutKeyed(text: "AAAA", style: TextStyle(size: 20, weight: 400), maxWidth: nil,
                               pixelScale: 1, emitGlyphs: true)
        }
        let first = layout()
        try #require(!first.shaped.glyphs.isEmpty)
        let drawn = atlas.liveMaskTexels(on: 0)
        try #require(drawn > 0)
        for _ in 0..<3 {
            #expect(layout() === first)
            #expect(atlas.liveMaskTexels(on: 0) == drawn)
            atlas.beginFrame()
        }
    }
}

extension GlyphShelfResidencyTests {
    @Test func gpuResidencyDistinguishesWrittenRowsFromLivePins() throws {
        let atlas = GlyphAtlas(width: 128, height: 128)
        try fillThreePages(atlas)
        let bytes = UInt64(128 * 128)
        var resources = GpuResourceUsage()
        resources[.glyphAtlas].add(bytes: bytes * 3, count: 3)
        resources.glyphPageSizes = Array(repeating: [128, 128], count: 3)
        func sample() -> WindowResidency {
            resources.residencySample(detail: .owners, glyphs: atlas).residency
        }
        let hot = sample()[.gpuGlyphAtlas]
        #expect(hot.pinnedBytes == bytes * 3 && hot.evictableBytes == 0)
        atlas.beginFrame()
        #expect(sample()[.gpuGlyphAtlas] == hot)
        atlas.touch(page: 0, texels: 96 * 96)
        atlas.beginFrame()
        let idle = sample()[.gpuGlyphAtlas]
        #expect(idle.pinnedBytes == bytes && idle.evictableBytes == bytes * 2)
        let rows = (0..<3).reduce(0) { $0 + atlas.pageUsedRows($1) }
        #expect(idle.usedBytes == UInt64(rows * 128))
        #expect(idle.usedBytes > idle.pinnedBytes)
        #expect(idle.checkInvariants())
        atlas.touch(page: 2, texels: 96 * 96)
        let retouched = sample()[.gpuGlyphAtlas]
        #expect(retouched.pinnedBytes == bytes * 2 && retouched.evictableBytes == bytes)
        #expect(retouched.usedBytes == idle.usedBytes)
    }
}

extension GlyphShelfResidencyTests {
    #if !os(WASI)
    @Test func desktopLCDHasThreeSteadyPagesAndProtectsHotChrome() throws {
        let atlas = GlyphAtlas(width: 128, height: 128)
        atlas.setLCD(true)
        try fillThreePages(atlas)
        // Open and remove a fourth page to mark all earlier shelves full.
        _ = try reserve(atlas, 96)
        atlas.evictPage(3)
        atlas.beginFrame()
        atlas.touch(page: 0, texels: 4_600)
        atlas.touch(page: 2, texels: 2_300)
        let before = atlas.pageGens()
        let global = atlas.globalClock, resets = atlas.resets
        atlas.beginFrame()
        #expect(atlas.pageCount == 3)
        #expect(atlas.resets == resets + 1)
        #expect(atlas.pageEpoch(0) == before[0])
        #expect(atlas.pageEpoch(1) != before[1])
        #expect(atlas.pageEpoch(2) == before[2])
        #expect(atlas.pageGens().dropFirst(3).allSatisfy { $0 == 0 })
        #expect(atlas.globalClock == global)
    }

    @Test func midFrameLCDReplacementUsesPreviousVisibleTexels() throws {
        let atlas = GlyphAtlas(width: 128, height: 128)
        atlas.setLCD(true)
        try fillThreePages(atlas)
        atlas.beginFrame()
        for (page, area) in [4_000, 300, 2_000].enumerated() {
            atlas.touch(page: UInt16(page), texels: UInt32(area))
        }
        atlas.beginFrame()
        let before = atlas.pageGens()
        let replacement = try reserve(atlas, 96)
        #expect(replacement.page == 1)
        #expect(atlas.pageCount == 3)
        #expect(atlas.pageEpoch(0) == before[0])
        #expect(atlas.pageEpoch(1) != before[1])
        #expect(atlas.pageEpoch(2) == before[2])
    }
    #endif

    @Test func emissionAndPageWitnessesDistinguishLocalEvictionFromReset() throws {
        let atlas = GlyphAtlas(width: 128, height: 128)
        let system = TextSystem(glyphAtlas: atlas)
        _ = try reserve(atlas, 96)
        let snapshot = atlas.framePages()
        let local = system.emitKey(), global = system.emitKeyGlobal()
        let first = atlas.pageGens()
        #expect(first.count == GlyphAtlas.maxOverflowPages && first[0] > 0)
        #expect(first.dropFirst().allSatisfy { $0 == 0 })
        _ = try reserve(atlas, 96)
        let appended = atlas.framePages()
        #expect(system.emitKey() != local)
        #expect(system.emitKeyGlobal() == global)
        #expect(appended.globalClock == snapshot.globalClock)
        #expect(appended.pageEpochs == Array(atlas.pageGens().prefix(2)))
        #expect(appended.pageEpochs[0] == snapshot.pageEpochs[0])
        atlas.evictPage(1)
        #expect(system.emitKeyGlobal() == global)
        #expect(atlas.pageEpoch(1) != appended.pageEpochs[1])
        atlas.resetAll()
        #expect(system.emitKeyGlobal() != global)
        #expect(atlas.globalClock != snapshot.globalClock)
    }
}

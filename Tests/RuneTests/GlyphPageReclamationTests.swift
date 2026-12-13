import Testing
@testable import Rune

@Suite("Cold glyph page reclamation")
struct GlyphPageReclamationTests {
    @Test func coldTrimDropsIdleOverflowAndPreservesActivePageZero() throws {
        let atlas = GlyphAtlas(width: 32, height: 64)
        let text = TextSystem(glyphAtlas: atlas)
        let first = try #require(atlas.placeMask(width: 30, height: 62, bitmap: [UInt8](repeating: 9, count: 30 * 62)))
        let next = try #require(atlas.placeMask(width: 30, height: 8, bitmap: [UInt8](repeating: 3, count: 30 * 8)))
        try #require(first.page == 0 && next.page == 1)
        for i in 0..<atlas.pageCount { _ = atlas.takeDirtyRect(i) }
        let generation = atlas.pageEpoch(0)
        atlas.beginFrame()
        atlas.touch(page: 0, texels: 30 * 62)
        text.trimAfterViewClose()
        #expect(atlas.pageCount == 2)
        atlas.beginFrame()
        atlas.touch(page: 0, texels: 30 * 62)
        text.trimAfterViewClose()
        #expect(atlas.pageCount == 1)
        #expect(atlas.pageEpoch(0) == generation)
    }

    @Test func spareOverflowIsRetiredOnlyAfterTheLastUploadAndFrame() throws {
        let atlas = GlyphAtlas(width: 128, height: 128)
        let text = TextSystem(glyphAtlas: atlas)
        let bytes = [UInt8](repeating: 239, count: 96 * 96)
        for _ in 0..<2 { _ = try #require(atlas.placeMask(width: 96, height: 96, bitmap: bytes)) }
        try #require(atlas.pageCount == 2)
        let before = atlas.pageEpoch(1)
        atlas.beginFrame()
        #expect(!text.trimClosedGlyphPages())
        atlas.beginFrame()
        #expect(!text.trimClosedGlyphPages())
        _ = try #require(atlas.takeDirtyRect(1))
        #expect(text.trimClosedGlyphPages())
        #expect(atlas.pageCount == 1)
        #expect(atlas.pageEpoch(1) != before)
        #expect(!text.trimClosedGlyphPages())
    }

    @Test func tallPrimaryShelfRetainsRecentContentAndHonorsDirtyRows() throws {
        for width in [8, 96] {
            let atlas = GlyphAtlas(width: 128, height: 1152)
            let text = TextSystem(glyphAtlas: atlas)
            _ = try #require(atlas.placeMask(width: width, height: 1024,
                                             bitmap: [UInt8](repeating: 127, count: width * 1024)))
            let before = atlas.pageEpoch(0)
            atlas.beginFrame()
            atlas.beginFrame()
            #expect(!text.restReclaimingGlyphPages())
            #expect(atlas.pageUsedRows(0) >= 1024)
            _ = try #require(atlas.takeDirtyRect(0))
            let reclaimed = text.restReclaimingGlyphPages()
            #expect(reclaimed == (width == 8))
            #expect((atlas.pageEpoch(0) != before) == reclaimed)
            #expect((atlas.pageUsedRows(0) == 0) == reclaimed)
        }
    }

    @Test func reclamationInvalidatesTheIdleFrameAndSchedulesOneCommit() {
        let runtime = Runtime(state: (), viewport: Vec2(64, 64), pixelScale: 1) { _, _ in
            col().sizeFull().fill(.white)
        }
        _ = runtime.frame(at: 0)
        let commits = runtime.commitCount
        let serial = runtime.cyclePaint.serial
        runtime.invalidateReclaimedGlyphPaint()
        #expect(runtime.needsCommit)
        #expect(runtime.idlePaint.stamp == nil)
        #expect(runtime.cyclePaint.serial != serial)
        _ = runtime.frame(at: 1.0 / 60)
        #expect(runtime.commitCount == commits + 1)
        #expect(!runtime.needsCommit)
    }

    @Test func softwareRendererDrainsDeferredCoverageBeforeUpload() throws {
        let atlas = GlyphAtlas(width: 64, height: 64)
        let glyph = atlas.withOutlineStore { store in
            store.nativeGlyph(.init(font: 2, glyph: 7)) {
                NativeOutlinePath(commands: [
                    .moveTo(SIMD2(0, 0)), .lineTo(SIMD2(8, 0)), .lineTo(SIMD2(8, 8)),
                    .lineTo(SIMD2(0, 8)), .close
                ], upem: 12)
            }
        }
        guard case .outline(let shape) = glyph else { Issue.record("Missing test glyph"); return }
        let fill = OutlineFillParams(record: shape.record, scale: 1, radius: 0, pen: SIMD2(2.5, 10.75))
        atlas.defersOutlineMasks = true
        _ = try #require(atlas.placeOutlineMask(width: 16, height: 16, fill: fill))
        #expect(atlas.hasPendingFills)
        #expect(!atlas.flushCPUOnlyFills())
        #expect(atlas.flushAllFillsOnCPU())
        #expect(!atlas.hasPendingFills)
        #expect(!atlas.flushAllFillsOnCPU())
        #expect(!atlas.ensureCPUOutlines())
        #expect(atlas.atlas.texels.contains { $0 > 0 })
    }
}

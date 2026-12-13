import Testing
import RuneRef
@testable import Rune

@Suite("Glyph texture row residency")
struct GlyphTextureRowsTests {
    private func glyph(x: Int, y: Int, page: Int = 0) -> RenderInstance {
        RenderInstance(rect: SIMD4(0, 0, 4, 4), fill: SIMD4(repeating: 1),
                       params: SIMD4(0, KIND_GLYPH, Float(page), 1),
                       uv: SIMD4(Float(x), Float(y), 0, 0))
    }

    private func publish(_ atlas: GlyphAtlas, _ sample: RenderInstance) -> RenderFrame {
        let pages = atlas.framePages()
        var frame = RenderFrame(width: 4, height: 4, clearColor: .zero, glyphs: pages.bases[0],
                                glyphPages: pages.bases.count > 1 ? pages.bases : [],
                                glyphGeneration: pages.generation, instances: [sample])
        frame.glyphPageRevisions = pages.revisions
        frame.rawGlyphPageRevisions = pages.rawRevisions
        frame.glyphPagePatches = pages.patches
        frame.rawGlyphPagePatches = pages.rawPatches
        frame.glyphPageRows = pages.pageRows
        frame.baseGlyphUsedRows = pages.baseUsedRows
        return frame
    }

    @Test func pageZeroSurvivesEmptyWarmupAndReclaimsOversizedShelves() {
        var state = GlyphTextureRows()
        func prepare(_ shelf: Int) -> Int {
            state.prepare(0, width: 32, height: 2048,
                          rows: GlyphPageRows(shelf: shelf, external: 0, pending: 0))
            return state.pages[0].height
        }
        let startup = Int(ATLAS_PAGE0_START_ROWS)
        #expect(prepare(0) == startup)
        #expect(prepare(0) == startup)
        #expect(prepare(1100) == 2048)
        #expect(prepare(0) == startup)
        #expect(prepare(10) == startup)
        state.trimmed(0)
        #expect(prepare(10) == 256)
        #expect(prepare(290) == max(startup, 512))
    }

    @Test func liveShelvesGrowIndependentlyAndHaveFourfoldTrimHysteresis() {
        var state = GlyphTextureRows()
        func prepare(_ page: Int, shelf: Int, external: Int = 0, pending: Int = 0) {
            state.prepare(page, width: 32, height: 2048,
                          rows: GlyphPageRows(shelf: shelf, external: external, pending: pending))
        }
        prepare(0, shelf: 14)
        prepare(1, shelf: 257)
        #expect(state.pages.map(\.height) == [Int(ATLAS_PAGE0_START_ROWS), 512])
        prepare(1, shelf: 1)
        #expect(!state.pages[1].trimCandidate)
        prepare(0, shelf: 1025)
        prepare(0, shelf: 512)
        #expect(state.pages[0].trimCandidate)
        state.trimmed(0)
        #expect(state.pages[0].height == 512 && state.pages[0].used == 512)
        prepare(1, shelf: 0, pending: 1280)
        prepare(1, shelf: 0, external: 1280)
        #expect(!state.pages[1].trimCandidate && state.pages[1].used == 2048)
        prepare(1, shelf: 0)
        #expect(state.pages.map(\.height) == [512, 256])
        state.prepare(0, width: 32, height: 617, rows: nil)
        #expect(state.pages[0].height == 617)
        state.prepare(1, width: 32, height: 88, rows: GlyphPageRows(shelf: 45, external: 0, pending: 0))
        #expect(state.pages[1].height == 88)
    }

    @Test func directRowHighWaterResetsOnlyWithItsShelf() throws {
        let atlas = GlyphAtlas(width: 64, height: 2048)
        atlas.evictPage(0)
        #expect(atlas.withMutablePageData(0, dirtyRows: 1365..<1370) { $0[1368 * 64 + 7] = 197 })
        #expect(atlas.takeDirtyRect(0) == SIMD4(0, 1365, 64, 1370))
        #expect(atlas.withMutablePageData(0, dirtyRows: 1..<2) { $0[64 + 7] = 231 })
        _ = atlas.takeDirtyRect(0)
        atlas.trimUnused()
        atlas.releaseCPUPages()
        #expect(atlas.framePages().pageRows[0].external == 1370)
        let pixels = try #require(atlas.pageData(0))
        try #require(pixels.count >= 64 * 1370)
        #expect(pixels[1368 * 64 + 7] == 197 && pixels[64 + 7] == 231)
        atlas.resendRows()
        #expect(atlas.takeDirtyRect(0) == SIMD4(0, 0, 64, 1370))
        atlas.evictPage(0)
        #expect(atlas.framePages().pageRows[0].required == 0)
    }

    @Test func publicEditsCannotKeepAnUntrustedPrefix() throws {
        let atlas = GlyphAtlas(width: 64, height: 1024)
        _ = try #require(atlas.placeMask(width: 4, height: 4, bitmap: [UInt8](repeating: 231, count: 16)))
        var frame = publish(atlas, glyph(x: 1, y: 1))
        var rows = GlyphTextureRows()
        rows.prepare(frame)
        #expect(rows.pages[0].height == Int(ATLAS_PAGE0_START_ROWS))
        #expect(frame.glyphs.height == 1024 && frame.glyphs.texels.count == 65536)
        frame.instances = [glyph(x: 1, y: 900)]
        rows.prepare(frame)
        #expect(rows.pages[0].height == 1024)
    }

    #if canImport(CRuneOffscreenGL) || canImport(Metal)
    @Test func explicitRowsSurviveIdleResendTrimAndDeviceReplacement() throws {
        let renderer = try OffscreenGPURenderer()
        let atlas = GlyphAtlas(width: 32, height: 2048)
        #expect(atlas.withMutablePageData(0, dirtyRows: 300..<320) {
            for index in (300 * 32)..<(320 * 32) { $0[index] = 207 }
        })
        let sample = glyph(x: 6, y: 310)
        let first = publish(atlas, sample)
        let visible = try renderer.renderOffscreen(first)
        #expect(visible.pixel(x: 1, y: 2).w == 207)
        #expect(renderer.gpuResourceUsage().bytes(.glyphAtlas) == max(512, UInt64(ATLAS_PAGE0_START_ROWS)) * 32)
        _ = atlas.takeDirtyRect(0)
        renderer.trimUnused()
        #expect(try renderer.renderOffscreen(first) == visible)
        atlas.resendRows()
        let resent = publish(atlas, sample)
        #expect(try renderer.renderOffscreen(resent) == visible)
        let replacement = try OffscreenGPURenderer()
        #expect(try replacement.renderOffscreen(resent) == visible)
        #expect(atlas.withMutablePageData(0, dirtyRows: 310..<311) {
            for index in (310 * 32)..<(311 * 32) { $0[index] = 113 }
        })
        let edited = try renderer.renderOffscreen(publish(atlas, sample))
        #expect(edited.pixel(x: 1, y: 0).w == 113)
        #expect(edited.pixel(x: 1, y: 2).w == 207)
        atlas.evictPage(0)
        _ = try renderer.renderOffscreen(publish(atlas, glyph(x: 0, y: 0)))
        #expect(renderer.gpuResourceUsage().bytes(.glyphAtlas) == 256 * 32)
    }

    #if canImport(CRuneOffscreenGL) && !canImport(Metal)
    @MainActor @Test func overflowGrowthReplaysOnlyTheChangedPageAndGiveBackDropsPackingScratch() throws {
        let renderer = try OffscreenGPURenderer()
        let atlas = GlyphAtlas(width: 32, height: 1024)
        atlas.setBacking(.gpu)
        func add(_ height: Int, _ page: UInt16, _ alpha: UInt8) throws -> RenderInstance {
            let entry = try #require(atlas.placeMask(width: 30, height: height,
                                                     bitmap: [UInt8](repeating: alpha, count: 30 * height)))
            try #require(entry.page == page)
            return glyph(x: entry.pixelOrigin.x, y: entry.pixelOrigin.y, page: Int(page))
        }
        let first = try add(1022, 0, 193)
        let second = try add(8, 1, 215)
        let frame = publish(atlas, second)
        #expect(try renderer.renderOffscreen(frame).pixel(x: 2, y: 2).w == 215)
        let gl = renderer.gl
        #expect(gl.glyphTextureRows.pages.map(\.height) == [1024, 256])
        let bytes = gl.sparseMaskUploadBytes
        #expect(bytes == 32 * (1024 + 10))
        let third = try add(401, 1, 128)
        let grown = publish(atlas, third)
        #expect(try renderer.renderOffscreen(grown).pixel(x: 2, y: 2).w == 128)
        #expect(gl.glyphTextureRows.pages.map(\.height) == [1024, 512])
        #expect(gl.sparseMaskUploadBytes - bytes == 32 * (10 + 403))
        #expect(gl.glyphUploadScratchBytes > 0)
        try renderer.giveBack()
        #expect(gl.glyphUploadScratchBytes == 0)
        #expect(try renderer.renderOffscreen(publish(atlas, first)).pixel(x: 2, y: 2).w == 193)
        #expect(gl.glyphUploadScratchBytes == 0)
        try renderer.giveBack(all: true)
        #expect(gl.glyphUploadScratchBytes == 0)
        #expect(try renderer.renderOffscreen(grown).pixel(x: 2, y: 2).w == 128)
        #expect(gl.glyphUploadScratchBytes > 0)
        try renderer.giveBack(all: true)
        #expect(gl.glyphUploadScratchBytes == 0)
        #expect(try renderer.renderOffscreen(frame).pixel(x: 2, y: 2).w == 215)
    }
    #endif

    @Test(arguments: [AtlasBacking.cpu, .gpu])
    func liveRowsSurvivePowerOfTwoGrowthAndHysteresisTrim(_ backing: AtlasBacking) throws {
        let renderer = try OffscreenGPURenderer()
        let atlas = GlyphAtlas(width: 32, height: 2048)
        atlas.setBacking(backing)
        func add(height: Int, alpha: UInt8) throws -> RenderInstance {
            let bitmap = [UInt8](repeating: alpha, count: 24 * height)
            let entry = try #require(atlas.placeMask(width: 24, height: height, bitmap: bitmap))
            return glyph(x: entry.pixelOrigin.x, y: entry.pixelOrigin.y, page: Int(entry.page))
        }
        let one = try add(height: 4, alpha: 203)
        let compact = publish(atlas, one)
        let old = try renderer.renderOffscreen(compact)
        #expect(old.pixel(x: 2, y: 2).w == 203)
        #expect(renderer.gpuResourceUsage().bytes(.glyphAtlas) == UInt64(ATLAS_PAGE0_START_ROWS) * 32)
        let large = try add(height: 1200, alpha: 93)
        let grown = publish(atlas, large)
        #expect(try renderer.renderOffscreen(grown).pixel(x: 2, y: 2).w == 93)
        #expect(renderer.gpuResourceUsage().bytes(.glyphAtlas) == 2048 * 32)
        #expect(try renderer.renderOffscreen(publish(atlas, one)) == old)
        atlas.evictPage(0)
        let fresh = try add(height: 4, alpha: 156)
        let small = publish(atlas, fresh)
        let visible = try renderer.renderOffscreen(small)
        #expect(visible.pixel(x: 2, y: 2).w == 156)
        let usage = renderer.gpuResourceUsage()
        #expect(usage.bytes(.glyphAtlas) == 2048 * 32)
        let owned = usage.residencySample(detail: .owners, glyphs: atlas).residency[.gpuGlyphAtlas]
        #expect(owned.usedBytes < owned.allocatedBytes && owned.pinnedBytes == owned.allocatedBytes)
        renderer.trimUnused()
        #if canImport(Metal)
        // Shared Apple textures intentionally avoid a copy-source requirement.
        #expect(renderer.gpuResourceUsage().bytes(.glyphAtlas) == 2048 * 32)
        #else
        #expect(renderer.gpuResourceUsage().bytes(.glyphAtlas) == 256 * 32)
        #endif
        #expect(try renderer.renderOffscreen(small) == visible)
        // Previously published frames remain replayable after a shelf recycle.
        #expect(try renderer.renderOffscreen(compact) == old)
        #expect(try renderer.renderOffscreen(grown).pixel(x: 2, y: 2).w == 93)
        #expect(try renderer.renderOffscreen(small) == visible)
    }
    #endif
}

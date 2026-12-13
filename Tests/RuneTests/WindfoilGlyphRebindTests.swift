// crates/rune/src/render/upload/windfoil_rebind_tests.rs
#if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
import Testing
@testable import Rune

@MainActor
@Suite("Outline adoption during glyph atlas growth")
struct WindfoilGlyphRebindTests {
    // crates/rune/src/render/upload/atlas_growth_tests.rs
    @Test func aSecondRendererResendsAllLiveMasksWhenPageZeroGrows() throws {
        let atlas = GlyphAtlas(width: 2048, height: 2048)
        atlas.setBacking(.gpu)
        func icon(_ px: Int, _ value: UInt8, x: Float) throws -> RenderInstance {
            let tile = try #require(atlas.putBordered(px: px,
                coverage: [UInt8](repeating: value, count: px * px)))
            try #require(tile.page == 0)
            let origin = tile.makeEntry(px: px).pixelOrigin
            return RenderInstance(rect: SIMD4(x, 0, 4, 4), fill: SIMD4(repeating: 1),
                params: SIMD4(0, KIND_GLYPH, 0, 1), uv: SIMD4(Float(origin.x), Float(origin.y), 0, 0))
        }
        func packet(_ masks: [RenderInstance]) -> RenderFrame {
            let pages = atlas.framePages()
            var result = RenderFrame(width: 16, height: 4, clearColor: .zero, glyphs: pages.bases[0],
                                     glyphGeneration: pages.generation, instances: masks)
            result.publishGlyphReceipts(pages, atlas: atlas)
            return result
        }

        atlas.beginFrame()
        let a = try icon(96, 183, x: 0), b = try icon(84, 217, x: 5)
        let initial = packet([a, b])
        // Neighboring icons overlap in one gutter column. Their first upload
        // occupies one 187 × 100 rectangle, including the shorter icon's gap.
        let shelfBytes = (96 + 4 + 84 + 4 - 1) * (96 + 4)
        try withTestGLTarget { gl, capture in
            let warm = try capture(16, 4) { try gl.draw(initial) }
            #expect(warm.pixel(x: 1, y: 1).w == 183)
            #expect(warm.pixel(x: 6, y: 1).w == 217)
            #expect(gl.sparseMaskUploadBytes == shelfBytes)
        }
        var scratch: [UInt8] = []
        _ = atlas.drainSparseUploads(page: 0, scratch: &scratch) { _, _, _, _, _ in }
        #expect(!atlas.drainSparseUploads(page: 0, scratch: &scratch) { _, _, _, _, _ in })

        try withTestGLTarget { gl, capture in
            let quiet = packet([a, b])
            _ = try capture(16, 4) { try gl.draw(quiet) }
            #expect(gl.glyphTextureRows.pages.map(\.height) == [1024])
            let priorBytes = gl.sparseMaskUploadBytes
            atlas.beginFrame()
            let large = try icon(1900, 126, x: 10)
            let grown = packet([a, b, large])
            let visible = try capture(16, 4) { try gl.draw(grown) }
            #expect(gl.glyphTextureRows.pages.map(\.height) == [2048])
            #expect(visible.pixel(x: 1, y: 1).w == 183)
            #expect(visible.pixel(x: 6, y: 1).w == 217)
            #expect(visible.pixel(x: 11, y: 1).w == 126)
            let full = shelfBytes + (1900 + 4) * (1900 + 4)
            #expect(gl.sparseMaskUploadBytes - priorBytes == full)
            let replay = try capture(16, 4) { try gl.draw(grown) }
            #expect(replay == visible)
            #expect(gl.sparseMaskUploadBytes - priorBytes == full)
        }
    }

    @Test(arguments: [AtlasBacking.cpu, .gpu])
    func classicPagesStayVisibleWhenTheFirstOutlineArrives(_ backing: AtlasBacking) throws {
        let atlas = GlyphAtlas(width: 32, height: 2048)
        atlas.setBacking(backing)

        func place(height: Int, coverage: UInt8, x: Float) throws -> RenderInstance {
            let entry = try #require(atlas.placeMask(width: 30, height: height,
                bitmap: [UInt8](repeating: coverage, count: 30 * height)))
            return RenderInstance(
                rect: SIMD4(x, 0, 4, 4), fill: SIMD4(repeating: 1),
                params: SIMD4(0, KIND_GLYPH, Float(entry.page), 1),
                uv: SIMD4(Float(entry.pixelOrigin.x), Float(entry.pixelOrigin.y), 0, 0))
        }

        func frame(_ masks: [RenderInstance], outline: RenderFrame? = nil) -> RenderFrame {
            let pages = atlas.framePages()
            var packet = RenderFrame(
                width: 60, height: 28, srgbBlend: true, clearColor: .zero,
                glyphs: pages.bases[0], glyphPages: pages.bases.count > 1 ? pages.bases : [],
                glyphGeneration: pages.generation, outlines: outline?.outlines,
                instances: masks + (outline?.instances ?? []))
            packet.publishGlyphReceipts(pages, atlas: atlas)
            return packet
        }

        try withTestGLTarget { gl, capture in
            let small = try place(height: 6, coverage: 203, x: 40)
            let first = frame([small])
            let before = try capture(60, 28) { try gl.draw(first) }
            #expect(before.pixel(x: 42, y: 2).w == 203)
            #expect(gl.glyphTextureRows.pages.map(\.height) == [Int(ATLAS_PAGE0_START_ROWS)])

            // Publish a taller first page and a second page in the same packet
            // as the first direct outline. Every earlier mask must still sample
            // the same physical bytes even after the texture set changes.
            let tall = try place(height: 2038, coverage: 164, x: 46)
            let spill = try place(height: 6, coverage: 115, x: 52)
            try #require(tall.params.z == 0 && spill.params.z == 1)
            let direct = try CpuBootOutlineTests.frame(mode: 0, lcd: false, layer: false)
            let mixed = frame([small, tall, spill], outline: direct)
            let rendered = try capture(60, 28) { try gl.draw(mixed) }
            #expect(gl.isWindfoil)
            #expect(gl.glyphTextureRows.pages.map(\.height) == [2048, Int(ATLAS_START_ROWS)])
            #expect(rendered.pixel(x: 42, y: 2).w == 203)
            #expect(rendered.pixel(x: 48, y: 2).w == 164)
            #expect(rendered.pixel(x: 54, y: 2).w == 115)
            #expect((0..<28).contains { y in
                (0..<40).contains { x in rendered.pixel(x: x, y: y).w > 0 }
            })

            let uploaded = gl.sparseMaskUploadBytes
            let repeated = try capture(60, 28) { try gl.draw(mixed) }
            #expect(rendered == repeated)
            #expect(gl.sparseMaskUploadBytes == uploaded)
            let classic = frame([small, tall, spill])
            let masks = try capture(60, 28) { try gl.draw(classic) }
            #expect(masks.pixel(x: 42, y: 2).w == 203)
            #expect(masks.pixel(x: 48, y: 2).w == 164)
            #expect(masks.pixel(x: 54, y: 2).w == 115)
            #expect(gl.sparseMaskUploadBytes == uploaded)
        }
    }
}
#endif

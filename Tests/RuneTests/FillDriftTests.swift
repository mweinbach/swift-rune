// crates/rune-render/src/fill.rs
import Testing
@testable import Rune

@Suite("Atlas fill diagnostics", .serialized)
struct FillDriftTests {
    @Test func driftBucketsAbsoluteByteDeltasAndReadsEachPageOnce() throws {
        var calls: [Int] = []
        let result = try FillDrift.measure([
            (0, SIMD4(1, 0, 2, 2), [0, 11, 34, 255]),
            (1, SIMD4(0, 0, 1, 1), [0]),
            (0, SIMD4(0, 1, 1, 1), [2]),
            (2, SIMD4(0, 0, 1, 1), [0])
        ]) { index in
            calls.append(index)
            if index == 2 { return nil }
            if index == 1 { return .init(width: 1, height: 1, bytes: [3]) }
            return .init(width: 3, height: 2, bytes: [255, 0, 10, 0, 36, 0])
        }
        #expect(calls == [0, 1, 2])
        #expect(result.masks == 3 && result.texels == 6)
        #expect(result.max == 255 && result.offBy == SIMD3(1, 2, 2))
        #expect(throws: OffscreenRenderError.self) {
            try FillDrift.measure([(0, SIMD4(1, 0, 1, 1), [0])]) { _ in
                .init(width: 1, height: 1, bytes: [0])
            }
        }
    }

    @Test func completedGpuMasksOnOverflowPagesMatchCpuRasterization() throws {
        guard let renderer = try? OffscreenGPURenderer() else { return }
        let atlas = GlyphAtlas(width: 36, height: 24)
        atlas.releaseCPUPages()
        atlas.prepareGPUOutlines()
        atlas.defersOutlineMasks = true
        let found = atlas.withOutlineStore { store in
            store.nativeGlyph(.init(font: 1, glyph: 1)) {
                NativeOutlinePath(commands: [.moveTo(.zero), .lineTo(SIMD2(7, 0)), .lineTo(SIMD2(7, 7)),
                                             .lineTo(SIMD2(0, 7)), .close], upem: 10)
            }
        }
        guard case .outline(let glyph) = found else { Issue.record("Expected an outline"); return }
        for index in 0..<4 {
            let fill = OutlineFillParams(record: glyph.record, scale: 1, pen: SIMD2(Float(index + 1), 11))
            _ = try #require(atlas.placeOutlineMask(width: 14, height: 16, fill: fill))
        }
        #expect(try renderer.fillDrift(atlas) == FillDrift())
        let published = atlas.framePages()
        try #require(published.bases.count >= 2)
        var frame = RenderFrame(width: 36 * published.bases.count, height: 24, srgbBlend: true,
                                glyphPages: published.bases, glyphGeneration: published.generation,
                                instances: published.bases.indices.map { page in
            RenderInstance(rect: SIMD4(Float(page * 36), 0, 36, 24),
                           fill: SIMD4(repeating: 1), params: SIMD4(0, KIND_GLYPH, Float(page), 1))
        })
        frame.glyphPageFills = published.fills
        let first = try renderer.renderOffscreen(frame)
        #expect(atlas.gpuFills().contains { $0.bytes.contains(255) })
        let result = try renderer.fillDrift(atlas)
        #expect(result.masks == 4 && result.texels == 4 * 14 * 16)
        #expect(result.max <= 1 && result.offBy.y == 0 && result.offBy.z == 0)
        #expect(try renderer.renderOffscreen(frame).rgba == first.rgba)
        #expect(try renderer.fillDrift(atlas) == result)
        #expect(!atlas.hasAllocatedBacking)
    }
}

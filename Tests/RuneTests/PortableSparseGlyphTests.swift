#if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
import RuneRef
import Testing
@testable import Rune

@MainActor
@Suite("Sparse GPU glyph pages")
struct PortableSparseGlyphTests {
    private func frame(_ pages: [R8Atlas], fills: [OutlineMaskPlan?] = []) -> RenderFrame {
        let width = pages[0].width, height = pages[0].height
        var frame = RenderFrame(width: width * pages.count, height: height, srgbBlend: true, glyphPages: pages,
            instances: pages.indices.map { page in
                RenderInstance(rect: SIMD4(Float(width * page), 0, Float(width), Float(height)),
                               fill: SIMD4(repeating: 1), params: SIMD4(0, KIND_GLYPH, Float(page), 1))
            })
        frame.glyphPageFills = fills
        return frame
    }

    private func red(_ pixels: Frame) -> [UInt8] {
        stride(from: 0, to: pixels.rgba.count, by: 4).map { pixels.rgba[$0] }
    }

    @Test func animatedSlotsRewindAndDeviceMigrationWithoutWholePageUploads() throws {
        let atlas = GlyphAtlas(width: 32, height: 32)
        atlas.releaseCPUPages()
        let slot = try #require(atlas.putBordered(px: 8, coverage: [UInt8](repeating: 192, count: 64)))
        _ = try #require(atlas.placeMask(width: 12, height: 3, bitmap: [UInt8](repeating: 243, count: 36)))
        let initial = frame(atlas.framePages().bases)
        let expected = initial.baseGlyphPages[0].sparseMasks?.makeTexels()
        #expect(initial.baseGlyphPages[0].materializedByteCount == nil)
        try withTestGLTarget { gl, capture in
            let result = try capture(32, 32) { try gl.draw(initial) }
            #expect(red(result) == expected)
            #expect(!atlas.pageNeedsUpload(0))
            // The two padded slots share a one-pixel gutter. The uploader
            // batches adjacent slots into their enclosing 25 × 12 rectangle.
            let initialBytes = (12 + 14 - 1) * 12
            #expect(gl.sparseMaskUploadBytes == initialBytes)
            #expect(initial.baseGlyphPages[0].materializedByteCount == nil)
            #expect(atlas.writeBordered(slot: slot, px: 8, coverage: [UInt8](repeating: 77, count: 64)))
            #expect(atlas.writeBordered(slot: slot, px: 8, coverage: [UInt8](repeating: 44, count: 64)))
            let updated = frame(atlas.framePages().bases)
            let second = try capture(32, 32) { try gl.draw(updated) }
            #expect(red(second) == updated.baseGlyphPages[0].sparseMasks?.makeTexels())
            #expect(gl.sparseMaskUploadBytes == initialBytes + 12 * 12)
            #expect(updated.baseGlyphPages[0].materializedByteCount == nil)
            _ = try capture(32, 32) { try gl.draw(updated) }
            #expect(gl.sparseMaskUploadBytes == initialBytes + 12 * 12)
            let replay = try capture(32, 32) { try gl.draw(initial) }
            #expect(replay.rgba == result.rgba)
            #expect(initial.baseGlyphPages[0].materializedByteCount == nil)
        }
        atlas.releaseMasks()
        try withTestGLTarget { gl, capture in
            let result = try capture(32, 32) { try gl.draw(initial) }
            #expect(red(result) == expected)
            #expect(initial.baseGlyphPages[0].materializedByteCount == nil)
        }
    }

    @Test func cpuDeltasPreserveAdjacentAnalyticFillsAndSecondaryPages() throws {
        let source = try CpuBootOutlineTests.frame(mode: 0, lcd: false, layer: false)
        let curves = try #require(source.outlines)
        let record = UInt32(try #require(source.instances.first).border.x)
        let fill = QueuedOutlineFill(rect: SIMD4(21, 2, 15, 16),
                                    fill: OutlineFillParams(record: record, scale: 1, pen: SIMD2(0.75, 14.25)))
        let atlas = GlyphAtlas(width: 40, height: 28)
        atlas.releaseCPUPages()
        let slot = try #require(atlas.putBordered(px: 8, coverage: [UInt8](repeating: 22, count: 64)))
        let dense = R8Atlas(width: 40, height: 28, texels: [UInt8](repeating: 140, count: 40 * 28))
        func packet(_ revision: UInt64) -> RenderFrame {
            let base = atlas.framePages().bases[0]
            let plan = OutlineMaskPlan(base: base, curves: curves, fills: [fill], baseGeneration: revision, epoch: 1)
            return frame([dense, base], fills: [nil, plan])
        }
        try withTestGLTarget { gl, capture in
            let first = packet(1)
            let result = try capture(80, 28) { try gl.draw(first) }
            let pixels = red(result)
            #expect(pixels[0] == 140)
            #expect(pixels[(slot.y + 1) * 80 + 40 + slot.x + 1] == 22)
            #expect(gl.gpuMaskFillCount == 1)
            #expect(first.baseGlyphPages[1].materializedByteCount == nil)
            #expect(atlas.writeBordered(slot: slot, px: 8, coverage: [UInt8](repeating: 71, count: 64)))
            let second = packet(2)
            let changed = try capture(80, 28) { try gl.draw(second) }
            let updated = red(changed)
            #expect(updated[(slot.y + 1) * 80 + 40 + slot.x + 1] == 71)
            #expect(gl.gpuMaskFillCount == 1)
            #expect(second.baseGlyphPages[1].materializedByteCount == nil)
            var sampledInk = false
            for y in 0..<28 {
                let range = (80 * y + 60)..<(80 * y + 80)
                #expect(pixels[range].elementsEqual(updated[range]))
                if pixels[range].contains(where: { $0 > 200 }) { sampledInk = true }
            }
            #expect(sampledInk)
            gl.giveBackForWindowRest(all: true)
            let resumed = try capture(80, 28) { try gl.draw(second) }
            #expect(resumed.rgba == changed.rgba)
            #expect(gl.gpuMaskFillCount == 2)
        }
    }
}
#endif

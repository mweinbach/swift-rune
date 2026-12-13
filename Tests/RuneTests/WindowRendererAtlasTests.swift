import RuneRef
import Testing
@testable import Rune

@Suite("Window renderer retries and atlas ownership")
struct WindowRendererAtlasTests {
    private let red = [UInt8](arrayLiteral: 255, 0, 0, 255)
    private let blue = [UInt8](arrayLiteral: 0, 0, 255, 255)

    @MainActor @Test func failedHandoverReplaysSlotsAndDirtyGlyphRows() throws {
        let pixels = Pixels.fromRGBA(width: 16, height: 16, rgba: Array(repeating: red, count: 256).flatMap { $0 })
        let runtime = Runtime(state: pixels, viewport: Vec2(64, 64), pixelScale: 1) { value, cx in
            el().size(64, 64)
                .child(text(cx.rendererKind() == .cpu ? "cpu" : "gpu").color(.white))
                .child(el().key("pic").size(16, 16).pixels(value).absolute(x: 0, y: 40))
        }
        let first = runtime.renderFrame(at: 0)
        try #require(runtime.imagePacker.pageCount == 1)
        #expect(runtime.imagePacker.backing == .gpu)
        #expect(runtime.imagePacker.cpuBytes == 0)
        #expect(runtime.imagePacker.dirtyImages == .none)
        let atlas = runtime.textSystem.glyphAtlas
        CpuBoot.attachText(atlas)
        atlas.refillGPUMasks()
        #expect(runtime.imagePacker.dirtyImages == .none)
        runtime.residentCacheTracker.markResident(nodeId: 42, signature: 7)
        runtime.cpuTakesAtlasesBack()
        #expect(runtime.imagePacker.dirtyImages == .whole)
        #expect(runtime.residentCacheTracker.isEmpty)
        runtime.setRendererKind(.cpu)
        #expect(runtime.rendererKind() == .cpu)
        #expect(runtime.isStale)
        #expect(atlas.backing == .cpu)
        #expect(runtime.imagePacker.backing == .cpu)
        #expect(runtime.imagePacker.cpuBytes > 0)
        let recovered = runtime.renderFrame(at: 0.1)
        #expect(first.imagePageRevisions != recovered.imagePageRevisions)
        #expect(recovered.imagePatch == nil)
        #expect(recovered.images.texels == first.images.texels)
        runtime.setRendererKind(.gpu)
        #expect(runtime.isStale)
        #expect(runtime.rendererKind() == .gpu)
        #expect(runtime.imagePacker.backing == .gpu)
        #expect(runtime.imagePacker.cpuBytes == 0)
        let next = runtime.renderFrame(at: 0.2)
        #expect(try #require(next.images.sparseImages).slots.count == 1)
        #expect(next.images.texels == first.images.texels)
    }

    @Test func mutableAtlasCopiesDetachFromTheOriginalSparseSnapshot() throws {
        var images = WindowImageAtlas.Packer()
        let bitmap = RGBA8Atlas(width: 1, height: 1, texels: red)
        _ = images.insert(bitmap)
        let old = images.atlas
        let source = try #require(old.sparseImages)
        #expect(old.materializedByteCount == nil)
        #expect(source.makeRows(1..<3).allSatisfy { $0 == 0 })
        var copy = old
        copy.texels.replaceSubrange(0..<4, with: blue)
        #expect(copy.sparseImages == nil)
        #expect(copy.texels.prefix(4).elementsEqual(blue))
        #expect(old.texels.prefix(4).elementsEqual(red))
        #expect(old != copy)
        var held = RenderFrame(width: 4, height: 4)
        images.publish(into: &held)
        #expect(held.imagePageRevisions.count == 1)
        images.setBacking(.cpu)
        #expect(images.cpuBytes == old.texelCount)
        images.invalidate()
        images.setBacking(.gpu)
        #expect(images.cpuBytes == 0)
        #expect(images.atlas.texels == old.texels)
    }

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    @MainActor @Test func successiveNewRenderersSeeTheSameTextAfterTheFirstHandoverFails() throws {
        let runtime = Runtime(state: (), viewport: Vec2(96, 32), pixelScale: 1) { _, _ in
            text("Hand over").color(.white)
        }
        let painter = CpuPainter(threads: 1)
        let atlas = runtime.textSystem.glyphAtlas
        runtime.setRendererKind(.cpu)
        painter.attachMasks(to: atlas)
        let source = runtime.renderFrame(at: 0)
        func handover(_ frame: RenderFrame) throws -> [UInt8] {
            var pixels: [UInt8] = []
            try withTestGLTarget { gl, read in
                _ = try read(96, 32) { try gl.draw(RenderFrame(width: 96, height: 32)) }
                gl.attachText(atlas)
                pixels = try read(frame.width, frame.height) { try gl.draw(frame) }.rgba
            }
            return pixels
        }
        let first = try handover(source)
        #expect(stride(from: 0, to: first.count, by: 4).filter { first[$0] > 16 }.count > 20)
        runtime.cpuTakesAtlasesBack()
        painter.attachMasks(to: atlas)
        let second = try handover(runtime.renderFrame(at: 0))
        #expect(second == first)
    }

    @MainActor @Test func glPatchesReplayOldFramesWithoutMaterializingTheSparseImage() throws {
        let pixels = Pixels.fromRGBA(width: 8, height: 8, rgba: Array(repeating: red, count: 64).flatMap { $0 })
        let runtime = Runtime(state: pixels, viewport: Vec2(8, 8), pixelScale: 1) { value, _ in
            el().size(8, 8).pixels(value)
        }
        let first = runtime.renderFrame(at: 0)
        var update = Array(repeating: red, count: 64).flatMap { $0 }
        update.replaceSubrange(32..<36, with: blue)
        pixels.updateRects(width: 8, height: 8, src: update, rects: [SIMD4(0, 1, 1, 1)])
        let second = runtime.renderFrame(at: 0.1)
        let patch = try #require(second.images.sparseImages?.pending.first)
        #expect(patch.bytes == blue)
        #expect(patch.isPatch)
        try withTestGLTarget { gl, draw in
            for (frame, sample) in [(first, red), (second, blue), (first, red), (second, blue)] {
                #expect(frame.images.materializedByteCount == nil)
                let output = try draw(8, 8) { try gl.draw(frame) }
                #expect(output.rgba[32..<36].elementsEqual(sample))
                #expect(output.rgba.prefix(4).elementsEqual(red))
                #expect(frame.images.materializedByteCount == nil)
            }
        }
    }
    #endif
}

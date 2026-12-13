import Foundation
import Testing
@testable import Rune

#if canImport(Metal)
@preconcurrency import Metal
import Dispatch

@Suite("Metal Windfoil text")
struct MetalOutlineTextTests {
    private enum FixtureError: Error { case emptyGlyph }

    @Test("Hosted text adopts LCD only at a frame boundary while captures can join it")
    func subpixelAdoption() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let control = try MetalRenderer(device: device)
        let synchronous = control.renderEngine.outlineSupport(format: .bgra8Unorm_srgb, lcd: true)
        #expect(synchronous.outlines)
        for capturing in [false, true] {
            let renderer = try MetalRenderer(device: device)
            let engine = renderer.renderEngine
            engine.outlineText.asyncSubpixel = true
            let awakened = DispatchSemaphore(value: 0)
            let wake = Waker { awakened.signal() }
            defer { withExtendedLifetime(wake) {} }
            renderer.setFrameWake(wake)
            renderer.setSyncElementShaders(false)
            #expect(renderer.uberShader == "classic")
            let first = engine.outlineSupport(format: .bgra8Unorm_srgb, lcd: true)
            #expect(first.outlines && !first.lcd)
            #expect(renderer.uberShader.hasPrefix("windfoil ("))
            #expect(engine.outlineText.subpixelPending(for: .bgra8Unorm_srgb))
            #expect(!engine.outlineText.subpixelPending(for: .rgba16Float))
            if capturing {
                let joined = renderer.withSyncElementShaders {
                    engine.outlineSupport(format: .bgra8Unorm_srgb, lcd: true)
                }
                #expect(joined.lcd == synchronous.lcd)
            } else {
                #expect(awakened.wait(timeout: .now() + 30) == .success)
                #expect(!engine.outlineSupport(format: .bgra8Unorm_srgb, lcd: true).lcd)
                #expect(renderer.takeAsyncPipelineRefresh())
            }
            #expect(!engine.outlineText.subpixelPending)
            #expect(!engine.outlineText.pollSubpixel())
            let ready = engine.outlineSupport(format: .bgra8Unorm_srgb, lcd: true)
            #expect(ready.outlines && ready.lcd == synchronous.lcd)
        }
    }

    private func glyph(_ store: OutlineStore, id: UInt32 = 1) throws -> OutlineStore.Glyph {
        let commands: [OutlinePathCommand] = [
            .moveTo(SIMD2(0, 0)), .lineTo(SIMD2(12, 0)),
            .quadTo(SIMD2(16, 8), SIMD2(6, 13)), .lineTo(SIMD2(0, 0)), .close,
        ]
        let found = store.glyph(.init(font: 1, glyph: id)) {
            OutlineBuilder.build(commands: commands, upem: 16)
        }
        guard case .outline(let glyph) = found else { throw FixtureError.emptyGlyph }
        return glyph
    }

    @Test("GPU curve coverage matches integration at every pixel, including RGB blend on a backdrop")
    func drawsAnalyticCoverage() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let renderer = try MetalRenderer()
        let store = OutlineStore()
        let glyph = try glyph(store)
        let pen = SIMD2<Float>(4.25, 18.4)
        let zoom: Float = 1.25
        let geometry = GlyphOutline(pen: pen, scale: 1, zoom: zoom, record: glyph.record)
        let background = SIMD4<Float>(60, 90, 120, 255) / 255
        let ink = SIMD4<Float>(0.6, 0.45, 0.18, 0.75)
        var inst = RenderInstance(rect: geometry.rect(bbox: glyph.bbox), radii: SIMD4(pen.x, pen.y, 1, zoom),
                                  fill: ink, border: SIMD4(Float(glyph.record), 0, 0, 0),
                                  params: SIMD4(0, KIND_GLYPH, 0, 1.12))
        for lcd in [false, true] {
            inst.border.w = lcd ? 2 : 0
            let frame = RenderFrame(width: 32, height: 24, srgbBlend: true, clearColor: background,
                                    outlines: store.snapshot(requestsLCD: lcd), instances: [inst])
            let result = try renderer.renderOffscreen(frame)
            var peak = 0
            var inkPixels = 0
            for y in 0..<result.height {
                for x in 0..<result.width {
                    let local = (SIMD2(Float(x) + 0.5, pen.y - (Float(y) + 0.5)) - SIMD2(pen.x, 0)) / zoom
                    let at = (y * result.width + x) * 4
                    for channel in 0..<3 {
                        let shift: Float = lcd ? Float(channel - 1) / (3 * zoom) : 0
                        let coverage = OutlineCover.coverage(store: store, record: glyph.record,
                            local: local + SIMD2(shift, 0), scale: 1, halfWidth: 0.5 / zoom)
                        if channel == 0 && coverage > 0.5 { inkPixels += 1 }
                        let alpha = powf(coverage, inst.params.w)
                        let expected = (ink[channel] * alpha + background[channel] * (1 - ink.w * alpha)) * 255
                        peak = max(peak, abs(Int(result.rgba[at + channel]) - Int(expected.rounded())))
                    }
                }
            }
            #expect(inkPixels > 90)
            #expect(peak <= 2)
        }
        #expect(renderer.renderEngine.outlineText.lcdDrawBatches == 1)
        #expect(renderer.renderEngine.outlineText.uploadBytes == 16 * UInt64(OutlineStore.width))
    }

    @Test("Translucent layers blend outline glyphs as grayscale")
    func layerUsesSingleCoverage() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let renderer = try MetalRenderer()
        let store = OutlineStore()
        let glyph = try glyph(store)
        let bounds = SIMD4<Float>(0, 0, 24, 24)
        let inst = RenderInstance(rect: bounds, radii: SIMD4(3.25, 18.5, 1, 1), fill: SIMD4(repeating: 1),
                                  border: SIMD4(Float(glyph.record), 0, 0, 2), params: SIMD4(0, KIND_GLYPH, 0, 1))
        let frame = RenderFrame(width: 24, height: 24, srgbBlend: true, outlines: store.snapshot(requestsLCD: true),
            instances: [.beginLayer(bounds: bounds, clip: NO_CLIP, spec: LayerSpec(opacity: 0.5)), inst, .endLayer()])
        let result = try renderer.renderOffscreen(frame)
        let rgb = stride(from: 0, to: result.rgba.count, by: 4)
        #expect(rgb.contains { result.rgba[$0] > 100 })
        #expect(rgb.allSatisfy { result.rgba[$0] == result.rgba[$0 + 1] && result.rgba[$0] == result.rgba[$0 + 2] })
        #expect(renderer.renderEngine.outlineText.vectorDrawBatches > 0)
    }

    @Test("Uploads preserve outstanding readers and reload only appended rows")
    func uploadsAreRetainedAndIncremental() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let queue = try #require(device.makeCommandQueue())
        let gpu = MetalOutlineText(device: device)
        let store = OutlineStore()
        let row = Int(OutlineStore.width)
        var id: UInt32 = 1
        while (store.snapshot()?.usedTexels ?? 0) < row + 20 {
            _ = try glyph(store, id: id)
            id += 1
        }
        let original = try #require(store.snapshot())
        let first = try #require(queue.makeCommandBuffer())
        let oldTexture = try gpu.sync(original, readBy: first)
        _ = try glyph(store, id: id)
        let appended = try #require(store.snapshot())
        let second = try #require(queue.makeCommandBuffer())
        let newTexture = try gpu.sync(appended, readBy: second)
        #expect(oldTexture !== newTexture)
        second.commit()
        second.waitUntilCompleted()
        first.commit()
        first.waitUntilCompleted()
        let bytes = gpu.uploadBytes
        _ = try glyph(store, id: id + 1)
        let third = try #require(queue.makeCommandBuffer())
        let updated = try gpu.sync(try #require(store.snapshot()), readBy: third)
        #expect(updated === newTexture)
        #expect(gpu.uploadBytes - bytes == UInt64(row * 16))
        let repeated = try gpu.sync(original, readBy: third)
        #expect(repeated === updated)
        third.commit()
        third.waitUntilCompleted()
    }

    @Test("GPU appends preserve earlier texels and recover from an unsubmitted growth command")
    func packedTailUploads() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let queue = try #require(device.makeCommandQueue())
        let gpu = MetalOutlineText(device: device)
        let store = OutlineStore()
        store.setBacking(.gpu)
        let row = Int(OutlineStore.width)
        var id: UInt32 = 1
        func append(through count: Int) throws -> RenderOutlineAtlas {
            repeat {
                let found = store.nativeGlyph(.init(font: 1, glyph: id)) {
                    NativeOutlinePath(commands: [
                        .moveTo(.zero), .lineTo(SIMD2(12, 0)),
                        .quadTo(SIMD2(16, 8), SIMD2(6, 13)), .close,
                    ], upem: 16)
                }
                guard case .outline = found else { throw FixtureError.emptyGlyph }
                id += 1
            } while store.usedLen < count
            return try #require(store.snapshot())
        }
        func read(_ texture: MTLTexture, command: MTLCommandBuffer, count: Int) throws -> [SIMD4<UInt32>] {
            let bytes = texture.height * row * 16
            let buffer = try #require(device.makeBuffer(length: bytes, options: .storageModeShared))
            let blit = try #require(command.makeBlitCommandEncoder())
            blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: row, height: texture.height, depth: 1),
                      to: buffer, destinationOffset: 0, destinationBytesPerRow: row * 16, destinationBytesPerImage: bytes)
            blit.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            #expect(command.status == .completed)
            let data = buffer.contents().bindMemory(to: SIMD4<UInt32>.self, capacity: bytes / 16)
            return Array(UnsafeBufferPointer(start: data, count: count))
        }
        let first = try append(through: 1)
        let pending = try #require(queue.makeCommandBuffer())
        let initial = try gpu.sync(first, readBy: pending)
        store.acceptCompletedUploads()
        #expect(store.gpuUploadedTexels == first.usedTexels)
        let second = try append(through: row + 1)
        let growth = try #require(queue.makeCommandBuffer())
        let next = try gpu.sync(second, readBy: growth)
        #expect(next !== initial)
        #expect(gpu.uploadBytes == UInt64(second.usedTexels * 16))
        let actual = try read(next, command: growth, count: second.usedTexels)
        #expect(actual.elementsEqual(second.texels.prefix(second.usedTexels)))
        pending.commit()
        pending.waitUntilCompleted()
        store.acceptCompletedUploads()
        let third = try append(through: 2 * row + 1)
        let skipped = try #require(queue.makeCommandBuffer())
        let waiting = try gpu.sync(third, readBy: skipped)
        #expect(gpu.uploadBytes == UInt64(third.usedTexels * 16))
        let fallback = try #require(queue.makeCommandBuffer())
        let recovered = try gpu.sync(third, readBy: fallback)
        #expect(recovered !== waiting)
        let repeated = try read(recovered, command: fallback, count: third.usedTexels)
        #expect(repeated.elementsEqual(third.texels.prefix(third.usedTexels)))
    }
}
#endif

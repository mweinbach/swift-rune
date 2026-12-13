import Foundation
import RuneRef
import Testing
@testable import Rune

@MainActor
@Suite("Element shader pixel inputs and compile status")
struct ShaderTextureTests {
    private let sample: ShaderSpec = """
        @fragment fn fs_main(in: RuneShaderIn) -> @location(0) vec4f {
            return rune_tex0(in.uv);
        }
        """

    private let mixFour: ShaderSpec = """
        @fragment fn fs_main(in: RuneShaderIn) -> @location(0) vec4f {
            let a = rune_tex0_srgb(in.uv);
            let b = rune_tex1_srgb(in.uv);
            let c = rune_tex2_srgb(in.uv);
            let d = rune_tex3_srgb(in.uv);
            let size = rune_tex0_size() + rune_tex1_size() + rune_tex2_size() + rune_tex_size(3u);
            if (size.x < 3.0) { return vec4f(0.0); }
            // Preserve transparent padding around each isolated child.
            return rune_from_srgb(vec4f((a.rgb + b.rgb * 2.0 + c.rgb * 3.0 + d.rgb * 4.0) * 0.1, a.a));
        }
        """

    private func pixel(_ rgba: [UInt8], gamut: ColorGamut = .srgb) -> Pixels {
        let source = Pixels()
        source.setGamut(width: 1, height: 1, rgba: rgba, gamut: gamut)
        return source
    }

    private func near(_ value: SIMD4<UInt8>, _ reference: SIMD4<UInt8>, tolerance: Int = 2) {
        for c in 0..<4 {
            #expect(abs(Int(value[c]) - Int(reference[c])) <= tolerance, "sample \(value), expected \(reference)")
        }
    }

    @Test func fixedCapacityBindingsAndUniformABI() throws {
        #expect(MemoryLayout<ShaderTexUniform>.stride == 48)
        #expect(MemoryLayout<ShaderTexUniform>.offset(of: \.flags) == 40)
        #expect(ElementShaderDraw.uniformBlockSize == 496)
        let pixels = pixel([255, 0, 0, 255])
        let base = ElementShader(sample)
        #expect(base.pendingMode == .unshaded && !base.hasTextures)
        let single = base.texture(pixels)
        #expect(single == base.texture(pixels))
        #expect(single != base.textureFit(pixels, .fit))
        #expect(single != base.texture(pixel([255, 0, 0, 255])))
        let full = single.texture(pixels).texture(pixels).textureFit(pixels, .fill)
        #expect(full.textureCount == 4)
        #expect(full.texture(Pixels()) == full)
        #expect(full.hideWhileCompiling().pendingMode == .hidden)
        let slot = ElementShaderTexture(page: 3, atlasUV: SIMD4(1, 2, 3, 4), placeRect: SIMD4(5, 6, 7, 8),
                                       size: SIMD2(20, 24), flags: 13, contentTag: SIMD2(99, 6))
        let draw = ElementShaderDraw(layerInstance: 7, spec: sample, logicalSize: SIMD2(8, 4),
                                     elementRect: SIMD4(5, 7, 16, 8), scale: 2, time: 0, params: [], paramCount: 0)
        let textured = draw.withTextures([slot, .init(), .init(), slot])
        #expect(textured.stateHash != draw.stateHash)
        #expect(textured.withPending(.hidden).stateHash != textured.stateHash)
        let words = textured.uniformBlockWithBound(layerRect: .zero, srgbBlend: true, boundMask: 1)
        #expect(words.count == 124)
        #expect(words[11] == 1)
        #expect(words[76..<86].map(Float.init(bitPattern:)) == [1, 2, 3, 4, 5, 6, 7, 8, 20, 24])
        #expect(words[86] == 13)
        #expect(words[87...].allSatisfy { $0 == 0 })
        var moved = textured
        moved.translate(dx: -4, dy: 2)
        #expect(moved.textures == textured.textures)
        #expect(moved.stateHash != textured.stateHash)
        var changed = slot
        changed.contentTag.y += 1
        #expect(textured.withTextures([changed, .init(), .init(), slot]).stateHash != textured.stateHash)
        let msl = try ElementShaderMSL.source(for: mixFour)
        #expect(msl.contains("t_tex3 [[texture(4)]]"))
        #expect(msl.contains("rune_tex_size(rune_env"))
        let glsl = try ElementShaderGLSL.source(for: mixFour)
        #expect(glsl.contains("uniform sampler2D t_tex3;"))
        #expect(glsl.contains("RuneShaderTex tex[4]"))
    }

    @Test func revisionsGateCallerOwnedTextureBindings() throws {
        let pixels = pixel([235, 70, 40, 255])
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        let firstPlacement = atlas.place(pixels, drawnSize: SIMD2(repeating: 1))
        let first = try #require(firstPlacement)
        let tag = atlas.placedVersion(pixels, first)
        #expect(tag.x == pixels.id && tag.y != 0)
        var tags = [SIMD2<UInt64>]()
        atlas.collectPageSlotTags(first.page, &tags)
        #expect(tags == [tag])
        atlas.collectPageSlotTags(-1, &tags)
        #expect(tags.isEmpty)
        let uploads = ImagePageUploads()
        func upload() throws -> UploadedImages {
            try uploads.upload(&atlas, limit: 4096, retainingCPU: false, resize: { _ in },
                               prepare: { _, _, action in action == .keep }, write: { _, _, _ in })
        }
        let firstUpload = try upload()
        pixels.set(width: 1, height: 1, rgba: [37, 43, 214, 255])
        let nextPlacement = atlas.place(pixels, drawnSize: SIMD2(repeating: 1))
        let next = try #require(nextPlacement)
        let updated = atlas.placedVersion(pixels, next)
        #expect(updated != tag && next.page == first.page && first.rect == next.rect)
        let draw = ElementShaderDraw(
            layerInstance: 0, spec: sample, logicalSize: SIMD2(1, 1), elementRect: SIMD4(0, 0, 1, 1),
            scale: 1, time: 0, params: [], paramCount: 0, textures: [
                .init(page: UInt32(first.page), contentTag: tag),
                .init(page: UInt32(next.page), contentTag: updated)
            ]
        )
        let marker = RenderInstance(rect: SIMD4(0, 0, 1, 1), params: SIMD4(0, KIND_LAYER, 0, layerShaderParam),
                                    uv: packU64ToFloat4(draw.stateHash))
        var frame = RenderFrame(width: 1, height: 1, instances: [marker, .endLayer()])
        frame.elementShaders = [draw]
        let old = try uploads.withBinding(firstUpload) { uploads.bindingFrame(frame) }
        #expect(old.elementShaders[0].textures[0].contentTag == tag)
        #expect(old.elementShaders[0].textures[1].page == nil)
        let newUpload = try upload()
        let new = try uploads.withBinding(newUpload) { uploads.bindingFrame(frame) }
        #expect(new.elementShaders[0].textures[0].page == nil)
        #expect(new.elementShaders[0].textures[1].contentTag == updated)
        #expect(new.instances[0].uv == packU64ToFloat4(new.elementShaders[0].stateHash))
        #expect(new.instances[0].uv != old.instances[0].uv)
    }

    @Test func wholeTexelOriginPreservesTheFractionalShaderSpan() throws {
        let tex = Pixels()
        tex.set(width: 4, height: 2, rgba: Array(repeating: 255, count: 32))
        let shader = ElementShader(sample).textureFit(tex, .fill)
        let runtime = Runtime(state: false, viewport: Vec2(12, 16), pixelScale: 1) { snap, _ in
            el().sizeFull().shader(shader).surfaceSnapCropOrigin(snap)
        }
        let fractional = try #require(runtime.renderFrame(at: 0).elementShaders.first).textures[0]
        runtime.update { state, _ in state = true }
        let snapped = try #require(runtime.renderFrame(at: 1).elementShaders.first).textures[0]
        #expect(fractional.placeRect == SIMD4(-10, 0, 32, 16))
        #expect(snapped.placeRect == SIMD4(0, 0, 12, 16))
        #expect(snapped.atlasUV.x == fractional.atlasUV.x + 1)
        #expect(snapped.atlasUV.z == 1.5 && snapped.atlasUV.w == 2)
        #expect(snapped.size == fractional.size)
    }

    @Test func shaderPixelsWakeAndMutateWithoutAViewCommit() throws {
        let tex = Pixels()
        let shader = ElementShader(sample).texture(tex).hideWhileCompiling()
        let runtime = Runtime(state: (), viewport: Vec2(120, 120), pixelScale: 1) { _, _ in
            el().size(120, 120).p(10).child(el().size(32, 32).bg(.white).shader(shader))
        }
        let before = runtime.renderFrame(at: 0)
        let initial = try #require(before.elementShaders.first)
        #expect(initial.pending == .hidden)
        #expect(initial.textures[0].page == nil)
        let commits = runtime.commitCount
        tex.set(width: 4, height: 4, rgba: Array(repeating: [UInt8(255),0,0,255], count: 16).flatMap { $0 })
        #expect(runtime.livePending)
        let first = try #require(runtime.renderFrame(at: 0.02).elementShaders.first)
        #expect(first.textures[0].page != nil)
        #expect(first.textures[0].size == SIMD2(4, 4))
        #expect(initial.stateHash != first.stateHash)
        tex.set(width: 4, height: 4, rgba: Array(repeating: [UInt8(0),255,0,255], count: 16).flatMap { $0 })
        #expect(runtime.livePending)
        let second = try #require(runtime.renderFrame(at: 0.04).elementShaders.first)
        #expect(second.textures[0].page == first.textures[0].page)
        #expect(second.textures[0].atlasUV == first.textures[0].atlasUV)
        #expect(second.textures[0].contentTag != first.textures[0].contentTag)
        #expect(second.stateHash != first.stateHash)
        #expect(runtime.commitCount == commits)
    }

    @Test func webPacketRetainsFourSlotIndicesAndHiddenPolicy() throws {
        let shader = ElementShader(sample).texture(pixel([24, 64, 112, 255])).hideWhileCompiling()
        let runtime = Runtime(state: (), viewport: Vec2(24, 16), pixelScale: 1) { _, _ in
            el().size(24, 16).bg(.black).shader(shader)
        }
        let frame = runtime.renderFrame(at: 0)
        let placement = try #require(WebElementShaderPacket(frame))
        #expect(placement.extended)
        let wire = placement.bytes
        let words = wire.withUnsafeBytes { bytes in
            (0..<131).map { bytes.loadUnaligned(fromByteOffset: bytes.count - (131 - $0) * 4, as: UInt32.self) }
        }
        #expect(words[126] == 1)
        #expect(words[127] == frame.elementShaders.first?.textures.first?.page)
        #expect(words[128...] == [UInt32.max, UInt32.max, UInt32.max])
        let packet = try #require(try WebScenePacket(scene: frame, sendGlyphs: true, sendImages: true))
        let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: packet.byteCount, alignment: 4)
        defer { bytes.deallocate() }
        packet.write(to: bytes.baseAddress!)
        let flags = bytes.load(fromByteOffset: 12, as: UInt32.self)
        #expect(flags & 8192 != 0 && flags & 1024 != 0)
    }

    #if canImport(Metal) || canImport(CRuneOffscreenGL)
    @Test(arguments: [true, false])
    func fourInputsAndAnUnfilledSlotReachTheDevice(srgb: Bool) throws {
        let red = pixel([255,0,0,255]), green = pixel([0,255,0,255]), blue = pixel([0,0,255,255])
        let white = pixel([255,255,255,255])
        let three = ElementShader(mixFour).texture(red).texture(green).texture(blue)
        let runtime = Runtime(state: (), viewport: Vec2(32, 16), pixelScale: 1) { _, _ in
            el().size(32, 16).bg(.black)
                .child(el().absolute(x: 0, y: 0).size(16, 16).bg(.white).shader(three.texture(white)))
                .child(el().absolute(x: 16, y: 0).size(16, 16).bg(.white).shader(three))
        }
        runtime.setSrgbBlend(srgb)
        let renderer = try OffscreenGPURenderer()
        let frame = try renderer.frame(runtime, at: 0)
        let image = try renderer.renderOffscreen(frame)
        for x in [0, 7, 15] {
            near(image.pixel(x: x, y: 7), [128,153,179,255])
            near(image.pixel(x: x + 16, y: 7), [26,51,77,255])
        }
        #expect(renderer.shaderStatus(mixFour) == .ready)
        _ = runtime.serviceGpuResources(renderer, at: 0.01)
        #expect(runtime.isShaderReady(mixFour))
    }

    @Test(arguments: [true, false])
    func fitFillAlphaAndP3MatchOrdinaryPixelSampling(srgb: Bool) throws {
        let tex = Pixels()
        tex.setGamut(width: 2, height: 1, rgba: [130,30,60,128, 70,160,200,255], gamut: .displayP3)
        let renderer = try OffscreenGPURenderer()
        for fit in [SurfaceFit.fit, .fill, .stretch] {
            let shader = ElementShader(sample).textureFit(tex, fit)
            let runtime = Runtime(state: (), viewport: Vec2(32, 16), pixelScale: 1) { _, _ in
                el().size(32, 16).bg(.black)
                    .child(el().absolute(x: 0, y: 0).size(16, 16).pixelsFit(tex, fit))
                    .child(el().absolute(x: 16, y: 0).size(16, 16).bg(.white).shader(shader))
            }
            runtime.setSrgbBlend(srgb)
            let image = try renderer.renderOffscreen(try renderer.frame(runtime, at: 0))
            for y in [0, 5, 10, 15] {
                for x in [0, 3, 7, 15] {
                    near(image.pixel(x: x, y: y), image.pixel(x: x + 16, y: y))
                }
            }
        }
    }

    @Test func shaderTexturesMatchWideAndLinearAtlasPixels() throws {
        let renderer = try OffscreenGPURenderer()
        for gamut in [ColorGamut.srgb, .displayP3, .bt2020] {
            let input = pixel([128, 100, 80, 255], gamut: gamut)
            let shader = ElementShader(sample).texture(input)
            let runtime = Runtime(state: (), viewport: Vec2(32, 16), pixelScale: 1) { _, _ in
                el().sizeFull().bg(.black)
                    .child(el().size(16, 16).pixels(input))
                    .child(el().absolute(x: 16, y: 0).size(16, 16).bg(.white).shader(shader))
            }
            for blend in [true, false] {
                runtime.setSrgbBlend(blend)
                let source = try renderer.frame(runtime, at: 0)
                var samples = [SIMD4<UInt8>]()
                for linear in [false, true] {
                    var frame = source
                    if linear {
                        // Mark the same atlas bytes as linear in both draw paths.
                        let draw = try #require(frame.elementShaders.first)
                        var slot = draw.textures[0]
                        slot.flags |= IMAGE_FLAG_LINEAR
                        let changed = draw.withTextures([slot])
                        frame.elementShaders = [changed]
                        frame.instances[Int(draw.layerInstance)].uv = packU64ToFloat4(changed.stateHash)
                        let index = try #require(frame.instances.firstIndex { $0.params.y == KIND_IMAGE })
                        frame.instances[index].params.z += Float(IMAGE_FLAG_LINEAR)
                        frame.instanceStream = nil
                    }
                    let image = try renderer.renderOffscreen(frame)
                    let value = image.pixel(x: 24, y: 8)
                    near(value, image.pixel(x: 8, y: 8))
                    samples.append(value)
                }
                #expect(samples[0] != samples[1])
            }
        }
    }

    @Test func fittedTexturesKeepLetterboxAndSamplerEdgesTransparent() throws {
        let tex = Pixels()
        var rgba = [UInt8]()
        for _ in 0..<10 {
            for x in 0..<40 {
                rgba += x < 10 ? [255, 0, 0, 255] : (x < 30 ? [0, 255, 0, 255] : [0, 0, 255, 255])
            }
        }
        tex.set(width: 40, height: 10, rgba: rgba)
        let edges: ShaderSpec = """
            @fragment fn fs_main(in: RuneShaderIn) -> @location(0) vec4f {
                if (in.uv.y < 0.25) { return rune_tex0(vec2<f32>(0.0005, 0.0005)); }
                if (in.uv.y < 0.5) { return rune_tex0(vec2<f32>(0.9995, 0.9995)); }
                if (in.uv.y < 0.75) { return rune_tex0(vec2<f32>(-0.25, 0.5)); }
                return rune_tex0(vec2<f32>(1.25, 0.5));
            }
            """
        let fit = ElementShader(sample).textureFit(tex, .fit)
        let fill = ElementShader(sample).textureFit(tex, .fill)
        let edge = ElementShader(edges).textureFit(tex, .fill)
        let runtime = Runtime(state: (), viewport: Vec2(120, 40), pixelScale: 1) { _, _ in
            el().size(120, 40).bg(.black)
                .child(el().absolute(x: 0, y: 0).size(40, 40).bg(.white).shader(fit))
                .child(el().absolute(x: 40, y: 0).size(40, 40).bg(.white).shader(fill))
                .child(el().absolute(x: 80, y: 0).size(40, 40).bg(.white).shader(edge))
        }
        let renderer = try OffscreenGPURenderer()
        let image = try renderer.renderOffscreen(try renderer.frame(runtime, at: 0))
        for y in [4, 35] { near(image.pixel(x: 20, y: y), [0, 0, 0, 255]) }
        near(image.pixel(x: 4, y: 20), [255, 0, 0, 255])
        near(image.pixel(x: 20, y: 20), [0, 255, 0, 255])
        near(image.pixel(x: 36, y: 20), [0, 0, 255, 255])
        for x in [44, 60, 76] { near(image.pixel(x: x, y: 20), [0, 255, 0, 255]) }
        for y in [4, 14] { near(image.pixel(x: 100, y: y), [0, 255, 0, 255]) }
        for y in [24, 35] { near(image.pixel(x: 100, y: y), [0, 0, 0, 255]) }
        #expect(renderer.shaderStatus(edges) == .ready)
    }


    @Test func preparedDrawRejectsAnAtlasSlotUntilItHasBeenUploaded() throws {
        let pixels = pixel([255, 0, 0, 255])
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        let renderer = try OffscreenGPURenderer()
        let shader = ElementShader(sample)
        let runtime = Runtime(state: (), viewport: Vec2(16, 16), pixelScale: 1) { _, _ in
            el().size(16, 16).bg(.black)
                .child(el().size(16, 16).bg(.white).shader(shader))
        }
        runtime.setSrgbBlend(true)
        let base = runtime.renderFrame(at: 0)
        func prepare() throws -> RenderFrame {
            let placement = atlas.place(pixels, drawnSize: SIMD2(repeating: 16))
            let placed = try #require(placement)
            var frame = base
            let slot = ElementShaderTexture(
                page: UInt32(placed.page), atlasUV: SIMD4<Float>(placed.rect),
                placeRect: SIMD4(0, 0, 16, 16), size: SIMD2(1, 1), flags: IMAGE_FLAG_NEAREST,
                contentTag: atlas.placedVersion(pixels, placed)
            )
            let original = try #require(base.elementShaders.first)
            let draw = original.withTextures([slot])
            frame.elementShaders = [draw]
            frame.instances[Int(draw.layerInstance)].uv = packU64ToFloat4(draw.stateHash)
            frame.instanceStream = nil
            return frame
        }
        let a = try prepare()
        let red = try renderer.uploadImages(&atlas)
        #expect(try renderer.renderOffscreen(a, images: red).pixel(x: 8, y: 8) == [255, 0, 0, 255])
        pixels.set(width: 1, height: 1, rgba: [0, 255, 0, 255])
        let b = try prepare()
        #expect(try renderer.renderOffscreen(b, images: red).pixel(x: 8, y: 8) == [0, 0, 0, 255])
        let green = try renderer.uploadImages(&atlas)
        #expect(try renderer.renderOffscreen(b, images: green).pixel(x: 8, y: 8) == [0, 255, 0, 255])
        #expect(try renderer.renderOffscreen(a, images: green).pixel(x: 8, y: 8) == [0, 0, 0, 255])
    }

    @Test func rejectedHiddenShaderReturnsToUnshadedSource() throws {
        let invalid = ShaderSpec("invalid")
        let runtime = Runtime(state: (), viewport: Vec2(16, 16), pixelScale: 1) { _, _ in
            el().size(16, 16).bg(.white).shader(ElementShader(invalid).hideWhileCompiling())
        }
        let renderer = try OffscreenGPURenderer()
        let frame = try renderer.frame(runtime, at: 0)
        let image = try renderer.renderOffscreen(frame)
        near(image.pixel(x: 8, y: 8), [255,255,255,255])
        #expect(renderer.shaderStatus(invalid) == .failed)
    }
    #endif
}

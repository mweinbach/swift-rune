#if canImport(Metal)
import Metal
#endif
import Foundation
import Testing
import RuneRef
@testable import Rune

@Suite("Uncached layer render reuse")
struct LayerRenderReuseTests {
    private var rect: SIMD4<Float> { SIMD4(0, 0, 96, 64) }

    private func layer(_ scale: Float = 1, _ alpha: Float = 0.5) -> RenderInstance {
        RenderInstance.beginLayer(bounds: rect, clip: NO_CLIP, spec: LayerSpec(opacity: alpha))
            .affine([scale, 0, 0, scale, (1 - scale) * 48, (1 - scale) * 32])
    }

    private func content() -> RenderInstance {
        RenderInstance(rect: rect, radii: SIMD4(repeating: 6), fill: SIMD4(0.9, 0.2, 0.1, 1), clip: NO_CLIP)
    }

    private func scene(_ items: [RenderInstance]) -> RenderFrame {
        RenderFrame(width: 96, height: 64, clearColor: .zero, instances: items)
    }

    private func stamps(_ frame: RenderFrame, format: GpuTextureFormat = .rgba16Float) -> [SIMD2<UInt64>] {
        let plan = LayerScopeScan(instances: frame.instances, viewport: SIMD2(96, 64))
        return LayerRenderReuse.signatures(frame, scopes: plan.scopes, format: format, directImages: false)
    }

    @Test func onlyTheOuterCompositeIsExcludedFromTheRaster() {
        var frame = scene([layer(), layer(0.8), content(), .endLayer(), .endLayer()])
        let initial = stamps(frame)
        #expect(initial.count == 2 && !initial.contains(.zero))
        frame.instances[0] = layer(1.01, 0.7)
        #expect(stamps(frame) == initial)
        frame.instances[1] = layer(0.8, 0.2)
        let nested = stamps(frame)
        #expect(nested[0] != initial[0] && nested[1] == initial[1])
        #expect(stamps(frame, format: .bgra8Unorm)[1] != nested[1])
        frame.fadeStops.y = 0.6
        #expect(stamps(frame)[1] != nested[1])
        frame.instances[1].params.w = layerMaskParam
        #expect(stamps(frame) == [.zero, .zero])
    }

    @Test func effectBackdropAndSurfaceSlotsNeverAliasStaticPixels() {
        for kind in [KIND_EFFECT, KIND_BACKDROP_BLUR] {
            var extra = content()
            extra.params.y = kind
            let frame = scene([layer(), content(), extra, .endLayer()])
            #expect(stamps(frame) == [.zero])
        }
        var frame = scene([layer(), content(), .endLayer()])
        frame.surfaces = [SurfaceDraw(surface: NativeSurface(), beforeInstance: 2, rect: rect)]
        #expect(stamps(frame) == [.zero])
        frame.surfaces[0].beforeInstance = 3
        #expect(stamps(frame)[0] != .zero)
        frame.instances.removeLast()
        #expect(stamps(frame) == [.zero])
    }

    @Test func changingOnlyUnusedPagesLeavesSiblingStampsIntact() {
        var item = content()
        item.params.y = KIND_IMAGE
        var other = content()
        other.params.y = KIND_GLYPH
        other.radii = .zero
        var frame = scene([layer(), item, .endLayer(), layer(), other, .endLayer()])
        frame.glyphPages = [R8Atlas(texels: [127]), R8Atlas(texels: [255])]
        frame.imagePages = [RGBA8Atlas(texels: [255, 0, 0, 255]), RGBA8Atlas(texels: [0, 0, 255, 255])]
        let first = stamps(frame)
        #expect(!first.contains(.zero))
        frame.imagePages[1].texels[0] = 250
        frame.glyphPages[1].texels[0] = 128
        #expect(stamps(frame) == first)
        frame.glyphPages[0].texels[0] = 128
        let changed = stamps(frame)
        #expect(changed[0] == first[0] && changed[1] != first[1])
        frame.imagePages[0].texels[0] = 250
        let changedAgain = stamps(frame)
        #expect(changedAgain[0] != changed[0] && changedAgain[1] == changed[1])
    }

    #if canImport(Metal) || canImport(CRuneOffscreenGL)
    @Test @MainActor func emptyFractionalClipsCannotGrowThroughBlurOrRounding() throws {
        let renderer = try OffscreenGPURenderer()
        for clip: SIMD4<Float> in [SIMD4(10.4, 20.4, 10.4, 20.4), SIMD4(10.4, 20.6, 10.4, 50), SIMD4(10.6, 20.4, 10.4, 50)] {
            var cache = RenderInstance.beginLayer(bounds: rect, clip: clip)
            cache.params.w = 1
            cache.radii = packU64ToFloat4(42)
            cache.uv = packU64ToFloat4(7)
            let markers: [RenderInstance] = [
                .beginLayer(bounds: rect, clip: clip, spec: LayerSpec(opacity: 0.5)),
                .beginLayer(bounds: rect, clip: clip, spec: LayerSpec(blur: 4)),
                .beginLayer(bounds: rect, clip: clip, spec: LayerSpec(clipRadius: 6)),
                RenderInstance.beginLayer(bounds: rect, clip: clip).turned(angle: 0.4, pivot: SIMD2(48, 32)),
                cache, .beginLayer(bounds: rect, clip: clip),
            ]
            let frame = scene(markers.flatMap { [$0, content(), .endLayer()] })
            let plan = LayerScopeScan(instances: frame.instances, viewport: SIMD2(96, 64))
            #expect(plan.scopes.allSatisfy { $0.planned == .hidden })
            let output = try renderer.renderOffscreen(frame)
            #expect(output.rgba.allSatisfy { $0 == 0 })
            #expect(renderer.layerStats().targets == 0 && renderer.layerStats().extraPasses == 0)
        }
        let valid = RenderInstance.beginLayer(bounds: rect, clip: SIMD4(10.4, 20.4, 10.6, 20.6),
                                             spec: LayerSpec(opacity: 0.5))
        let next = try renderer.renderOffscreen(scene([valid, content(), .endLayer()]))
        #expect(next.pixel(x: 10, y: 20).w > 0)
        #expect(renderer.layerStats().extraPasses == 1)
    }

    @Test @MainActor func affineScaleAndOpacityCanOvershootWithoutRerasterizing() throws {
        let renderer = try OffscreenGPURenderer()
        let cold = try OffscreenGPURenderer()
        let scales: [Float] = [0.97, 0.99, 1.004, 1.001, 1, 0.86]
        for (index, scale) in scales.enumerated() {
            let alpha = Float(index + 2) / 8
            let frame = scene([layer(scale, alpha), content(), .endLayer()])
            let pixels = try renderer.renderOffscreen(frame)
            #expect(renderer.layerStats().extraPasses == (index == 0 ? 1 : 0))
            #expect(abs(Int(pixels.pixel(x: 48, y: 32).w) - Int((alpha * 255).rounded())) <= 1)
            // Force a fresh raster on the reference renderer at every step.
            var seed = frame
            seed.instances[1].fill = SIMD4(0, 1, 0, 1)
            _ = try cold.renderOffscreen(seed)
            #expect(try cold.renderOffscreen(frame).rgba == pixels.rgba)
            #expect(cold.layerStats().extraPasses == 1)
        }
    }

    @Test @MainActor func advancingASurfaceKeepsItsStationaryFadeSibling() throws {
        let renderer = try OffscreenGPURenderer()
        let surface = NativeSurface()
        let left: SIMD4<Float> = [0, 0, 48, 64]
        let right: SIMD4<Float> = [48, 0, 48, 64]
        let spec = LayerSpec(opacity: 0.6)
        let marker = RenderInstance.beginLayer(bounds: left, clip: left, spec: spec)
            .withFadeStops([0.2, 0.85])
        var frame = scene([
            marker, RenderInstance(rect: [4, 4, 32, 32], fill: [1, 0, 0, 1]), .endLayer(),
            .beginLayer(bounds: right, clip: [48, 0, 96, 64], spec: spec),
            RenderInstance(rect: [52, 4, 32, 32], fill: [0, 0, 1, 1]), .endLayer()
        ])
        frame.surfaces = [SurfaceDraw(surface: surface, fit: .stretch, beforeInstance: 5, rect: [58, 8, 10, 10])]
        func publish(_ color: [UInt8], _ id: UInt64) throws {
            let bytes = try ByteFrame(width: 1, height: 1, format: .rgba, color: .srgb, planes: [Data(color)])
            try surface.pushBytes(bytes, frameId: id)
        }
        try publish([0, 255, 0, 255], 1)
        let initial = stamps(frame)
        try #require(initial.count == 2)
        #expect(initial[0] != .zero && initial[1] == .zero)
        let before = try renderer.renderOffscreen(frame)
        #expect(renderer.layerEncodePasses() == 2)
        try publish([255, 255, 255, 255], 2)
        #expect(stamps(frame) == initial)
        let after = try renderer.renderOffscreen(frame)
        #expect(renderer.layerEncodePasses() == 1)
        #expect(after.pixel(x: 20, y: 20) == before.pixel(x: 20, y: 20))
        #expect(after.pixel(x: 63, y: 13) != before.pixel(x: 63, y: 13))
        let fresh = try OffscreenGPURenderer()
        #expect(try fresh.renderOffscreen(frame).rgba == after.rgba)
    }

    @Test @MainActor func siblingsOnlyRenderWhenTheirOwnPixelsChange() throws {
        let renderer = try OffscreenGPURenderer()
        var left = content(), right = content()
        left.rect = SIMD4(0, 0, 48, 64)
        right.rect = SIMD4(48, 0, 48, 64)
        var frame = scene([layer(), left, .endLayer(), layer(), right, .endLayer()])
        let first = try renderer.renderOffscreen(frame)
        #expect(renderer.layerStats().extraPasses == 2)
        frame.instances[0].fill.w = 0.25
        frame.instances[3].fill.w = 0.75
        let second = try renderer.renderOffscreen(frame)
        #expect(renderer.layerStats().extraPasses == 0)
        #expect(first.pixel(x: 24, y: 32).w > second.pixel(x: 24, y: 32).w)
        #expect(first.pixel(x: 72, y: 32).w < second.pixel(x: 72, y: 32).w)
        frame.instances[1].fill = SIMD4(0, 0, 1, 1)
        let third = try renderer.renderOffscreen(frame)
        #expect(renderer.layerStats().extraPasses == 1)
        #expect(third.pixel(x: 24, y: 32).x == 0)
        #expect(third.pixel(x: 72, y: 32) == second.pixel(x: 72, y: 32))
    }

    @Test @MainActor func aResolvedBlurReusesPixelsUntilItsSigmaChanges() throws {
        let renderer = try OffscreenGPURenderer()
        var block = content()
        block.rect = SIMD4(24, 16, 48, 32)
        var frame = scene([layer(), block, .endLayer()])
        frame.instances[0].params.z = 3
        let first = try renderer.renderOffscreen(frame)
        #expect(renderer.layerStats().extraPasses == 3)
        #expect(first.pixel(x: 23, y: 32).w > 0)
        frame.instances[0].fill.w = 0.75
        let second = try renderer.renderOffscreen(frame)
        #expect(renderer.layerStats().extraPasses == 0)
        #expect(second.pixel(x: 23, y: 32).w > first.pixel(x: 23, y: 32).w)
        frame.instances[0].params.z = 6
        let third = try renderer.renderOffscreen(frame)
        #expect(renderer.layerStats().extraPasses == 5)
        #expect(third.pixel(x: 17, y: 32).w > second.pixel(x: 17, y: 32).w)
    }

    @Test @MainActor func nestedBlurReusesIndependentTargetsAndCountsOnlyEncodedPasses() throws {
        let renderer = try OffscreenGPURenderer()
        let cold = try OffscreenGPURenderer()
        let outer = SIMD4<Float>(8, 6, 36, 24)
        let inner = SIMD4<Float>(16, 12, 16, 12)
        func draw(_ x: Float, _ opacity: Float, _ fill: SIMD4<Float>, _ blur: Float, _ passes: Int) throws {
            let frame = RenderFrame(width: 64, height: 48, clearColor: .zero, instances: [
                .beginLayer(bounds: outer, clip: NO_CLIP, spec: LayerSpec(opacity: opacity, blur: 2)),
                RenderInstance(rect: outer, fill: fill),
                .beginLayer(bounds: inner, clip: NO_CLIP, spec: LayerSpec(blur: blur)),
                RenderInstance(rect: inner, fill: [0, 1, 0, 1]), .endLayer(), .endLayer(),
                RenderInstance(rect: [x, 38, 8, 6], fill: [1, 1, 0, 1])
            ])
            let output = try renderer.renderOffscreen(frame)
            #expect(renderer.layerStats().extraPasses == passes)
            var seed = frame
            seed.instances[3].fill = [0, 0, 1, 1]
            _ = try cold.renderOffscreen(seed)
            let expected = try cold.renderOffscreen(frame)
            #expect(output.rgba == expected.rgba)
            #expect(cold.layerStats().extraPasses == (blur <= 3 ? 6 : 8))
        }
        try draw(4, 0.75, [1, 0, 0, 1], 2, 6)
        try draw(20, 0.75, [1, 0, 0, 1], 2, 0)
        try draw(20, 0.5, [1, 0, 0, 1], 2, 0)
        try draw(20, 0.5, [1, 0, 0, 1], 4, 8)
        try draw(36, 0.5, [1, 0, 0, 1], 4, 0)
        try draw(36, 0.5, [0, 0, 1, 1], 4, 3)
    }

    @Test @MainActor func nestedBlurRetainsOffClipInputWithinGaussianSupport() throws {
        let renderer = try OffscreenGPURenderer()
        let extent = SIMD4<Float>(0, 0, 512, 512)
        let shape = SIMD4<Float>(232, 246, 6, 20)
        var frame = RenderFrame(width: 512, height: 512, clearColor: .zero, instances: [
            .beginLayer(bounds: extent, clip: NO_CLIP, spec: LayerSpec(blur: 3)),
            .beginLayer(bounds: extent, clip: NO_CLIP, spec: LayerSpec(blur: 2)),
            .beginLayer(bounds: shape, clip: NO_CLIP, spec: LayerSpec(blur: 1)),
            RenderInstance(rect: shape, fill: SIMD4(repeating: 1)), .endLayer(), .endLayer(), .endLayer()
        ])
        let reference = try renderer.renderOffscreen(frame)
        frame.instances[0].clip = [240, 240, 272, 272]
        let scan = LayerScopeScan(instances: frame.instances, viewport: SIMD2(512, 512))
        for scope in scan.scopes {
            let rect = LayerPlannerConstants.rectOf(scope.edges)
            #expect(rect.z <= 64 && rect.w <= 64)
        }
        let output = try renderer.renderOffscreen(frame)
        var halo = false
        var worst = 0
        for y in 0..<512 {
            for x in 0..<512 {
                let offset = (y * 512 + x) * 4 + 3
                let inside = (240..<272).contains(x) && (240..<272).contains(y)
                let expected = inside ? reference.rgba[offset] : 0
                worst = max(worst, abs(Int(output.rgba[offset]) - Int(expected)))
                if inside && output.rgba[offset] > 0 { halo = true }
            }
        }
        #expect(worst <= 1)
        #expect(halo)
    }

    @Test @MainActor func bitmapMaskEditsInvalidateEarlierLayerPixels() throws {
        let renderer = try OffscreenGPURenderer()
        let mask = RenderInstance(rect: SIMD4(24, 16, 32, 32), fill: SIMD4(repeating: 1),
                                  params: SIMD4(0, KIND_GLYPH, 0, 1))
        var frame = scene([layer(), mask, .endLayer()])
        frame.glyphs = R8Atlas(width: 32, height: 32, texels: Array(repeating: 255, count: 1024))
        let first = try renderer.renderOffscreen(frame)
        #expect(first.pixel(x: 36, y: 24).w > 120)
        frame.instances[0].fill.w = 0.85
        let second = try renderer.renderOffscreen(frame)
        #expect(renderer.layerStats().extraPasses == 0)
        #expect(second.pixel(x: 36, y: 24).w > 210)
        frame.glyphs.texels = Array(repeating: 0, count: 1024)
        let changed = try renderer.renderOffscreen(frame)
        #expect(renderer.layerStats().extraPasses == 1)
        #expect(changed.pixel(x: 36, y: 24).w == 0)
    }

    @Test @MainActor func refreshingTheOtherGpuPageDoesNotInvalidateThisLayer() throws {
        let renderer = try OffscreenGPURenderer()
        func row(_ rgba: [UInt8]) -> [UInt8] { Array(repeating: rgba, count: 1025).flatMap { $0 } }
        let red = Pixels.fromRGBA(width: 1025, height: 1, rgba: row([255, 0, 0, 255]))
        let green = Pixels.fromRGBA(width: 1025, height: 1, rgba: row([0, 255, 0, 255]))
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        let a = atlas.place(red, drawnSize: SIMD2(1025, 1))
        let b = atlas.place(green, drawnSize: SIMD2(1025, 1))
        let slot = try #require(a)
        #expect(slot.page != b?.page)
        atlas.endFrame()
        let item = RenderInstance(rect: rect, fill: SIMD4(repeating: 1),
            params: SIMD4(Float(slot.page), KIND_IMAGE, 0, 0), uv: SIMD4<Float>(slot.rect))
        var frame = scene([layer(), item, .endLayer()])
        let first = try renderer.renderOffscreen(frame, images: &atlas)
        #expect(renderer.layerStats().extraPasses == 1)
        #expect(first.pixel(x: 48, y: 32).x > 120)
        green.set(width: 1025, height: 1, rgba: row([255, 255, 0, 255]))
        #expect(atlas.tryRefreshShownInPlace()?.count == 1)
        frame.instances[0].fill.w = 0.7
        let unrelated = try renderer.renderOffscreen(frame, images: &atlas)
        #expect(renderer.layerStats().extraPasses == 0)
        #expect(unrelated.pixel(x: 48, y: 32).x > 170)
        red.set(width: 1025, height: 1, rgba: row([0, 0, 255, 255]))
        #expect(atlas.tryRefreshShownInPlace()?.count == 1)
        frame.instances[0].fill.w = 0.85
        let changed = try renderer.renderOffscreen(frame, images: &atlas)
        #expect(renderer.layerStats().extraPasses == 1)
        #expect(changed.pixel(x: 48, y: 32).z > 210)
        withExtendedLifetime((red, green)) {}
    }
    #endif

    #if canImport(Metal) && canImport(QuartzCore)
    @Test @MainActor func heldAndLateSubmissionsCannotSupplyAReusedTexture() throws {
        let renderer = try MetalRenderer()
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb,
                                                        width: 96, height: 64, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        let target = try #require(renderer.device.makeTexture(descriptor: d))
        func encode(_ frame: RenderFrame) throws -> MTLCommandBuffer {
            let commands = try #require(renderer.commandQueue.makeCommandBuffer())
            try renderer.drawRange(frame: frame, into: target, commandBuffer: commands).get()
            return commands
        }
        func submit(_ commands: MTLCommandBuffer) throws {
            commands.commit()
            commands.waitUntilCompleted()
            if let error = commands.error { throw error }
        }
        var frame = scene([layer(), content(), .endLayer()])
        let held = try encode(frame)
        try submit(try #require(renderer.commandQueue.makeCommandBuffer()))
        frame.instances[0].fill.w = 0.65
        try submit(try encode(frame))
        #expect(renderer.layerStats().extraPasses == 1)
        frame.instances[1].fill = SIMD4(0, 1, 0, 1)
        try submit(try encode(frame))
        try submit(held)
        frame.instances[0].fill.w = 0.8
        try submit(try encode(frame))
        var pixel = SIMD4<UInt8>.zero
        target.getBytes(&pixel, bytesPerRow: 4, from: MTLRegionMake2D(48, 32, 1, 1), mipmapLevel: 0)
        #expect(pixel.z == 0 && pixel.y > 180)
    }
    #endif
}

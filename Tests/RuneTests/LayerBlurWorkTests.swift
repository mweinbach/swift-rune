import Testing
#if canImport(Metal)
@preconcurrency import Metal
#endif
@testable import Rune

@Suite("Adaptive Gaussian work textures")
struct LayerBlurWorkTests {
    @Test func bucketGrowthAndReclamationFollowUsedArea() {
        let cap = SIMD2<UInt32>(2816, 1472)
        func size(_ have: SIMD2<UInt32>?, _ target: SIMD2<Float>) -> SIMD2<UInt32> {
            LayerBlurConstants.workTargetSize(have: have, target: target, cap: cap)
        }
        #expect(size(nil, [348, 180]) == [384, 192])
        #expect(size(nil, [522, 270]) == [576, 320])
        #expect(size([576, 320], [400, 220]) == [576, 320])
        #expect(size([384, 192], [420, 210]) == [768, 384])
        #expect(size([1536, 768], [2000, 1000]) == cap)
        #expect(size(cap, [348, 180]) == [384, 192])
        #expect(size([64, 512], [256, 64]) == [256, 64])
        #expect(size(nil, [.nan, .infinity]) == [64, 1472])
        #expect(LayerBlurConstants.workTargetSize(have: nil, target: [1, 1], cap: [0, 13]) == [1, 13])
        #expect(LayerBlurKernel.make(sigma: .nan).taps == [SIMD2(0, 1)])
        #expect(LayerBlurKernel.make(sigma: .infinity) == LayerBlurKernel.make(sigma: 64))
    }

    @Test func passConstantsUseLogicalContentAndIndependentAxisScales() {
        let key = LayerBlurWorkPlan.Key(size: [449, 147], sigma: 12, additive: true)
        let work = LayerBlurWorkPlan(key: key)
        #expect(work.reduced == [113, 37])
        #expect(work.passCount == 4)
        #expect((0..<work.passCount).map(work.mode) == [2, 0, 1, 3])
        #expect(work.outputSize(2) == work.reduced)
        #expect(work.outputSize(3) == key.size)
        var values = [SIMD4<Float>](repeating: .zero, count: LayerBlurWorkPlan.uniformCount)
        for pass in 0..<work.passCount {
            values.withUnsafeMutableBufferPointer { work.write(pass: pass, into: $0) }
            let input = pass == 0 ? key.size : work.reduced
            #expect(values[0].x == input.x && values[0].y == input.y)
            #expect(values[0].z == Float(work.mode(pass)))
            if pass == 0 {
                #expect(values[1] == SIMD4<Float>(449.0 / 113.0, 147.0 / 37.0, 0, 0))
            } else if pass == 3 {
                #expect(abs(values[1].x * 449 - 113) < 0.001)
                #expect(abs(values[1].y * 147 - 37) < 0.001)
            } else {
                let taps = pass == 1 ? work.kernel.taps : work.kernel.verticalTaps
                #expect(values[1] == [1, 1, 0, 0])
                #expect(values[0].w == Float(taps.count))
                #expect(values[2].y == taps[0].y)
                #expect(values[3].x == taps[1].x)
                #expect(values.last == .zero)
            }
        }
        #expect(work.kernel.taps != work.kernel.verticalTaps)
        let direct = LayerBlurWorkPlan(key: .init(size: key.size, sigma: 3, additive: false))
        #expect(direct.passCount == 2)
        #expect(direct.mode(0) == 0 && direct.mode(1) == 1)
        #expect(direct.outputSize(0) == key.size && direct.outputSize(1) == key.size)
    }

    #if canImport(Metal)
    @Test func metalReusesConstantsWithoutOverwritingReadersOrHoldingUnusedWork() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let first = try #require(queue.makeCommandBuffer())
        let second = try #require(queue.makeCommandBuffer())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: 512, height: 192, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        let source = try #require(device.makeTexture(descriptor: descriptor))
        let scratch = MetalLayerBlurScratch()
        let key = LayerBlurWorkPlan.Key(size: [449, 147], sigma: 12, additive: true)
        func prepare(_ command: MTLCommandBuffer, _ key: LayerBlurWorkPlan.Key) throws {
            let prepared = scratch.prepare(device: device, command: command, source: source,
                                           format: .rgba16Float, key: key)
            _ = try #require(prepared)
        }
        try prepare(first, key)
        #expect(scratch.primary?.width == 128 && scratch.primary?.height == 64)
        #expect(scratch.textureBytes == 2 * 128 * 64 * 8)
        #expect(scratch.allocations == 2 && scratch.uniformWrites == 4)
        try prepare(second, key)
        #expect(scratch.allocations == 2 && scratch.uniformWrites == 4)
        try prepare(second, .init(size: key.size, sigma: 3, additive: false))
        #expect(scratch.primary?.width == 512 && scratch.secondary == nil)
        #expect(scratch.allocations == 3 && scratch.uniformWrites == 6)
        try prepare(second, key)
        #expect(scratch.uniformWrites == 6)
        #expect(scratch.allocations == 5 && scratch.secondary != nil)
    }
    #endif

    #if canImport(CRuneOffscreenGL) && !canImport(Metal)
    @Test @MainActor func reducedScratchAndKernelUniformsSurviveLiveColorChanges() throws {
        let renderer = try OffscreenGPURenderer()
        let rect = SIMD4<Float>(48, 38, 449, 147)
        func draw(_ sigma: Float, _ color: SIMD4<Float>) throws -> RenderFrame {
            // A regular source-over blur fits the atlas. Use an additive
            // layer to exercise the standalone kernel and scratch targets
            // on every build, including release builds without test hooks.
            let frame = RenderFrame(width: 560, height: 229, clearColor: .zero, instances: [
                .beginLayer(bounds: rect, clip: NO_CLIP, spec: LayerSpec(blend: .plusLighter, blur: sigma)),
                RenderInstance(rect: rect, fill: color), .endLayer()
            ])
            let result = try renderer.renderOffscreen(frame)
            #expect(renderer.blurAtlasStats().pages == 0)
            let center = result.pixel(x: 240, y: 110)
            #expect(center.w > 240)
            #expect((center.x > center.y) == (color.x > color.y))
            return frame
        }
        _ = try draw(24, [1, 0, 0, 1])
        let initial = renderer.gl.layerBlurStats
        #expect(initial.width > 0 && initial.width <= 128)
        #expect(initial.height > 0 && initial.height <= 64)
        #expect(initial.width == initial.secondary_width && initial.height == initial.secondary_height)
        #expect(initial.kernel_writes == 1)
        _ = try draw(24, [0, 1, 0, 1])
        #expect(renderer.gl.layerBlurStats.kernel_writes == initial.kernel_writes)
        _ = try draw(2, [1, 0, 0, 1])
        let direct = renderer.gl.layerBlurStats
        #expect(direct.width >= 449 && direct.height >= 147)
        #expect(direct.secondary_width == 0 && direct.secondary_height == 0)
        #expect(direct.kernel_writes > initial.kernel_writes)
        let again = try draw(24, [1, 0, 0, 1])
        #expect(renderer.gl.layerBlurStats.width == initial.width)
        let afterResize = try renderer.renderOffscreen(again)
        let cold = try OffscreenGPURenderer()
        #expect(try cold.renderOffscreen(again).rgba == afterResize.rgba)
    }
    #endif
}

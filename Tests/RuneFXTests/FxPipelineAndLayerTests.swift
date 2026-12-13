import Foundation
import Testing
@testable import Rune
@testable import RuneFX

#if canImport(Metal)
import Metal

@MainActor
struct FxMetalCacheTests {
    @Test func archiveIsSharedByLazyEffectsUtilitiesAndFire() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let empty = try FxRenderer(device: device)
        #expect(empty.pipelineCache == nil)
        #expect(empty.compiledPipelineCount == 0)

        let cache = try MetalPipelineCache(device: device)
        let fx = try FxRenderer(device: device, pipelineCache: cache)
        #expect(fx.pipelineCache === cache)
        #expect(fx.compiledPipelineCount == 0)
        _ = try fx.pipeline(for: .glow)
        _ = try fx.pipeline(for: .glow)
        #expect(fx.builtPipelines == 1)
        #expect(fx.compiledPipelineCount == 1)

        fx.setFireSim(true)
        fx.setFireSim(true)
        #expect(fx.compiledPipelineCount == 7)
        fx.setFireSim(false)
        #expect(fx.compiledPipelineCount == 7)
        fx.setFireSim(true)
        #expect(fx.compiledPipelineCount == 13)
        try fx.compileUtilityPipelines()
        #expect(fx.compiledPipelineCount == 16)
        try fx.compileUtilityPipelines()
        #expect(fx.compiledPipelineCount == 16)
        #expect(fx.builtPipelines == 1)
    }
}
#endif

#if canImport(CRuneGL) && canImport(CRuneOffscreenGL)
import CRuneGL
import CRuneOffscreenGL

@MainActor
struct FxGLCacheAndLayerTests {
    private let size = SIMD2<UInt32>(96, 96)
    private let card = FxShape.rounded(x: 16, y: 16, w: 64, h: 64, radius: 0)

    @Test func lazilyCompilesExactlyTheProgramsUsedAndCountsFireAcrossToggles() throws {
        let context = try OffscreenGLContext()
        defer { context.close() }
        let ui = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES)
        defer { ui.close() }
        let empty = try FxGLRenderer(resolve: OffscreenGLContext.resolve)
        #expect(empty.pipelineCache == nil)
        #expect(empty.compiledPipelineCount == 0)
        empty.close()
        #if os(Linux) || os(Android)
        let cache = GLProgramCache.shared.compositorCache(for: ui.adapter)
        #else
        let cache: CompositorPipelineCache? = nil
        #endif
        let fx = try FxGLRenderer(resolve: OffscreenGLContext.resolve, pipelineCache: cache)
        defer { fx.close() }
        #expect((fx.pipelineCache != nil) == (cache != nil))
        #expect(fx.compiledPipelineCount == 0)
        let layer = Fx.glow(GlowParams()).on(card)
        let graph = fx.prepare(viewport: size, layers: [layer])
        var target = try fx.target(size, format: RuneGLPassRGBA16F)
        defer { rune_gl_pass_delete_target(fx.device, &target) }
        rune_gl_pass_clear(fx.device, target, 0, 0, 0, 0)
        try fx.encode(graph: graph, viewport: size, framebuffer: target.framebuffer)
        try fx.encode(graph: graph, viewport: size, framebuffer: target.framebuffer)
        #expect(fx.builtPipelines == 1)
        #expect(fx.compiledPipelineCount == 1)
        fx.setFireSim(true)
        fx.setFireSim(true)
        #expect(fx.compiledPipelineCount == 7)
        fx.setFireSim(false)
        #expect(fx.compiledPipelineCount == 7)
        fx.setFireSim(true)
        #expect(fx.compiledPipelineCount == 13)
        try fx.warmAll()
        #expect(fx.builtPipelines == FxEffectKind.allCases.count)
        #expect(fx.compiledPipelineCount == FxEffectKind.allCases.count + 3 + 12)
        let afterWarmup = fx.compiledPipelineCount
        try fx.warmAll()
        #expect(fx.compiledPipelineCount == afterWarmup)
        cache?.notePipelineCompiled()
    }

    @Test func croppedTargetKeepsWindowCoordinatesAndDamageScissor() throws {
        let context = try OffscreenGLContext()
        defer { context.close() }
        let fx = try FxGLRenderer(resolve: OffscreenGLContext.resolve, options: FxOptions(srgbBlend: true))
        defer { fx.close() }
        let layer = Fx.fill(FillParams(.meshGradient(.dusk()))).on(card)
        let graph = fx.prepare(viewport: size, layers: [layer])
        func pixels(_ size: SIMD2<UInt32>, origin: SIMD2<Float>,
                    scissor: SIMD4<UInt32>?) throws -> [UInt8] {
            var target = try fx.target(size, format: RuneGLPassRGBA8)
            defer { rune_gl_pass_delete_target(fx.device, &target) }
            rune_gl_pass_clear(fx.device, target, 0, 0, 0, 0)
            try fx.encode(graph: graph, viewport: self.size, framebuffer: target.framebuffer,
                          origin: origin, targetSize: size, scissor: scissor)
            var result = [UInt8](repeating: 0, count: Int(size.x * size.y) * 4)
            var error = [CChar](repeating: 0, count: 512)
            let status = result.withUnsafeMutableBufferPointer { bytes in
                rune_gl_pass_read(fx.device, target, bytes.baseAddress, bytes.count, &error, 512)
            }
            try #require(status != 0)
            return result
        }
        let full = try pixels(size, origin: .zero, scissor: nil)
        let crop = try pixels(SIMD2(24, 28), origin: SIMD2(23, 29), scissor: SIMD4(2, 5, 19, 13))
        var maxError = 0
        var visible = 0
        for y in 0..<28 {
            for x in 0..<24 {
                let i = ((27 - y) * 24 + x) * 4
                let j = ((95 - y - 29) * 96 + x + 23) * 4
                let inside = (2..<21).contains(x) && (5..<18).contains(y)
                for channel in 0..<4 {
                    let expected: UInt8 = inside ? full[j + channel] : 0
                    maxError = max(maxError, abs(Int(expected) - Int(crop[i + channel])))
                }
                if crop[i + 3] > 0 { visible += 1 }
            }
        }
        #expect(visible == 19 * 13)
        #expect(maxError <= 1)
    }

    private final class MeshCompositor: Compositor {
        typealias State = Int
        var error: Error?
        var origins: [SIMD2<Float>] = []
        var formats: [GpuTextureFormat] = []
        var isolated: [Bool] = []
        var cacheWasPassed = false
        func render(frame: CompositorFrame<Int>) {
            do {
                let target = try #require(frame.openGL)
                let cache = frame.pipelineCache()
                let fx = try FxGLRenderer(resolve: target.resolve, pipelineCache: cache)
                defer { fx.close() }
                cacheWasPassed = (cache != nil) == (fx.pipelineCache != nil)
                let size = SIMD2(UInt32(target.pixelSize.width), UInt32(target.pixelSize.height))
                try frame.drawUI(withEffects: { pass in
                    let site = pass.site
                    self.origins.append(site.origin)
                    self.formats.append(site.format)
                    self.isolated.append(site.inLayer)
                    let rect = site.instance.rect
                    let shape = FxShape.rounded(x: rect.x, y: rect.y, w: rect.z, h: rect.w, radius: 0)
                    let layer = Fx.fill(FillParams(.meshGradient(.dusk()))).on(shape)
                    let graph = fx.prepare(viewport: size, layers: [layer],
                                           slots: [FxSlot(scale: 1, clip: site.instance.clip, fade: site.instance.fade)])
                    try fx.drawLayer(in: pass, graph: graph, viewport: size, layer: 0)
                })
                if fx.compiledPipelineCount > 0 { frame.notePipelineCompiled() }
            } catch { self.error = error }
        }
    }

    @Test func layeredMeshTakesParentOpacityAndRoundedClipInBothBlendModes() throws {
        let context = try OffscreenGLContext()
        defer { context.close() }
        let ui = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES)
        defer { ui.close() }
        func render(_ srgb: Bool, isolated: Bool) throws -> Frame {
            let runtime = Runtime<Int>(state: 0, viewport: Vec2(96, 96), pixelScale: 1) { _, _ in
                let fill: El<Int> = el().absolute(x: 0, y: 0).size(64, 64).effect(1)
                var card: El<Int> = el().absolute(x: 16, y: 16).size(64, 64).child(fill)
                if isolated {
                    card = card.opacity(0.5).clipRounded(24)
                        .child(el().absolute(x: 48, y: 48).size(8, 8).bg(.white))
                }
                return el().size(96, 96).bg(Color.hex("#202020")!).child(card)
            }
            runtime.setSrgbBlend(srgb)
            let compositor = MeshCompositor()
            let image = try context.withFramebuffer(width: 96, height: 96) {
                try ui.draw(runtime.renderFrame(at: 0), compositor: AnyCompositor(compositor),
                            runtime: runtime, at: 0)
            }
            if let error = compositor.error { throw error }
            #expect(compositor.cacheWasPassed)
            #expect(compositor.origins.count == 1)
            #expect(compositor.isolated == [isolated])
            #expect(compositor.formats == [srgb ? .rgba8Unorm : .rgba8UnormSrgb])
            if isolated { #expect(compositor.origins.first != .zero) }
            return image
        }
        for srgb in [false, true] {
            let plain = try render(srgb, isolated: false)
            let isolated = try render(srgb, isolated: true)
            for (x, y) in [(40, 40), (60, 30)] {
                let source = plain.pixel(x: x, y: y)
                let layered = isolated.pixel(x: x, y: y)
                for c in 0..<3 {
                    let fg = Float(source[c]) / 255
                    let bg = Float(32) / 255
                    let linear = (FrameCapture.srgbDecode(fg) + FrameCapture.srgbDecode(bg)) * 0.5
                    let expected = srgb ? (fg + bg) * 0.5 : FrameCapture.srgbEncode(linear)
                    #expect(abs(Int(layered[c]) - Int((expected * 255).rounded())) <= 4)
                }
            }
            let corner = isolated.pixel(x: 17, y: 17)
            for c in 0..<3 { #expect(abs(Int(corner[c]) - 32) <= 2) }
        }
    }
}
#endif

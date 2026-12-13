import RuneRef
import Testing
@testable import Rune
#if canImport(CRuneGL)
import CRuneGL
#endif
#if canImport(Metal)
import Metal
#endif

@Suite("Compositor damage and effect-slot projection")
@MainActor
struct DamagedEffectTests {
    private struct Scene {
        var swatch = false
        var shared = false
        var backdrop = false
    }

    private func scene() -> Runtime<Scene> {
        Runtime(state: Scene(), viewport: Vec2(512, 256), pixelScale: 1) { scene, _ in
            let coral = Color(r: 1, g: 0.2, b: 0)
            return el().sizeFull().bg(.black)
                .child(el().key("swatch").absolute(x: 24, y: 40).size(12, 18)
                    .bg(scene.swatch ? coral : .white))
                .child(el().key("shared").absolute(x: 120, y: 130).size(28, 12)
                    .bg(scene.shared ? coral : .white))
                .child(el().key("first").absolute(x: 180, y: 26).size(24, 26).effect(7))
                .child(el().key("second").absolute(x: 128, y: 122).size(40, 32)
                    .effect(8).effectBackdrop(scene.backdrop))
        }
    }

    private final class Paint: Compositor {
        typealias State = Scene
        var unchanged = true
        var partialFrames = true
        var sites: [EffectSite] = []
        var error: (any Error)?
        func render(frame: CompositorFrame<Scene>) {
            if unchanged { frame.effectsUnchanged() }
            sites.removeAll(keepingCapacity: true)
            do {
                try frame.drawUI(withEffects: { pass in
                    self.sites.append(pass.site)
                    #if canImport(CRuneGL)
                    if let gl = pass.openGL {
                        var errors = [CChar](repeating: 0, count: 512)
                        let device = try #require(rune_gl_pass_open(gl.resolve, &errors, 512))
                        defer { rune_gl_pass_close(device) }
                        let vertex = """
                            void main() {
                                vec2 p = vec2(gl_VertexID & 1, gl_VertexID >> 1);
                                gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
                            }
                            """
                        let fragment = """
                            out vec4 color;
                            void main() { color = vec4(0.0, 1.0, 0.0, 1.0); }
                            """
                        let program = try #require(rune_gl_pass_program(device, vertex, fragment, &errors, 512))
                        defer { rune_gl_pass_delete_program(device, program) }
                        let ok = rune_gl_pass_draw(device, program, gl.framebuffer, Int32(gl.pixelSize.width),
                                                   Int32(gl.pixelSize.height), nil, 0, nil, 0,
                                                   RuneGLPassReplace, &errors, 512)
                        #expect(ok != 0)
                    }
                    #endif
                })
            } catch { self.error = error }
        }
    }

    private typealias Draw = (Runtime<Scene>, RenderFrame, AnyCompositor<Scene>) throws -> (Frame, [SIMD4<UInt32>]?)

    private func check(_ draw: Draw, against fresh: Draw) throws {
        let runtime = scene()
        let paint = Paint()
        let full = Paint()
        full.partialFrames = false
        var time: Double = 0
        func step(_ change: ((inout Scene) -> Void)? = nil) throws -> [SIMD4<UInt32>]? {
            time += 0.02
            if let change {
                runtime.update(at: time) { state, tx in change(&state); tx.instant() }
            }
            let frame = runtime.renderFrame(at: time)
            let (a, rects) = try draw(runtime, frame, AnyCompositor(paint))
            if let error = paint.error { throw error }
            let (b, _) = try fresh(runtime, frame, AnyCompositor(full))
            if let error = full.error { throw error }
            #expect(a.rgba == b.rgba)
            return rects
        }
        let initial = try step()
        #expect(initial == nil)
        #expect(paint.sites.map(\.mark) == [7, 8])

        let outside = try step { $0.swatch.toggle() }
        if !FrameDamage.wholeFrames {
            #expect(outside?.count == 1)
            #expect(paint.sites.isEmpty)
        }

        let across = try step { $0.shared.toggle() }
        if !FrameDamage.wholeFrames {
            #expect(across?.count == 1)
            #expect(paint.sites.map(\.mark) == [8])
            #expect(paint.sites.first?.scissor == across?.first)
        }

        paint.unchanged = false
        let moved = try step { $0.swatch.toggle() }
        #expect(moved == nil)
        #expect(paint.sites.map(\.mark) == [7, 8])
        paint.unchanged = true
        paint.partialFrames = false
        let disabled = try step { $0.swatch.toggle() }
        #expect(disabled == nil)
        #expect(paint.sites.map(\.mark) == [7, 8])
        paint.partialFrames = true
        _ = try step { $0.backdrop = true }
        let backdrop = try step { $0.swatch.toggle() }
        #expect(backdrop == nil)
        #expect(paint.sites.map(\.mark) == [7, 8])
    }

    #if (canImport(CRuneGL) && canImport(CRuneOffscreenGL)) || (canImport(Metal) && canImport(QuartzCore))
    @Test func noReadbackSubmissionUsesTheSameDamagePlanAsNativeWindows() throws {
        #if canImport(Metal)
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        #endif
        let gpu = try OffscreenGPURenderer()
        let runtime = scene()
        let paint = Paint()
        let compositor = AnyCompositor(paint)
        func submit(_ time: Double, _ change: ((inout Scene) -> Void)? = nil) throws -> [UInt32] {
            if let change {
                runtime.update(at: time) { state, tx in change(&state); tx.instant() }
            }
            let frame = try gpu.frame(runtime, at: time)
            try gpu.submitOffscreen(frame, compositor: compositor, runtime: runtime, at: time, dt: 1 / 60)
            if let error = paint.error { throw error }
            return paint.sites.map(\.mark)
        }
        let first = try submit(0)
        let disjoint = try submit(0.02) { $0.swatch.toggle() }
        let overlap = try submit(0.04) { $0.shared.toggle() }
        paint.partialFrames = false
        let whole = try submit(0.06) { $0.swatch.toggle() }
        #expect(first == [7, 8] && whole == [7, 8])
        #expect(disjoint == (FrameDamage.wholeFrames ? [7, 8] : []))
        #expect(overlap == (FrameDamage.wholeFrames ? [7, 8] : [8]))
    }
    #endif

    #if canImport(CRuneGL) && canImport(CRuneOffscreenGL)
    @Test func glKeepsDisjointPixelsAndClipsIntersectingSlots() throws {
        let context = try OffscreenGLContext()
        defer { context.close() }
        let partial = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES,
                                             bundledShaderAssets: true, shaderSource: PortableGLRenderer.bundledShader)
        defer { partial.close() }
        let reference = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES,
                                               shaderSource: PortableGLRenderer.bundledShader)
        defer { reference.close() }
        func use(_ renderer: PortableGLRenderer) -> Draw {
            { runtime, frame, compositor in
                let pixels = try context.withFramebuffer(width: frame.width, height: frame.height) {
                    _ = try renderer.draw(frame, compositor: compositor, runtime: runtime, at: runtime.currentTime)
                }
                return (pixels, renderer.presentedDamageRects())
            }
        }
        try check(use(partial), against: use(reference))
    }
    #endif

    #if canImport(Metal) && canImport(QuartzCore)
    @Test func metalKeepsDisjointPixelsAndClipsIntersectingSlots() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        func use(_ renderer: MetalRenderer) -> Draw {
            { runtime, frame, compositor in
                let pixels = try renderer.renderEngine.renderOffscreen(frame, commandQueue: renderer.commandQueue) { target, command in
                    _ = try renderer.encodeCompositor(compositor, frame: frame, into: target, commandBuffer: command,
                                                      runtime: runtime, dt: 0.02, updateMilliseconds: 0)
                }
                return (pixels, renderer.presentedDamageRects())
            }
        }
        try check(use(MetalRenderer(device: device)), against: use(MetalRenderer(device: device)))
    }
    #endif
}

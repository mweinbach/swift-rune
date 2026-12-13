import Testing
@testable import Rune
import RuneFX
import RuneRef
@testable import RuneLab
@testable import RuneGpuCompute
@testable import RuneShowreel
@testable import RuneCursedSettings

#if canImport(Metal) || ((os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL))
@MainActor
@Suite("Example compositor pixels")
struct ExampleCompositorPixelsTests {
    @Test func labLightsMaterialAndPreservesGlyphPainterOrder() throws {
        let gpu = try OffscreenGPURenderer()
        let compositor = LabGfx()
        defer { compositor.releaseGpu() }
        let app = AnyCompositor(compositor)
        let viewport = Vec2(128, 80)
        let white = SIMD4<Float>(repeating: 1)
        let material = RenderInstance(rect: [4, 4, 120, 72], fill: [0.12, 0.15, 0.17, 1],
                                      params: [0, KIND_RECT, 0, 1])
        let ink = RenderInstance(rect: [18, 24, 48, 24], fill: white,
                                 params: [0, KIND_GLYPH, 0, 1], uv: .zero)
        let card = RenderInstance(rect: [42, 16, 64, 48], fill: [0.002, 0.03, 0.37, 1],
                                  params: [0, KIND_RECT, 0, 1])
        var front = ink
        front.rect = [74, 24, 16, 24]
        let atlas = R8Atlas(width: 64, height: 32, texels: Array(repeating: 255, count: 64 * 32))
        func draw(_ instances: [RenderInstance], intensity: Float) throws -> Frame {
            var state = LabState()
            state.lamp = Vec2(16, 16)
            let index = try #require(knobSpecs(for: .lamp).firstIndex { $0.id == "intensity" })
            state.vals[LabScene.lamp.rawValue][index] = intensity
            let fill = try #require(knobSpecs(for: .lamp).firstIndex { $0.id == "fill" })
            state.vals[LabScene.lamp.rawValue][fill] = 0
            let rt = Runtime(state: state, viewport: viewport, pixelScale: 1) { _, _ in el().sizeFull() }
            let scene = RenderFrame(width: 128, height: 80, glyphs: atlas, instances: instances,
                                    marks: instances.map {
                                        $0.params.y == KIND_RECT ? LabMark.material(.flat) : LabMark.canvas
                                    })
            let (output, _) = try gpu.renderOffscreen(scene, compositor: app, runtime: rt, at: 0, dt: 0)
            #expect(compositor.lastError == nil)
            return output
        }
        let content = [material, ink, card, front]
        let lit = try draw(content, intensity: 4)
        let unlit = try draw(content, intensity: 0)
        let withoutInk = try draw([material, card, front], intensity: 0)
        // The lamp changes the material. A later card covers the first glyph,
        // and the next glyph remains visible on top of the same card.
        #expect(lit.pixel(x: 16, y: 16).x > unlit.pixel(x: 16, y: 16).x)
        #expect(unlit.pixel(x: 26, y: 36).x > withoutInk.pixel(x: 26, y: 36).x)
        let covered = unlit.pixel(x: 54, y: 36)
        #expect(covered.z > covered.x)
        #expect(covered == withoutInk.pixel(x: 54, y: 36))
        #expect(unlit.pixel(x: 82, y: 36).x > covered.x)

        // A translucent card reveals the glyph beneath it. The glyph itself
        // blocks the lower material, even when that material changes color.
        let halfCard = applyOpacity(card, 0.5)
        let half = try draw([material, ink, halfCard], intensity: 0)
        var red = material
        red.fill = [1, 0, 0, 1]
        let overRed = try draw([red, ink, halfCard], intensity: 0)
        let mixed = half.pixel(x: 54, y: 36)
        #expect(mixed.x > covered.x)
        #expect(mixed.x < unlit.pixel(x: 26, y: 36).x)
        #expect(mixed == overRed.pixel(x: 54, y: 36))
        let glyphOnly = try draw([ink], intensity: 0)
        #expect(glyphOnly.pixel(x: 26, y: 36).x > glyphOnly.pixel(x: 8, y: 36).x)
    }

    @Test func labStageCarriesItsPaintIntoLightingMasksAndBackdrop() throws {
        let gpu = try OffscreenGPURenderer()
        let compositor = LabGfx()
        defer { compositor.releaseGpu() }
        let app = AnyCompositor(compositor)
        for scene in [LabScene.lamp, .glow, .lens] {
            var state = LabState()
            state.scene = scene
            state.lens = Vec2(580, 300)
            let rt = Runtime(state: state, viewport: Vec2(288, 144), pixelScale: 1) { model, _ in
                el().sizeFull().key("stage").mark(LabMark.stage).bg(stageBackdrop(for: model.scene))
                    .child(stageCanvas(model, scene: model.scene).absolute(x: -460, y: -232))
            }
            let paint = rt.renderFrame(at: 0)
            #expect(paint.marks.contains(LabMark.stage))
            #expect(paint.marks.contains(LabMark.canvas))
            if scene == .lamp { #expect(paint.marks.contains(LabMark.material(.card))) }
            if scene == .glow { #expect(paint.marks.contains(LabMark.mask)) }
            let (pixels, _) = try gpu.renderOffscreen(paint, compositor: app, runtime: rt, at: 0, dt: 0)
            #expect(compositor.lastError == nil)
            #expect(compositor.hasResources)
            let row = stride(from: 0, to: 288, by: 4).map { pixels.pixel(x: $0, y: 72).x }
            #expect(Int(row.max() ?? 0) - Int(row.min() ?? 0) > 3)
        }
    }

    #if !canImport(Metal)
    @Test func glPatternDrawsAtTheAuthoredSlotAndMoves() throws {
        let gpu = try OffscreenGPURenderer()
        let rt = Runtime(state: GpuComputeState(), viewport: Vec2(400, 300),
                         pixelScale: 1, systemDark: true, view: gpuComputeView)
        let pattern = PatternCompositor(preferAsyncBuild: false)
        let app = AnyCompositor(pattern)
        defer { pattern.releaseGpu() }
        let scene = rt.renderFrame(at: 0)
        let rect = try #require(rt.presented("pattern")?.rect)
        let x = Int(rect[0] + rect[2] / 2), y = Int(rect[1] + rect[3] / 2)
        let (first, _) = try gpu.renderOffscreen(scene, compositor: app, runtime: rt, at: 0, dt: 0)
        let (next, _) = try gpu.renderOffscreen(scene, compositor: app, runtime: rt, at: 0.5, dt: 0.5)
        #expect(pattern.hasEngine)
        #expect(pattern.paintCount == 2)
        if pattern.dispatchCount > 0 {
            #expect(pattern.dispatchCount == 2)
            #expect(pattern.lastObservedCounts == GpuComputeGfx.expectedWorkgroups())
        }
        #expect(first.pixel(x: 0, y: 0) == next.pixel(x: 0, y: 0))
        #expect(first.pixel(x: x, y: y) != first.pixel(x: 0, y: 0))
        #expect(first.pixel(x: x, y: y) != next.pixel(x: x, y: y))
        // The slot downsamples 2× texels with bilinear filtering. Check the
        // center against the same procedural color at both dispatch times.
        for (frame, t) in [(first, Float(0)), (next, Float(0.5))] {
            let color = frame.pixel(x: x, y: y)
            let expected = GpuComputeGfx.samplePatternColor(x: 320, y: 200, time: t)
            for channel in 0..<3 {
                #expect(abs(Float(color[channel]) - 255 * expected[channel]) <= 12)
            }
        }
    }

    @Test func glEffectImagesContainShaderOutputAtTheirRequestedScale() {
        let layer = Fx.glow(GlowParams()).on(.rounded(x: 18, y: 12, w: 28, h: 20, radius: 4))
        let (cursed, reel) = FxGLRenderer.withAtlasBatch {
            (CursedGfx.renderLayers(width: 64, height: 48, layers: [layer]),
             ShowreelGfx.renderAtlas(width: 64, height: 48, scale: 2, layers: [layer]))
        }
        #expect(cursed.width == 64 && cursed.height == 48)
        #expect(reel.width == 128 && reel.height == 96)
        for atlas in [cursed, reel] {
            let alpha = stride(from: 3, to: atlas.texels.count, by: 4).map { atlas.texels[$0] }
            #expect((alpha.max() ?? 0) > 0)
            #expect(alpha.min() != alpha.max())
        }
    }
    #endif
}
#endif

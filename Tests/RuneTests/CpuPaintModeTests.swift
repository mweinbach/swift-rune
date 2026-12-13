import RuneRef
import Testing
@testable import Rune

@Suite("CPU bitmap admission and continuity")
struct CpuPaintModeTests {
    private let glyph = RenderInstance(rect: [0, 0, 5, 2], fill: [1, 0, 0, 1],
                                       params: [0, KIND_GLYPH, 0, 1], clip: NO_CLIP)

    @Test func missingBitmapIsNeverAFreeDegradation() {
        for linear in [false, true] {
            for index: Float in [-1, -0.25, 0, 1, .nan, .infinity, .greatestFiniteMagnitude] {
                var sample = glyph
                sample.params.z = index
                let blur = RenderInstance.beginLayer(bounds: [0, 0, 5, 2], clip: NO_CLIP,
                                                       spec: LayerSpec(blur: 0.25))
                let scene = CpuBootScene(instances: [blur, sample, .endLayer()], glyphPages: [[]],
                                         glyphPageWidth: 5, glyphPageHeight: 2, size: (5, 2), srgbBlend: !linear)
                #expect(scene.hardNeedsGpuCause()?.reason == .outlineGlyph)
                #expect(scene.hardNeedsGpuCause()?.instance == 1)
                #expect(scene.degraded().blockingNeedsGpuCause()?.reason == .outlineGlyph)
                #expect(scene.degraded().blockingNeedsGpuCause()?.instance == 1)
            }
        }
    }

    @Test func aStableFrameChecksPageRemovalAndKeepsItsPreviousTarget() throws {
        let painter = CpuPainter(threads: 1)
        var output = CpuBootTarget(width: 5, height: 2)
        let data = [UInt8](repeating: 255, count: 10)
        var scene = CpuBootScene(instances: [glyph], glyphPages: [data], glyphPageWidth: 5, glyphPageHeight: 2,
                                 size: (5, 2), clear: .zero, srgbBlend: false)
        #expect(scene.needsGpu() == nil)
        _ = try painter.paint(scene, into: &output)
        let prior = output.toRGBA8Tight()
        #expect(Array(prior.prefix(4)) == [255, 0, 0, 255])
        for missing: [[UInt8]] in [[], [[]], [Array(data.dropLast())]] {
            scene.glyphPages = missing
            #expect(throws: NeedsGpu.outlineGlyph) { _ = try painter.paint(scene, into: &output) }
            #expect(output.toRGBA8Tight() == prior)
        }
        scene.glyphPages = [data]
        scene.glyphPageWidth = .max
        #expect(throws: NeedsGpu.outlineGlyph) { _ = try painter.paint(scene.degraded(), into: &output) }
        scene.glyphPageWidth = 5
        let replay = try painter.paint(scene, into: &output)
        #expect(replay.rects.isEmpty)
        #expect(output.toRGBA8Tight() == prior)
    }

    @Test func opacityPreservesPremultipliedBytesAndMixedGlyphTail() throws {
        var sample = glyph
        sample.fill = [0.7, 0.3, 0.1, 0.75]
        let page: [UInt8] = [0, 1, 63, 127, 255, 255, 192, 129, 72, 0]
        let scene = CpuBootScene(instances: [sample], glyphPages: [page], glyphPageWidth: 5, glyphPageHeight: 2,
                                 size: (5, 2), clear: .zero)
        var target = CpuBootTarget(width: 5, height: 2)
        _ = try CpuBoot.paint(scene, into: &target, threads: 1)
        let bytes = target.toRGBA8Tight()
        for i in page.indices {
            let alpha = CpuBootBlend.quantize(Float(page[i]) * 0.75)
            #expect(bytes[i * 4 + 3] == alpha)
            for c in 0..<3 { #expect(bytes[i * 4 + c] <= alpha) }
        }
    }
}

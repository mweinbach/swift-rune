import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Primitive coverage and opacity folding")
struct PaintCoverageTests {
    private typealias V = SIMD4<Float>
    private typealias Box = SIMD4<Int32>

    // Reconstruct all four vertices independently of the CPU's conservative binning bounds.
    private func exactPixels(_ item: RenderInstance) -> Box {
        let kind = item.params.y, softness = item.params.z, r = item.rect, uv = item.uv
        if kind > 11.5 || kind == 9 { return .zero }
        var grow = 1 + softness * 2
        if kind == 1 { grow = softness * 3 + 1 }
        if kind == 2 { grow = 0 }
        if kind == 3 || (kind >= 5 && kind <= 8) { grow = 1 }
        var left = r.x - grow, top = r.y - grow
        var right = left + r.z + 2 * grow, bottom = top + r.w + 2 * grow
        if kind < 1.5 && uv.z < 0 {
            left = max(left, r.x + uv.x)
            top = max(top, r.y + uv.y)
            right = max(left, min(right, r.x - uv.z))
            bottom = max(top, min(bottom, r.y + uv.w))
        }
        let angle: Float = kind == 2 ? item.params.x : kind == 8 ? item.border.y : 0
        let px = kind == 2 ? r.x + r.z * 0.5 : item.border.z
        let py = kind == 2 ? r.y + r.w * 0.5 : item.border.w
        let sine = sin(angle), cosine = cos(angle)
        var x0 = Float.infinity, y0 = x0, x1 = -x0, y1 = -x0
        for x in [left, right] {
            for y in [top, bottom] {
                let sx = angle == 0 ? x : px + cosine * (x - px) - sine * (y - py)
                let sy = angle == 0 ? y : py + sine * (x - px) + cosine * (y - py)
                x0 = min(x0, sx)
                x1 = max(x1, sx)
                y0 = min(y0, sy)
                y1 = max(y1, sy)
            }
        }
        let clip = item.clip
        x0 = max(0, ceil(x0 - 0.5), floor(clip.x))
        y0 = max(0, ceil(y0 - 0.5), floor(clip.y))
        x1 = min(256, ceil(x1 - 0.5), ceil(clip.z))
        y1 = min(256, ceil(y1 - 0.5), ceil(clip.w))
        guard x1 > x0 && y1 > y0 else { return .zero }
        return Box(Int32(x0), Int32(y0), Int32(x1), Int32(y1))
    }

    private func contains(_ outer: Box, _ inner: Box) -> Bool {
        if inner.z <= inner.x || inner.w <= inner.y { return true }
        return outer.x <= inner.x && outer.y <= inner.y && outer.z >= inner.z && outer.w >= inner.w
    }

    private func drawnPixels(_ item: RenderInstance) throws -> Box {
        let scene = CpuBootScene(
            instances: [item], glyphPages: [[UInt8](repeating: 255, count: 256)],
            glyphPageWidth: 16, glyphPageHeight: 16,
            images: [CpuBootImage(width: 16, data: [UInt8](repeating: 255, count: 1024))],
            size: (256, 256), clear: .zero
        )
        var target = CpuBootTarget(width: 256, height: 256)
        _ = try CpuBoot.paint(scene, into: &target, threads: 1)
        var box = Box(256, 256, 0, 0)
        for offset in stride(from: 0, to: target.pixels.count, by: 4) {
            if target.pixels[offset] | target.pixels[offset + 1] | target.pixels[offset + 2] | target.pixels[offset + 3] == 0 {
                continue
            }
            let x = Int32(offset / 4 % 256), y = Int32(offset / 1024)
            box = Box(min(box.x, x), min(box.y, y), max(box.z, x + 1), max(box.w, y + 1))
        }
        return box.z > box.x ? box : .zero
    }

    @Test func boundsContainShaderAndRasterCoverage() throws {
        func item(_ kind: RenderPrimitiveKind, _ rect: V, p: Float = 0, softness: Float = 0,
                  radii: V = .zero, uv: V = .zero, clip: V = NO_CLIP) -> RenderInstance {
            RenderInstance(rect: rect, radii: radii, fill: [1, 0.4, 0.2, 1], border: [0.2, 0.8, 1, 1],
                           params: V(p, kind.floatValue, softness, 1), uv: uv, clip: clip)
        }
        let panel = V(40, 40, 80, 60)
        let glyphUV = V(0, 0, 16, 16)
        var cases: [RenderInstance] = [
            item(.rect, [30.3, 40.7, 50, 30]),
            item(.rect, [40, 40, 60, 40], p: 3, softness: 2, radii: V(repeating: 8)),
            item(.rect, [30, 40, 80, 50], clip: [45.2, 48.6, 82.4, 70.1]),
            item(.rect, [50, 60, 100, 80], p: 2, uv: [-1, -1, -101, 6]),
            item(.shadow, [60, 60, 80, 50], softness: 6, radii: V(repeating: 8)),
            item(.shadow, [60, 60, 80, 50], softness: 5, uv: [10, 10, 40, 20]),
            item(.shadow, [40, 50, 100, 80], softness: 6, uv: [90, -19, -119, 99]),
            item(.glyph, [70, 70, 16, 16]),
            item(.glyph, [70.2, 70.8, 32, 12], uv: glyphUV),
            item(.inset, [50, 50, 60, 40], p: 3),
            item(.inset, [50, 50, 60, 40], p: 2, softness: 4, uv: [2, 2, 0, 0]),
            item(.gradient, [30, 30, 50, 50], softness: 1.5, uv: [0.1, 0.2, 0.9, 1]),
            item(.segment, [36, 36, 78, 53], p: 3, softness: 1, radii: [40, 40, 110, 85]),
            item(.triangle, [50, 40, 70, 70], p: 7, radii: [50, 40, 120, 60], uv: [70, 110, 0, 0]),
            item(.image, [80, 80, 24, 24], uv: glyphUV),
            item(.dashed, panel, p: 3, softness: 0.5, uv: [6, 4, 0, 0]),
            item(.radial, panel, softness: 1, uv: [40, 30, 40, 30]),
            item(.radial, panel, softness: 1, uv: [0.01, 0.005, 0, 0]),
            item(.radial, panel, softness: 1, uv: [40, 30, -1, 0.5]),
            .beginLayer(bounds: [40, 50, 80, 60], clip: NO_CLIP),
            .beginLayer(bounds: [60, 60, 80, 40], clip: NO_CLIP).turned(angle: 0.6, pivot: [100, 80]),
            .endLayer(),
            item(.effect, [60, 60, 40, 30]),
            item(.effect, [60, 60, 40, 30], softness: 16),
            item(.backdropBlur, [50, 50, 70, 50], p: 12)
        ]
        for angle: Float in [0.05, 0.26, Float(Double.pi / 4), Float(Double.pi / 2)] {
            cases.append(item(.glyph, [80, 80, 40, 12], p: angle, uv: glyphUV))
        }
        cases.append(item(.glyph, [80, 80, 12, 40], p: 1.1, uv: glyphUV))
        cases.append(item(.glyph, [80, 80, 40, 12], p: 0.4, uv: glyphUV, clip: [85, 75, 115, 98]))

        for i in cases {
            let exact = exactPixels(i), pixels = i.pixelBounds(width: 256, height: 256)
            #expect(contains(pixels, exact), "kind \(i.params.y)")
            #expect(CpuBootBin.pixelBounds(i, width: 256, height: 256) == pixels)
            if i.params.y == KIND_LAYER || i.params.y == KIND_LAYER_END { continue }
            let b = i.layerBounds()
            let layer = Box(Int32(floor(b.x)), Int32(floor(b.y)), Int32(ceil(b.z)), Int32(ceil(b.w)))
            if i.params.y == KIND_EFFECT || i.params.y == KIND_BACKDROP_BLUR {
                let bleed = Int32(i.params.z) + 1
                let expected = Box(Int32(i.rect.x) - bleed, Int32(i.rect.y) - bleed,
                                   Int32(i.rect.x + i.rect.z) + bleed, Int32(i.rect.y + i.rect.w) + bleed)
                #expect(layer == expected)
            } else {
                let painted = try drawnPixels(i)
                #expect(contains(pixels, painted))
                #expect(contains(layer, exact))
                #expect(contains(layer, painted))
                if i.params.y <= KIND_SHADOW && i.uv.z < 0 {
                    #expect(layer.z - layer.x < Int32(i.rect.z) || layer.w - layer.y < Int32(i.rect.w))
                }
            }
        }
    }

    @Test func fractionalAndNonfiniteKindsUseConservativeBounds() {
        var probes: [Float] = [
            -0.0, 0, .leastNormalMagnitude, .leastNonzeroMagnitude, -.leastNonzeroMagnitude,
            11.5, Float(11.5).nextUp, Float(11.5).nextDown, .infinity, -.infinity, .nan,
            .init(bitPattern: 0x7fc0_0001), .init(bitPattern: 0xffc0_0001), .init(bitPattern: 0x7f80_0001),
            .greatestFiniteMagnitude, -.greatestFiniteMagnitude
        ]
        for step in -16...144 { probes.append(Float(step) * 0.125) }
        for kind in RenderPrimitiveKind.allCases {
            let v = kind.floatValue
            probes.append(contentsOf: [v, v.nextDown, v.nextUp, -v])
        }
        for v in probes {
            let decoded = RenderPrimitiveKind.allCases.first { $0.floatValue == v }
            let i = RenderInstance(rect: [20, 30, 40, 25], params: [0, v, 2, 1], clip: NO_CLIP)
            #expect(i.primitiveKind == decoded)
            #expect((i.quadBounds() == nil) == (v == KIND_LAYER_END || v > 11.5))
            if decoded == nil { #expect(i.layerBounds() == V(19, 29, 61, 56)) }
        }
        for tag in [KIND_GLYPH, KIND_INSET, KIND_SEGMENT, KIND_TRIANGLE, KIND_IMAGE, KIND_LAYER] {
            let i = RenderInstance(rect: [10, 12, 20, 15], params: [0, tag, .nan, 1], clip: NO_CLIP)
            let box = i.quadBounds() ?? V(repeating: .nan)
            #expect((0..<4).allSatisfy { box[$0].isFinite })
        }
    }
}

extension PaintCoverageTests {
    @Test func specializedPipelineRunsCoverUnclassifiedTails() {
        let kinds: [RunKind] = [.rect, .rectLarge, .atlasGlyph, .outlineGlyph, .lcdGlyph, .triangle,
                                .unknown, .shadow, .other, .rect, .unknown]
        for lcd in [false, true] {
            for mask: UInt8 in [0xbf, 0x1f, 0xab, 1, 0] {
                let pinned = RenderPipelinePins(rawValue: mask)
                for span in [0..<0, 0..<1, 0..<9, 2..<7, 3..<6, 7..<13, 9..<13, 11..<11] {
                    let runs = pipelineRuns(kinds, span: span, pinned: pinned, lcdPass: lcd)
                    let expected = span.map {
                        (kinds.indices.contains($0) ? kinds[$0] : .unknown).pipeline(pinned: pinned, lcdPass: lcd)
                    }
                    #expect(runs.flatMap { Array($0.0) } == Array(span))
                    #expect(runs.flatMap { range, pipe in Array(repeating: pipe, count: range.count) } == expected)
                    #expect(zip(runs, runs.dropFirst()).allSatisfy { $0.1 != $1.1 })
                }
            }
        }
    }

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    private var opacityGrid: [RenderInstance] {
        let rounded = V(repeating: 6)
        return [
            .init(rect: [8, 8, 36, 32], radii: .init(repeating: 8), fill: [0.15, 0.35, 0.85, 1],
                  border: [0.9, 0.12, 0.1, 1], params: [4, KIND_RECT, 0, 1]),
            .init(rect: [52, 8, 36, 32], radii: rounded, fill: [0.12, 0.56, 0.24, 0.8],
                  border: [0.54, 0.06, 0.48, 0.6], params: [4, KIND_RECT, 0, 1]),
            .init(rect: [96, 8, 36, 32], radii: .init(repeating: 4), fill: [0.12, 0.24, 0.48, 0.6],
                  border: [0.54, 0.42, 0.06, 0.6], params: [5, KIND_RECT, 0, 0.6], uv: [3, 5, 4, 2]),
            .init(rect: [140, 8, 36, 32], radii: rounded, fill: [0.1, 0.2, 0.7, 1],
                  border: [0.95, 0.2, 0.1, 1], params: [4, KIND_GRADIENT, 0, 1], uv: [0.1, 0.85, 0.3, 1]),
            .init(rect: [8, 48, 36, 32], radii: rounded, fill: [0.8, 0.2, 0.1, 1],
                  params: [0, KIND_GRADIENT, 0, 1], uv: [0.1, 0.3, 0.9, 1]),
            .init(rect: [56, 52, 28, 24], radii: rounded, fill: [0, 0, 0, 0.6], params: [0, KIND_SHADOW, 4, 1]),
            .init(rect: [96, 48, 36, 32], radii: rounded, fill: [0.05, 0.05, 0.15, 0.7],
                  params: [2, KIND_INSET, 3, 1], uv: [1, 2, 0, 0]),
            .init(rect: [140, 48, 36, 32], radii: rounded, fill: [0.9, 0.7, 0.1, 1],
                  border: [0.2, 0.8, 0.9, 1], params: [3, KIND_DASHED, 0, 1], uv: [6, 4, 0, 0]),
            .init(rect: [8, 88, 36, 32], radii: rounded, fill: [0.9, 0.3, 0.2, 1],
                  border: [0.1, 0.4, 0.9, 0.8], params: [0, KIND_RADIAL, 0, 1], uv: [18, 16, 18, 16]),
            .init(rect: [52, 88, 36, 32], radii: [56, 92, 84, 114], fill: [0.95, 0.55, 0.15, 1],
                  params: [2.5, KIND_SEGMENT, 1, 1]),
            .init(rect: [96, 88, 36, 32], radii: [100, 116, 114, 92], fill: [0.55, 0.3, 0.9, 0.9],
                  params: [7, KIND_TRIANGLE, 0, 1], uv: [128, 116, 0, 0]),
            .init(rect: [140, 92, 16, 16], fill: [0.95, 0.95, 0.85, 1],
                  params: [0, KIND_GLYPH, 0, 1.45], uv: [0, 0, 16, 16]),
            .init(rect: [160, 92, 24, 24], radii: .init(repeating: 4), fill: [0, 0, 0, 0.9],
                  params: [0, KIND_IMAGE, 0, 1], uv: [0, 0, 4, 4])
        ]
    }

    @MainActor @Test func foldedOpacityMatchesCPUInEachChannel() throws {
        let clear = V(0.06, 0.08, 0.12, 1)
        let glyph = (0..<256).map { i in UInt8(truncatingIfNeeded: i % 16 * 15 + i / 16 * 9) }
        let image = (0..<16).flatMap { i -> [UInt8] in [220, UInt8(i * 15), 80, 255] }
        try withTestGLTarget { renderer, capture in
            for alpha: Float in [0.5, 0.25] {
                var commands: [RenderInstance] = []
                for item in opacityGrid {
                    var pair: [RenderInstance] = [
                        .beginLayer(bounds: item.rect, clip: NO_CLIP, spec: .init(opacity: alpha)), item
                    ]
                    var marks: [UInt32] = [], surfaces: [SurfaceDraw] = []
                    foldEndLayer(instances: &pair, surfaces: &surfaces, marks: &marks, start: 0, surfaceStart: 0)
                    try #require(pair.count == 1)
                    commands.append(pair[0])
                }
                let frame = RenderFrame(
                    width: 192, height: 128, srgbBlend: true, clearColor: clear,
                    glyphs: R8Atlas(width: 16, height: 16, texels: glyph),
                    images: RGBA8Atlas(width: 4, height: 4, texels: image), instances: commands
                )
                let gpu = try capture(192, 128) { try renderer.draw(frame) }
                let scene = CpuBootScene(
                    instances: commands, glyphPages: [glyph], glyphPageWidth: 16, glyphPageHeight: 16,
                    images: [.init(width: 4, data: image)], size: (192, 128), clear: clear, srgbBlend: true
                )
                var target = CpuBootTarget(width: 192, height: 128)
                _ = try CpuBoot.paint(scene, into: &target, threads: 1)
                let cpu = target.toRGBA8Tight()
                try #require(cpu.count == gpu.rgba.count)
                var worst = 0, at = 0
                for i in cpu.indices {
                    let difference = abs(Int(cpu[i]) - Int(gpu.rgba[i]))
                    if difference > worst { worst = difference; at = i }
                }
                #expect(worst <= 1, "opacity \(alpha) at (\(at / 4 % 192), \(at / 768)), channel \(at % 4) CPU \(cpu[at]) GL \(gpu.rgba[at])")
            }
        }
    }
    #endif
}

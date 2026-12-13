// crates/rune/src/render/cpu_boot/shade_tests.rs
import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("CPU startup shader coverage", .serialized)
struct CpuBootShaderParityTests {
    private typealias V = SIMD4<Float>
    private typealias P = SIMD2<Float>
    private typealias Shade = CpuBootShade

    private func shadow(_ rect: V, _ radii: V, sigma: Float, inset: Bool = false) -> RenderInstance {
        RenderInstance(rect: rect, radii: radii, fill: V(repeating: 1),
                       params: V(inset ? 2 : 0, inset ? KIND_INSET : KIND_SHADOW, sigma, 1),
                       uv: V(0, inset ? 2 : 0, 0, 0), clip: NO_CLIP)
    }

    @Test func clipAlphaRejectsEmptyAndInvertedFractionalClips() {
        func clip(_ rect: V, soft: Bool, rounded: Bool) -> Shade.Clip {
            var item = RenderInstance(rect: V(0, 0, 64, 64), fill: V(1, 0, 0, 1), clip: rect)
            if soft { item.fade = packFade(width: V(repeating: 4), origin: rect, clip: rect) }
            if rounded { item.roundClipCorners(V(repeating: 6)) }
            return Shade.Clip.of(item)
        }
        for rect in [V(10.4, 20.4, 10.4, 20.4), V(10.4, 20.6, 10.4, 50), V(10.6, 20.4, 10.4, 50)] {
            for (soft, rounded) in [(false, false), (true, false), (false, true)] {
                let c = clip(rect, soft: soft, rounded: rounded)
                for p in [P(10.4, 20.4), P(10.5, 20.5), P(10.5, 30.5)] {
                    #expect(c.alpha(p) == 0)
                }
            }
        }
        let subpixel = clip(V(10.4, 20.4, 10.6, 20.6), soft: false, rounded: false)
        #expect(subpixel.alpha(P(10.5, 20.5)) > 0)
    }

    @Test func outerAndInsetShadowsMirrorIndependentCornerRadii() {
        let rect = V(20, 20, 80, 32)
        let smallLeft = V(4, 12, 12, 12), smallRight = V(12, 4, 12, 12)
        for inset in [false, true] {
            let left = shadow(rect, smallLeft, sigma: 2.5, inset: inset)
            let right = shadow(rect, smallRight, sigma: 2.5, inset: inset)
            let kind = UInt32(inset ? KIND_INSET : KIND_SHADOW)
            let xs: [Float] = inset ? [-36, -32, -20, 0, 20, 32, 36] : [-43, -39, -35, -20, 0, 20, 35, 39, 43]
            let ys: [Float] = inset ? [-14, -10, 0, 10, 14] : [-18, -15, -12, 0, 12, 15, 18]
            for dy in ys {
                for dx in xs {
                    let l = Shade.boxes(left, kind: kind, p: P(60 + dx, 36 + dy)).w
                    let r = Shade.boxes(right, kind: kind, p: P(60 - dx, 36 + dy)).w
                    #expect(abs(l - r) <= 1e-5)
                }
            }
            if !inset {
                let narrow = Shade.boxes(left, kind: kind, p: P(22, 22)).w
                let wide = Shade.boxes(left, kind: kind, p: P(98, 22)).w
                #expect(narrow > wide + 0.2)
            }
        }
    }

    private func gaussian(_ point: P, half: P, radii: V, sigma: Float) -> Float {
        let step = 4
        let reach = Int(ceilf(4 * sigma)) * step
        let k = 1 / (2 * sigma * sigma)
        var inside: Double = 0, total: Double = 0
        for y in -reach...reach {
            let dy = Float(y) / Float(step)
            let wy = exp(-Double(dy * dy * k))
            for x in -reach...reach {
                let dx = Float(x) / Float(step)
                let w = wy * exp(-Double(dx * dx * k))
                total += w
                if Shade.sdRounded(point - P(dx, dy), half: half, radii: radii) <= 0 { inside += w }
            }
        }
        return Float(inside / total)
    }

    @Test func mixedCornerShadowMatchesTwoDimensionalGaussian() {
        let half = P(40, 16), center = P(60, 36), diagonal = sqrtf(0.5)
        for radii in [V(repeating: 12), V(4, 12, 12, 12), V(0, 12, 4, 8)] {
            let item = shadow(V(20, 20, 80, 32), radii, sigma: 2)
            for (index, signs) in [P(-1, -1), P(1, -1), P(1, 1), P(-1, 1)].enumerated() {
                for outside: Float in [1, 2, 4] {
                    let d = radii[index] * (1 - diagonal) - outside * diagonal
                    let p = signs * (half - d)
                    let expected = gaussian(p, half: half, radii: radii, sigma: 2)
                    let coverage = Shade.boxes(item, kind: UInt32(KIND_SHADOW), p: center + p).w
                    #expect(abs(coverage - expected) <= 0.02)
                }
            }
        }
    }

    @Test func shadowRowsAreBitIdenticalToScalarShadingIncludingCutouts() throws {
        let r = V(24, 24, 96, 48)
        var hole = shadow(r, V(10, 10, 10, 6), sigma: 3)
        hole.uv = V(8, 8, 80, 32)
        let items = [
            shadow(r, V(repeating: 12), sigma: 3), shadow(r, V(4, 12, 12, 12), sigma: 2.5),
            shadow(r, V(0, 14, 6, 10), sigma: 1.5), shadow(r, V(0, 14, 6, 10), sigma: 2.31), hole
        ]
        for item in items {
            for y in 12..<84 {
                let py = Float(y) + 0.5
                let row = Shade.shadowRow(item, y: UInt32(y), py: py)
                for x in 12..<132 {
                    let px = Float(x) + 0.5, dx = px - 72
                    let cov = row.inside(dx) ? Shade.shadowInside : row.sum(dx)
                    let batched = Shade.shadowCov(item, row: row, px: px, cov: cov)
                    let scalar = Shade.boxes(item, kind: UInt32(KIND_SHADOW), p: P(px, py))
                    for c in 0..<4 where batched[c].bitPattern != scalar[c].bitPattern {
                        try #require(batched[c].bitPattern == scalar[c].bitPattern,
                                     "Shadow mismatch at \(px), \(py) for \(item.radii)")
                    }
                    if item.uv.z <= 0, let (reach, flat) = row.flat(), abs(dx) <= reach,
                       cov.bitPattern != flat.bitPattern {
                        try #require(cov.bitPattern == flat.bitPattern)
                    }
                }
            }
        }
    }
}

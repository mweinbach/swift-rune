import Foundation
import Testing
@testable import Rune

@Suite("Rounded clip geometry and coverage")
struct RoundedClipGeometryTests {
    private typealias Edges = SIMD4<Float>
    private typealias Mask = RoundedClipMask

    private func uniform(_ value: Float) -> Edges { Edges(repeating: value) }

    /// Independent signed distance coverage at the pixel center, including
    /// the shader's polynomial approximation for continuous corners.
    private func alpha(_ px: Float, _ py: Float, _ edges: Edges, _ radii: Edges? = nil) -> Float {
        func sat(_ x: Float) -> Float { min(1, max(0, x)) }
        let a = sat(px - edges.x + 0.5) * sat(edges.z - px + 0.5)
              * sat(py - edges.y + 0.5) * sat(edges.w - py + 0.5)
        guard a > 0, let radii, radii != .zero else { return a }
        let half = SIMD2((edges.z - edges.x) / 2, (edges.w - edges.y) / 2)
        let x = px - edges.x - half.x, y = py - edges.y - half.y
        let radius = x > 0 ? (y > 0 ? radii.z : radii.y) : (y > 0 ? radii.w : radii.x)
        let r = min(abs(radius), min(half.x, half.y))
        let dx = abs(x) - half.x, dy = abs(y) - half.y
        let sd: Float
        if radius < 0 {
            let e = CONTINUOUS_K * r
            let vx = e + dx, vy = e + dy
            if vx <= 0 || vy <= 0 {
                sd = max(dx, dy)
            } else {
                let u = atan2f(vy, vx) * (4 / 3.14159265) - 1
                let q = u * u
                sd = hypotf(vx, vy) - e * (1.14602295 + q * (-0.37573161 + q * (0.30796609 - 0.07724354 * q)))
            }
        } else {
            let qx = dx + r, qy = dy + r
            sd = min(0, max(qx, qy)) + hypotf(max(0, qx), max(0, qy)) - r
        }
        return a * sat(0.5 - sd)
    }

    private func checkPixels(_ side: Int, _ before: (Float, Float) -> Float, _ after: (Float, Float) -> Float,
                             sourceLocation: SourceLocation = #_sourceLocation) {
        for y in 0..<side {
            for x in 0..<side {
                let px = Float(x) + 0.5, py = Float(y) + 0.5
                let a = before(px, py), b = after(px, py)
                if abs(a - b) > 1e-5 || !a.isFinite || !b.isFinite {
                    Issue.record("Pixel (\(x), \(y)) changed from \(a) to \(b)", sourceLocation: sourceLocation)
                    return
                }
            }
        }
    }

    @Test func trimRetainsOnlyTheCornersThatSurviveAnIntegerCut() {
        let pane: Edges = [0, 0, 200, 200]
        let r = uniform(16), continuous = uniform(-16)
        let cases: [(Edges, Edges, Edges)] = [
            ([0, 48, 200, 200], r, [0, 0, 16, 16]), ([0, 0, 200, 150], r, [16, 16, 0, 0]),
            ([0, 0, 80, 200], r, [16, 0, 0, 16]), ([80, 48, 200, 200], r, [0, 0, 16, 0]),
            ([0, 48, 200, 200], continuous, [0, 0, -16, -16]),
        ]
        for (cut, radii, result) in cases {
            var clip = cut
            var mask: Mask? = (pane, radii)
            let removed = RoundedClipGeometry.trim(&mask, clip: &clip, narrow: true)
            #expect(!removed && mask?.rect == cut && mask?.radii == result)
            #expect(clip == cut)
        }
        let stripped: [(Edges, Edges, Edges)] = [
            (pane, r, [6, 6, 194, 194]), (pane, continuous, [9, 9, 191, 191]),
            ([0, 0, 100, 100], [12, 0, 12, 0], [12, 0, 100, 88]),
            (pane, r, [8.5, 8.5, 191.5, 191.5]),
        ]
        for (rect, radii, cut) in stripped {
            var clip = cut
            var mask: Mask? = (rect, radii)
            let removed = RoundedClipGeometry.trim(&mask, clip: &clip, narrow: true)
            #expect(removed && mask == nil && clip == cut)
        }
        let retained: [(Edges, Edges, Edges)] = [
            (pane, r, [5, 5, 195, 195]), (pane, r, [0, 48.5, 200, 200]),
            (pane, uniform(12.3), [0, 48, 200, 200]),
            ([0, 0, 800, 800], uniform(300), [0, 320, 800, 800]),
            ([0, 0, 56, 32], continuous, [25, 0, 56, 32]), (pane, r, [0, 6, 200, 200]),
        ]
        for (rect, radii, cut) in retained {
            var clip = cut
            var mask: Mask? = (rect, radii)
            let removed = RoundedClipGeometry.trim(&mask, clip: &clip, narrow: true)
            #expect(!removed && mask?.rect == rect && mask?.radii == radii)
        }
    }

    @Test func trimmedCoverageMatchesTheTwoOriginalMasks() {
        let cases: [(Edges, Edges, Edges)] = [
            ([0, 0, 48, 48], uniform(12), [0, 16, 48, 48]),
            ([0, 0, 48, 64], uniform(-10), [0, 20, 48, 64]),
            ([0, 0, 48, 48], uniform(16), [6, 6, 42, 42]),
            ([0, 0, 48, 48], [12, 0, 12, 0], [12, 0, 48, 36]),
            ([8, 8, 56, 40], uniform(16), [24, 0, 64, 48]),
        ]
        for (rect, radii, cut) in cases {
            var clip = cut
            var mask: Mask? = (rect, radii)
            RoundedClipGeometry.trim(&mask, clip: &clip, narrow: true)
            #expect(mask?.rect != rect || mask?.radii != radii)
            checkPixels(64, { alpha($0, $1, cut) * alpha($0, $1, rect, radii) },
                        { alpha($0, $1, mask?.rect ?? clip, mask?.radii) })
        }
    }

    @Test func nestedArcContainmentRequiresMatchingCentersOrFullAntialiasingClearance() {
        let pane: Edges = [0, 0, 200, 200]
        let outer: Mask = (pane, uniform(16))
        let contained: [(Mask, Mask)] = [
            (outer, outer), (outer, ([12, 60, 188, 100], uniform(8))), (outer, ([4, 4, 196, 196], uniform(12))),
            ((pane, uniform(12)), ([4, 4, 196, 40], uniform(18))),
            (outer, ([0, 0, 200, 48], [16, 16, 8, 8])),
            ((pane, uniform(-16)), ([10, 10, 190, 190], uniform(8))),
            (([0.25, 0.25, 200.25, 200.25], uniform(16)), ([10.5, 40.5, 189.5, 120.5], uniform(8))),
        ]
        for (a, b) in contained { #expect(RoundedClipGeometry.contains(a, b)) }
        let crossing: [(Mask, Mask)] = [
            (outer, ([4, 4, 196, 196], uniform(2))), (outer, ([0, 4, 200, 196], uniform(16))),
            (([24, 20, 104, 76], [-16, -16, 0, 0]), ([24, 20, 104, 76], [0, 0, -16, -16])),
            (([8, 8, 56, 40], uniform(16)), ([22, 0, 62, 48], uniform(10))),
            (([0.25, 0, 200, 200], uniform(16)), ([0.5, 40, 180, 120], uniform(8))),
            (outer, ([.nan, 10, 100, 100], uniform(8))),
        ]
        for (a, b) in crossing { #expect(!RoundedClipGeometry.contains(a, b)) }
        let base: Edges = [0, 0, 48, 48]
        let pairs: [(Mask, Mask)] = [
            ((base, uniform(16)), ([4, 4, 44, 44], uniform(12))),
            ((base, uniform(12)), ([4, 4, 44, 36], uniform(16))),
            ((base, uniform(-12)), ([8, 8, 40, 40], uniform(6))),
            ((base, [12, 0, 16, 4]), ([4, 4, 44, 40], [8, 2, 12, 4])),
        ]
        for (a, b) in pairs {
            #expect(RoundedClipGeometry.contains(a, b))
            checkPixels(48, { alpha($0, $1, a.rect, a.radii) * alpha($0, $1, b.rect, b.radii) },
                        { alpha($0, $1, b.rect, b.radii) })
        }
    }
}

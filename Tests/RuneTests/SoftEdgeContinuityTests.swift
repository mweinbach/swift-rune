// crates/rune/src/runtime/paint/{soft_edges_tests,soft_edges_layer_tests}.rs
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Continuous nested soft edges")
struct SoftEdgeContinuityTests {
    private typealias Edges = SIMD4<Float>
    private let clip = SIMD4<Float>(20, 20, 200, 200)

    @Test func crossingRampsStayContinuousOnAllFourEdges() {
        let sweep: [Float] = [-2, -0.5, 0, 0.49, 0.50, 0.51, 2, 20, 86.5, 87, 87.5, 105]
        for edge in 0..<4 {
            for inward: Float in [9, 18, 40] {
                var samples: [Float] = []
                for delta in sweep {
                    var rect = clip
                    rect[edge] += edge < 2 ? -delta : delta
                    var width = Edges(repeating: 18), origin = clip
                    inheritFade(width: &width, origin: &origin, clip: clip, rect: rect, own: Edges(repeating: 105))
                    let ramp = unpackFade(packFade(width: width, origin: origin, clip: clip))
                    let t = min(1, ramp.offset[edge] + inward / ramp.width[edge])
                    let alpha = t * t * (3 - 2 * t)
                    #expect(alpha + 1e-4 >= (samples.last ?? -1))
                    samples.append(alpha)
                }
                #expect(samples[5] - samples[3] < 0.005)
                #expect(samples[10] - samples[8] < 0.03)
            }
        }
    }

    @Test func explicitStopsAndLinearRetainTheirTags() {
        var width = Edges(STOP_FADE_BIAS + 18, -18, STOP_FADE_BIAS + 18, 18), origin = clip
        let own = Edges(STOP_FADE_BIAS + 50, -50, STOP_FADE_BIAS + 50, 50)
        inheritFade(width: &width, origin: &origin, clip: clip, rect: Edges(15, 15, 205, 205), own: own)
        #expect(width == Edges(STOP_FADE_BIAS + 45, -45, STOP_FADE_BIAS + 45, 45))
        #expect(origin == clip)
        let mixed = Edges(-30, 30, -30, STOP_FADE_BIAS + 30)
        #expect(mixedFadeOverlapMask(width: width, origin: origin, clip: clip, rect: clip, own: mixed) == 15)
        #expect(mixedFadeOverlapMask(width: width, origin: origin, clip: clip, rect: clip, own: mixed, scroll: true) == 0)
        let inset = Edges(18, 20, 200.5, 201)
        #expect(mixedFadeOverlapMask(width: width, origin: inset, clip: clip, rect: clip, own: mixed, scroll: true) == 9)
        #expect(mixedFadeOverlapMask(width: width, origin: origin, clip: clip, rect: clip,
                                     own: Edges(.nan, 0, -.infinity, .infinity)) == 0)
    }

    @Test func mixedCurveSplitsOnlyTheConflictingEdge() {
        for linear in [true, false] {
            for distance: Float in [0, 5, 10, 19.99, 20, 20.01, 21] {
                let rt = Runtime(state: (), viewport: Vec2(200, 200), pixelScale: 1) { _, _ in
                    let inner: El<Void> = el().absolute(x: 0, y: 0).offset(distance, 0)
                        .size(140, 200).child(el().sizeFull().bg(.white))
                    let inset = linear ? inner.clipFade(left: 20, top: 20) : inner.clipFadeLinear(left: 20, top: 20)
                    let left: El<Void> = el().size(200, 200)
                    let outerLeft = linear ? left.clipFadeXLinear(20, 0) : left.clipFadeXEdges(20, 0)
                    let outer: El<Void> = el().pixelSnap(false).size(200, 200).child(outerLeft.child(inset))
                    return linear ? outer.clipFade(top: 20) : outer.clipFadeLinear(top: 20)
                }
                let frame = rt.renderFrame(at: 0)
                let isolated = frame.instances.contains { instance in
                    guard instance.params.y == KIND_LAYER else { return false }
                    return unpackFade(instance.fade).width == Edges(linear ? -20 : 20, 0, 0, 0)
                }
                #expect(isolated == (distance < 20), "left \(distance), linear \(linear)")
            }
        }
    }
}

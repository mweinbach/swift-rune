import Foundation
import Testing
@testable import RuneRef

@Suite("Layer filter reference math")
struct LayerFilterTests {
    private let box = SIMD4<Float>(4, 4, 16, 16)

    @Test func maskPlacementAndCanonicalHash() {
        var mask = LayerMaskDraw(layerInstance: 99, boxRect: box, angle: -.zero, stops: [(0,0), (1,1)])
        // Values computed by rune_motion::Fx on the upstream records.
        #expect(mask.stateHash == 0x254a92d4f1689a36)
        #expect(mask.evalAlpha([12, 4]) == 1)
        #expect(mask.evalAlpha([12, 16]) == 0.25)
        #expect(mask.evalAlpha([12, 24]) == 0)
        #expect(mask.toUniforms().count == 10)
        #expect(mask.toUniforms()[2] == SIMD4(0,0,1,1))
        let hash = mask.stateHash
        mask.layerInstance = 1
        #expect(mask.stateHash == hash)
        mask.translate(dx: 20, dy: -3)
        #expect(mask.stateHash != hash)
        #expect(mask.evalAlpha([32, 13]) == 0.25)
    }

    @Test func maskStopSanitizingAndHardEdges() {
        let mask = LayerMaskDraw(layerInstance: 0, boxRect: box, angle: .pi/2,
                                 stops: [(-.infinity, .nan), (0.5,0), (0.5,1), (.infinity,1.5)])
        #expect(mask.evalAlpha([11.9, 12]) == 0)
        #expect(mask.evalAlpha([12, 12]) == 1)
        #expect(mask.evalAlpha([22, 12]) == 1)
        #expect(mask.stops.first == .zero)
        #expect(mask.stops.last == SIMD2(1,1))
        let long = LayerMaskDraw(layerInstance: 0, boxRect: box, angle: .nan,
                                 stops: Array(repeating: (0.3, 0.25), count: 20))
        #expect(long.stopCount == 16)
        #expect(long.angle == 0)
        #expect(long.evalAlpha([5, 7]) == 0.25)
        #expect(LayerMaskDraw(layerInstance: 0, boxRect: box, angle: 1, stops: []).evalAlpha(.zero) == 1)
    }

    private func blur(_ offset: SIMD2<Float>, _ linear: SIMD4<Float> = .zero, cap: Float = 8,
                      smooth: Bool = false) -> LayerMotionBlurDraw? {
        LayerMotionBlurDraw(layerInstance: 1, boxRect: [28,4,8,16], pivot: [32,12],
                            offset: offset, linear: linear, maxRadius: cap, smoothShutter: smooth)
    }

    @Test func shutterIntegratesVelocity() throws {
        var motion = try #require(blur([8,0]))
        #expect(motion.stateHash == 0xe363f6f5f453d3b8)
        #expect(motion.smearBounds == SIMD4(24,4,40,20))
        #expect(motion.tapCount(at: [32,12]) == 8)
        #expect(motion.evalBoxCoverage([26, 10]) == 0.25)
        #expect(motion.evalBoxCoverage([32, 10]) == 1)
        #expect(motion.evalBoxCoverage([40, 10]) == 0)
        let smooth = try #require(blur([8,0], smooth: true))
        #expect(smooth.stateHash != motion.stateHash)
        #expect(smooth.evalBoxCoverage([26, 10]) < 0.25)
        #expect(smooth.evalBoxCoverage([30, 10]) > 0.75)
        let hash = motion.stateHash
        motion.translate(dx: -2, dy: 4)
        #expect(motion.pivot == SIMD2(30,16))
        #expect(motion.stateHash != hash)
        #expect(motion.toUniforms() == [SIMD4(30,16,8,0), .zero, SIMD4(4,0,8,0)])
    }

    @Test func shutterRejectsTinyAndCapsLargeFields() throws {
        #expect(blur([0.2,0]) == nil)
        #expect(blur([.nan,.infinity]) == nil)
        #expect(blur([4,0], cap: .infinity) == nil)
        #expect(blur([4,0], cap: 0.24) == nil)
        let huge = try #require(blur([300,400], cap: 900))
        #expect(huge.maxRadius == 128)
        #expect(huge.tapCount(at: .zero) == 64)
        #expect(abs(huge.velocity(at: .zero).x - 76.8) < 1e-5)
        let spin = try #require(blur(.zero, [0,-1,1,0]))
        #expect(spin.velocity(at: [35,12]) == SIMD2(0,3))
        #expect(spin.velocity(at: [32,12]) == .zero)
        #expect(spin.tapCount(at: [32,12]) == 1)
        #expect(spin.tapCount(at: [32.25,12]) == 3)
        let result = LayerMotionBlurDraw.composeFields(
            parentPivot: [0,0], parentOffset: [4,5], parentLinear: [0,-1,1,0],
            childPivot: [3,2], childOffset: [1,1], childLinear: [1,0,0,1])
        #expect(result.offset == SIMD2(3,9))
        #expect(result.linear == SIMD4(1,-1,1,1))
    }

    @Test func backdropLayoutAndCanonicalHash() {
        let draw = BackdropFilterDraw(instance: 0, matrix: .identity)
        #expect(draw.stateHash == 0x05bf0306b3007300)
        #expect(draw.preservesAlpha)
        #expect(!BackdropFilterDraw(instance: 32, matrix: .opacity(0.5)).preservesAlpha)
        let m = ColorMatrix(Array(1...20).map(Float.init))
        let rows = BackdropFilterDraw(instance: 3, matrix: m).toUniforms()
        #expect(rows[1] == SIMD4(6,7,8,9))
        #expect(rows[4] == SIMD4(5,10,15,20))
    }

    @Test func progressiveScrollPartition() throws {
        let edge = ScrollFadeBlurEdge(stripWidthPx: 12, sigmaEdgePx: 4)
        let clip = SIMD4<Float>(10,20,110,80)
        var draw = try #require(LayerScrollFadeBlurDraw(layerInstance: 1, clipRect: clip,
                                                        edges: Array(repeating: edge, count: 4)))
        #expect(draw.evalSigma(edge: 0, at: [10,40]) == 4)
        #expect(draw.evalSigma(edge: 1, at: [50,26]) == 1)
        #expect(draw.evalSigma(edge: 2, at: [98,40]) == 0)
        #expect(draw.evalSigma(edge: 3, at: [50,77]) == 2.25)
        let layout = draw.stripLayout
        #expect(layout.interior == SIMD4(22,32,98,68))
        #expect(layout.activeCount == 4)
        let left = try #require(layout.strips[0])
        #expect(left.visRect == SIMD4(10,32,22,68))
        #expect(left.tmpRect == SIMD4(10,20,22,80))
        #expect(left.capRect == SIMD4(10,20,24,80))
        #expect(left.uniforms(clipRect: clip, crossAxis: true)[3] == SIMD4(0,0,0,1))
        let hash = draw.stateHash
        draw.exemptRanges = [.init(start: 2, end: 8, edgeMask: 3)]
        #expect(draw.stateHash != hash)
        draw.shiftInstances(from: 2, by: 4)
        #expect(draw.layerInstance == 1)
        #expect(draw.exemptRanges == [.init(start: 6, end: 12, edgeMask: 3)])
        draw.translate(dx: 10, dy: 5)
        #expect(draw.clipRect == SIMD4(20,25,120,85))
    }

    @Test func inactiveAndOverlappingStrips() throws {
        let empty = ScrollFadeBlurEdge()
        #expect(LayerScrollFadeBlurDraw(layerInstance: 0, clipRect: box, edges: [empty,empty,empty,empty]) == nil)
        let edge = ScrollFadeBlurEdge(stripWidthPx: 20, sigmaEdgePx: 80)
        let draw = try #require(LayerScrollFadeBlurDraw(layerInstance: 0, clipRect: [0,0,20,10],
                                                        edges: [edge,edge,edge,edge]))
        #expect(draw.edges[0].sigmaEdgePx == 64)
        #expect(draw.stripLayout.activeCount == 2)
        #expect(draw.stripLayout.interior == nil)
        #expect(draw.stripLayout.strips[1]?.visRect == SIMD4(0,0,20,5))
        #expect(draw.stripLayout.strips[3]?.visRect == SIMD4(0,5,20,10))
    }
}

import Foundation
import Testing
@testable import RuneRef

@Suite("Affine and projective layer sampling")
struct LayerTransformTests {
    private let clip = SIMD4<Float>(0, 0, 32, 20)
    private let rect = SIMD4<Float>(2, 3, 8, 6)

    private func check(_ begin: Primitive, at x: Int, _ y: Int, red: Bool) throws {
        let body = Primitive.roundedRect(rect: rect, fill: SIMD4(1, 0, 0, 1), clip: clip)
        let primitives = [begin, body, .layerEnd(clip: clip)]
        let scene = RefScene(width: 32, height: 20, srgbBlend: true, primitives: primitives)
        let result = try RuneRef.render(scene)
        let index = (y * scene.width + x) * 4
        let expected: [UInt8] = red ? [255, 0, 0, 255] : [0, 0, 0, 255]
        #expect(Array(result.rgba[index..<(index + 4)]) == expected)

        let oracle = OracleScene(width: 32, height: 20, clear: [0, 0, 0, 1],
                                 primitives: primitives.enumerated().map {
                                     OraclePrimitive.fromInstance($0.element, node: UInt32($0.offset + 1))
                                 }, atlas: OracleAtlas(width: 1, height: 1, data: [0]))
        try oracle.validate()
        let roundTrip = oracle.primitives[0].toInstance()
        #expect(roundTrip.layerTransform == begin.layerTransform)
        #expect(roundTrip.params.x == begin.params.x)
        var target = OracleFrame(width: 32, height: 20)
        target.render(oracle)
        #expect(Array(target.rgba[index..<(index + 4)]) == expected)
        if red { #expect(target.blame(oracle, x: UInt32(x), y: UInt32(y))?.node == 2) }
    }

    @Test func affineTranslationAndReflection() throws {
        let begin = Primitive.layerBegin(rect: rect, clip: clip).affine([-1, 0, 0, 1, 24, 0])
        try check(begin, at: 18, 5, red: true)
        try check(begin, at: 6, 5, red: false)
        let transform = try #require(begin.layerTransform)
        #expect(transform.bounds([2, 3, 10, 9]) == [14, 3, 22, 9])
        #expect(transform.inverse?.project(SIMD2(18, 4)) == SIMD2(6, 4))
    }

    @Test func perspectiveRoundTripUsesTheHomogeneousDivisor() throws {
        let begin = Primitive.layerBegin(rect: rect, clip: clip)
            .perspective([1, 0, 12, 0, 1, 3, 0.025, 0, 1])
        try check(begin, at: 15, 7, red: true)
        try check(begin, at: 6, 5, red: false)
        let transform = try #require(begin.layerTransform)
        let original = SIMD2<Float>(7.5, 6.5)
        let mapped = try #require(transform.project(original))
        let recovered = try #require(transform.inverse?.project(mapped))
        #expect(abs(recovered.x - original.x) < 0.00001)
        #expect(abs(recovered.y - original.y) < 0.00001)
    }

    @Test func invisibleAndSingularLayersNeverComposite() throws {
        let begin = Primitive.layerBegin(rect: rect, clip: clip)
        try check(begin.affine([1, 1, 2, 2, 0, 0]), at: 6, 5, red: false)
        try check(begin.perspective([1, 0, 0, 0, 1, 0, 0, 0, -1]), at: 6, 5, red: false)
        #expect(LayerTransform(affine: [1, 0, 0, 1e-14, 0, 0]).inverse == nil)
        #expect(LayerTransform(homography: [1, 0, .infinity, 0, 1, 0, 0, 0, 1]).inverse == nil)
    }

    @Test func crossingTheNearPlaneClipsBeforeDivision() throws {
        let transform = LayerTransform(homography: [1, 0, 0, 0, 1, 0, 0.1, 0, -1])
        #expect(transform.bounds([0, 0, 9, 10]) == nil)
        let clipped = try #require(transform.bounds([0, 0, 20, 20]))
        #expect(clipped[0] >= 19.999 && clipped[2] <= 1e7 && clipped[3] <= 1e7)
        #expect(transform.project(SIMD2(5, 5)) == nil)
    }

    @Test func matrixCoefficientsAreNotClipRadiiOrColors() throws {
        let begin = Primitive.layerBegin(rect: rect, clip: clip)
            .perspective([1, -0.1, 1, 0.2, 1, 0, -0.004, 0, 1])
        var p = OraclePrimitive.fromInstance(begin)
        p.turn = [0.1, 0, 0]
        let broken = OracleScene(width: 32, height: 20, clear: [0, 0, 0, 1],
                                 primitives: [p, .fromInstance(.layerEnd(clip: clip))],
                                 atlas: OracleAtlas(width: 1, height: 1, data: [0]))
        #expect(throws: OracleValidationError.self) { try broken.validate() }
        try check(begin, at: 6, 5, red: true)
    }

    @Test func slantedCoverageMirrorsWithTheTangent() throws {
        let box = Primitive.roundedRect(rect: SIMD4(2, 2, 16, 12), fill: SIMD4(1, 0, 0, 1), clip: clip)
        let plus = try RuneRef.render(RefScene(width: 32, height: 20, primitives: [box.slant(0.5)]))
        let minus = try RuneRef.render(RefScene(width: 32, height: 20, primitives: [box.slant(-0.5)]))
        #expect(plus.rgba[4 * (3 * 32 + 4)] == 0)
        #expect(plus.rgba[4 * (3 * 32 + 15)] == 255)
        for y in 2..<14 {
            for x in 2..<18 {
                #expect(plus.rgba[4 * (y * 32 + x)] == minus.rgba[4 * (y * 32 + 19 - x)])
            }
        }
        #expect(box.slant(.nan) == box)
        #expect(abs(box.slant(100).boxSlant - 16.0 / 12) < 1e-6)
    }
}

import Foundation
import Testing
@testable import RuneRef

@Suite("Single-pixel attribution without frame allocation")
struct PixelAttributionTests {
    private let zero: [Float] = [0, 0, 0, 0]

    private func draw(_ node: UInt32, kind: Float = 0, rect: [Float] = [0, 0, 32, 32],
                      fill: [Float] = [0.2, 0.2, 0.2, 1], clip: [Float] = oracleNoClip,
                      blur: Float = 0, turn: [Float]? = nil) -> OraclePrimitive {
        OraclePrimitive(node: node, source: "node-\(node)", rect: rect, radii: zero, fill: fill, border: zero,
                        params: [0, kind, blur, 0], uv: zero, clip: clip, fade: zero, turn: turn)
    }

    private func scene(_ draws: [OraclePrimitive], side: UInt32 = 32) -> OracleScene {
        var coverage = [UInt8](repeating: 0, count: 16)
        coverage[0] = 64
        coverage[1] = 255
        return OracleScene(width: side, height: side, clear: [0, 0, 0, 1], primitives: draws,
                           atlas: .init(width: 4, height: 4, data: coverage))
    }

    private func matchesFrame(_ scene: OracleScene, step: Int) throws {
        try scene.validate()
        var frame = OracleFrame(width: scene.width, height: scene.height, provenance: true)
        frame.render(scene)
        let owners = try #require(frame.owners)
        for y in stride(from: UInt32(0), to: scene.height, by: step) {
            for x in stride(from: UInt32(0), to: scene.width, by: step) {
                let i = Int(y * scene.width + x)
                let point = blamePixel(scene, x: x, y: y)
                try #require(point.inBounds && point.complete)
                try #require(point.lastContributor?.index == owners[i])
                try #require(point.resolvedRGBA == Array(frame.rgba[(i * 4)..<(i * 4 + 4)]))
            }
        }
    }

    @Test(arguments: UInt64(0)..<4)
    func flatSeededScenesMatchFrame(_ seed: UInt64) throws {
        var s = OracleGenerator.seeded(seed: seed, count: 10)
        s.primitives.removeAll { [8, 9, 12].contains($0.params[1]) }
        try matchesFrame(s, step: 3)
    }

    @Test func inlineScissorsMatchFrame() throws {
        let s = scene([
            draw(1), draw(2, kind: 8, rect: zero, clip: [8, 8, 20, 20]),
            draw(3, fill: [0.8, 0.1, 0.1, 1]), draw(2, kind: 9, rect: zero)
        ])
        try matchesFrame(s, step: 1)
    }

    @Test func translucentGlyphAndTopmostRollingHistory() throws {
        var glyph = draw(2, kind: 2, rect: [4, 4, 2, 1], fill: [1, 1, 1, 1])
        glyph.params[3] = 1
        let s = scene([draw(1), glyph])
        try s.validate()
        let hit = s.blamePixel(x: 4, y: 4)
        #expect(hit.complete)
        #expect(hit.totalContributors == 2)
        #expect(hit.contributors.map(\.node) == [1, 2])
        #expect(hit.translucentTop)
        #expect(s.blamePixel(x: 5, y: 4).lastContributor?.opaque == true)

        let stack = scene((1...10).map { draw($0, fill: [0.1, 0.1, 0.1, 0.5]) })
        let top = stack.blamePixel(x: 2, y: 2, maxContributors: 3)
        #expect(top.totalContributors == 10)
        #expect(top.contributorsTruncated && top.droppedContributors == 7)
        #expect(top.contributors.map(\.index) == [7, 8, 9])
        #expect(top.lastContributor?.index == 9)
        let zero = stack.blamePixel(x: 2, y: 2, maxContributors: 0)
        #expect(zero.contributors.isEmpty && zero.contributorsTruncated)
        #expect(zero.droppedContributors == 10 && zero.lastContributor == top.lastContributor)
        #expect(zero.resolvedRGBA == top.resolvedRGBA)
    }

    @Test func unsupportedPrimitivesAndBlurSkipSubtree() {
        var conic = draw(13, kind: 11)
        conic.uv[2] = -1
        let s = scene([
            draw(1), draw(10, kind: 7), draw(11, kind: 13), draw(12, kind: 12), conic,
            draw(14, kind: 8, rect: zero, blur: 4), draw(15), draw(14, kind: 9, rect: zero)
        ], side: 65536)
        let hit = s.blamePixel(x: 15, y: 15)
        #expect(hit.inBounds && !hit.complete)
        #expect(hit.unsupported.map(\.reason) == [.image, .backdropBlur, .customShader, .conicGradient, .layerBlur])
        #expect(hit.lastContributor?.node == 1)
        let oob = s.blamePixel(x: s.width, y: 0)
        #expect(!oob.inBounds && !oob.complete && oob.lastContributor == nil)
    }

    @Test func unsupportedLayersDoNotTaintUnrelatedPixels() {
        let s = scene([
            draw(1, rect: [0, 0, 1024, 1024]),
            draw(10, kind: 8, rect: zero, blur: 4),
            draw(11, rect: [500, 500, 40, 40]), draw(10, kind: 9, rect: zero),
            draw(20, kind: 8, rect: zero, turn: [0.3, 900, 900]),
            draw(21, rect: [880, 880, 40, 40]), draw(20, kind: 9, rect: zero)
        ], side: 1024)
        let clear = s.blamePixel(x: 10, y: 10)
        #expect(clear.complete && clear.lastContributor?.node == 1)
        #expect(s.blamePixel(x: 520, y: 520).unsupported.map(\.reason) == [.layerBlur])
        #expect(s.blamePixel(x: 900, y: 900).unsupported.map(\.reason) == [.transformedLayer])
    }

    @Test func contributorAndDiagnosticBuffersStayBounded() {
        let stack = scene(Array(repeating: draw(1), count: 300) + Array(repeating: draw(2, kind: 7), count: 200))
        let p = stack.blamePixel(x: 0, y: 0, maxContributors: .max)
        #expect(p.contributors.count == 256 && p.droppedContributors == 44)
        #expect(p.contributors.first?.index == 44 && p.lastContributor?.index == 299)
        #expect(p.totalUnsupported == 200 && p.unsupported.count == 64)
        #expect(p.unsupportedTruncated)
    }

    @Test func malformedReplayDoesNotTrapAndJSONMatchesSerde() throws {
        var bad = draw(1)
        bad.params = []
        let s = scene([bad, draw(2, kind: .nan), draw(3, kind: 0.25), draw(4, kind: 2),
                       draw(5, kind: 9), draw(6, kind: 8)])
        let p = s.blamePixel(x: 0, y: 0)
        #expect(p.unsupported.map(\.reason) == [.nonFinitePrimitive, .nonFinitePrimitive, .unknownKind,
                                               .invalidAtlas, .unbalancedLayer, .unbalancedLayer])
        let data = try JSONEncoder().encode(p)
        let encoded = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(encoded["last_contributor"] is NSNull)
        #expect(encoded["resolved_rgba"] as? [Int] == [0, 0, 0, 255])
        #expect(try JSONDecoder().decode(PixelAttribution.self, from: data) == p)
    }

    @Test(arguments: [false, true])
    func nativeScenesKeepTheirOwnBlendSpace(_ srgb: Bool) throws {
        let clip = SIMD4<Float>(0, 0, 12, 12)
        let s = RefScene(width: 12, height: 12, srgbBlend: srgb, clearColor: SIMD4(0.12, 0.14, 0.18, 0.6),
                         primitives: [
                            .roundedRect(rect: clip, fill: SIMD4(0.8, 0.3, 0.05, 0.5), clip: clip),
                            .roundedRect(rect: SIMD4(2, 2, 8, 8), radii: SIMD4(repeating: 2),
                                         fill: SIMD4(0.15, 0.25, 0.4, 0.25), clip: clip)
                         ])
        let frame = try RuneRef.render(s)
        for y in 0..<s.height {
            for x in 0..<s.width {
                let point = try s.blamePixel(x: UInt32(x), y: UInt32(y))
                let px = frame.pixel(x: x, y: y)
                #expect(point.complete)
                #expect(point.resolvedRGBA == [px.x, px.y, px.z, px.w])
            }
        }
    }
}

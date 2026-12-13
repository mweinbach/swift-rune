import Rune
import Testing
@testable import RuneLight

#if canImport(CRuneGL) && canImport(CRuneOffscreenGL)
import CRuneGL

@Suite("Light field streamed primitives", .serialized)
struct LightFieldBatchTests {
    /// Every tile can see all of these occluders. A 256-element local
    /// candidate list would overflow on the first batch.
    private func filler(_ i: Int) -> Prim {
        Prim.rect(2 + Float(i % 6), 2 + Float(i / 6 % 6), 4, 4).floating(bottom: 1, top: 5)
    }

    private final class Rig {
        let probe: LightGLProbe
        let renderer: LightGLRenderer
        let base: UInt32
        let target: RuneGLPassTarget

        init() throws {
            probe = try LightGLProbe(100, 70)
            renderer = try LightGLRenderer(resolve: OffscreenGLContext.resolve)
            base = try probe.input { _, _ in SIMD4(repeating: 1) }
            target = try probe.target()
        }

        deinit { renderer.close() }

        func draw(_ prims: [Prim]) throws -> (Int, Int) -> SIMD4<Float> {
            let scene = LightScene(prims: prims, lights: [.point(45, 35, 48)])
            let ok = try renderer.render(scene: scene, width: 100, height: 70, baseTexture: base, textTexture: 0,
                                         framebuffer: target.framebuffer, outputFormat: .rgba16Float)
            try #require(ok)
            let field = try #require(renderer.fieldTarget)
            try #require(field.width == 50 && field.height == 35)
            // Internal field coordinates are already top-down, unlike the
            // externally supplied GL base and destination.
            return try probe.read(field, topDown: false)
        }
    }

    @Test func lateOccludersEmittersAndHintsMatchReferenceAcrossPartialTiles() throws {
        let rig = try Rig()
        var prims = (0..<520).map(filler)
        prims.append(.rect(86, 56, 14, 14).floating(bottom: 12, top: 28))
        prims.append(.rect(16, 16, 12, 12).floating(bottom: 6, top: 18))
        prims.append(.rect(48, 28, 12, 12).emissive(SIMD3(1, 0.5, 0.2)))
        prims.append(.rect(24, 48, 10, 10).giHint())
        prims.append(.rect(62, 48, 12, 12))
        let field = try rig.draw(prims)
        let edge = field(48, 33), origin = field(10, 10)
        #expect(SIMD3(edge.x, edge.y, edge.z) == SIMD3(-3, 12, 28))
        #expect(SIMD3(origin.x, origin.y, origin.z) == SIMD3(-5, 6, 18))
        #expect(field(26, 16).w == -5)
        #expect(field(14, 26).w == -5)
        let gi = prims.filter { $0.flags & (flagEmissive | flagGIHint) != 0 }
        for y in 0..<35 {
            for x in 0..<50 {
                let p = SIMD2(Float(x * 2 + 1), Float(y * 2 + 1))
                let got = field(x, y)
                let occ = RuneLightCPU.field(prims: prims, at: p)
                let distance = min(occ.x, 256)
                let glow = gi.reduce(Float(256)) { min($0, RuneLightCPU.primSD($1, at: p)) }
                guard abs(got.x - distance) < 0.15, abs(got.w - glow) < 0.15 else {
                    Issue.record("SDF mismatch at \(p), got \(got), expected distances \(distance), \(glow)")
                    return
                }
                if got.y != occ.y || got.z != occ.z {
                    let tied = prims.contains {
                        $0.flags & flagOccluder != 0 && $0.z.x == got.y && $0.z.y == got.z
                            && abs(RuneLightCPU.primSD($0, at: p) - distance) <= 0.001
                    }
                    #expect(tied, "Wrong occluder at \(p), got \(got), expected \(occ)")
                }
            }
        }
    }

    @Test func finalPrimitiveAcrossBatchBoundaries() throws {
        let rig = try Rig()
        for count in [0, 1, 255, 256, 257, 511, 512, 513] {
            var prims = (0..<max(0, count - 1)).map(filler)
            if count > 0 { prims.append(.rect(40, 24, 16, 16).floating(bottom: 9, top: 21)) }
            let field = try rig.draw(prims)
            if count == 0 {
                for y in 0..<35 {
                    for x in 0..<50 where field(x, y) != SIMD4(256, 0, 0, 256) {
                        Issue.record("Empty field had geometry at (\(x), \(y))")
                        return
                    }
                }
            } else {
                #expect(field(23, 15) == SIMD4(-7, 9, 21, 256), "Trailing primitive, count \(count)")
            }
        }
    }

    @Test func dataTextureCanCrossSingleAxisLimitWithAPartialFinalRow() throws {
        let rig = try Rig()
        let count = 16_385
        var prims = [Prim](repeating: .rect(-4, -4, 2, 2), count: count)
        prims[0] = .rect(0, 0, 10, 10).floating(bottom: 2, top: 4)
        prims[count - 2] = .rect(36, 40, 10, 10).giHint()
        prims[count - 1] = .rect(40, 24, 16, 16).floating(bottom: 9, top: 21)
        let field = try rig.draw(prims)
        #expect(field(2, 2).x == -5)
        #expect(field(20, 22).w == -5)
        let final = field(23, 15)
        #expect(SIMD3(final.x, final.y, final.z) == SIMD3(-7, 9, 21))
    }

    @Test func tieBreakUsesFirstIndexAndRepeatedDrawsAreDeterministic() throws {
        let rig = try Rig()
        let cases: [(Int, Float, Float, Int, Float, Float)] = [
            (17, 3, 11, 400, 20, 44), (260, 7, 19, 540, 30, 50), (310, 5, 15, 350, 25, 35)
        ]
        for (first, bottom, top, second, bottom2, top2) in cases {
            var prims = (0..<600).map(filler)
            prims[first] = .rect(40, 24, 20, 20).floating(bottom: bottom, top: top)
            prims[second] = .rect(40, 24, 20, 20).floating(bottom: bottom2, top: top2)
            let reference = try rig.draw(prims)
            #expect(reference(24, 16) == SIMD4(-9, bottom, top, 256))
            for _ in 1..<4 {
                // Force the field pass to re-run by changing an ignored flat primitive.
                prims.append(.rect(Float(prims.count), 2, 4, 4))
                let sample = try rig.draw(prims)
                for y in 0..<35 {
                    for x in 0..<50 where sample(x, y) != reference(x, y) {
                        Issue.record("Non-deterministic field at (\(x), \(y)) for ties \(first), \(second)")
                        return
                    }
                }
            }
        }
    }
}
#endif

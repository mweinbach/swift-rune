@testable import Rune
import Testing
@testable import RuneGradientTriangleParity

@Suite("Banded gradient triangle parity")
struct GradientTriangleParityTests {
    @Test func rustFixtureCountsAndReasons() {
        // Independent output of pack_fixture at #6502, including fixed-point
        // demotion of adjoining triangles on a mixed hard edge.
        let expected: [(String, Int, Int, Int, Int)] = [
            ("sparkline_row_24pt", 60, 11, 422, 346),
            ("busybody_65_row_charts", 3_898, 848, 25_672, 21_052),
            ("sparkline_hero_140pt", 140, 26, 1_594, 1_456),
            ("ramp_8px_bw", 2, 0, 14, 14),
            ("aa_subfan_fractional_8x8", 2, 0, 14, 14),
            ("ulp_large_axis_128x128", 2, 0, 6, 6),
            ("rotated_fractional_125x", 3, 0, 161, 161),
            ("slivers_and_before_stop_tip", 3, 0, 68, 68),
            ("hard_soft_edges_and_clip", 6, 0, 310, 310)
        ]
        let fixtures = Fixture.all()
        #expect(fixtures.count == expected.count)
        for (fixture, result) in zip(fixtures, expected) {
            let (name, ears, eligible, legacy, count) = result
            let packed = Packing(fixture, srgb: true, mode: .gated)
            let stats = packed.stats
            #expect(fixture.name == name)
            #expect(stats.total == ears)
            #expect(stats.eligible == eligible)
            #expect(stats.legacy == legacy)
            #expect(stats.legacyEligible + stats.fallbackTriangles == legacy)
            #expect(packed.stream.instances.count == count)
            #expect(packed.stream.instances.count { $0.params.x >= 8 } == eligible)
            switch name {
            case "busybody_65_row_charts":
                #expect(stats.rejects == [.sliver: 278, .softEdge: 2_706, .mixedSeam: 66])
            case "aa_subfan_fractional_8x8":
                #expect(stats.rejects == [.softEdge: 2])
            case "ulp_large_axis_128x128":
                #expect(stats.rejects == [.pixelCenter: 2])
            case "slivers_and_before_stop_tip":
                #expect(stats.rejects == [.outOfStopRange: 1, .pixelCenter: 2])
            default: break
            }
        }
    }

    @Test func packedFlagsPreserveEdgeMaskAndControl() throws {
        #expect(MemoryLayout<RenderInstance>.stride == 128)
        #expect(Packing.flags(mask: 7, bands: 256, clamp: true, continuous: true) == 16_447)
        let ramp = try #require(Fixture.all().first { $0.continuousControl })
        let probe = Packing(ramp, srgb: false, mode: .ungated).stream.instances
        let control = Packing(ramp, srgb: false, mode: .continuous).stream.instances
        #expect(probe.count == 2 && control.count == 2)
        for (a, b) in zip(probe, control) {
            #expect(UInt32(a.params.x) >> 6 == 4)
            #expect(UInt32(a.params.x) ^ UInt32(b.params.x) == 32)
            #expect(a.params.y == KIND_TRIANGLE)
            #expect(a.params.z == 8 && a.params.w == 0)
            #expect(a.uv.z == 4 && a.uv.w == 4)
            #expect(a.fill == SIMD4(0, 0, 0, 1) && a.border == SIMD4(repeating: 1))
        }
    }

    @Test func pixelDiffCountsBytesPixelsAndHalfFloatDeltas() throws {
        let ldr = try PixelDiff([0, 0, 0, 0, 5, 2, 1, 0], [0, 0, 0, 0, 7, 2, 10, 0], width: 1, format: .rgba8Unorm)
        #expect(ldr.bytes == 2 && ldr.pixels == 1)
        #expect(ldr.maxDelta == 9 && ldr.first?.x == 0 && ldr.first?.y == 1)
        let hdr = try PixelDiff(Array(repeating: 0, count: 8), [0, 0x3c, 0, 0, 0, 0xc0, 0, 0],
                                width: 1, format: .rgba16Float)
        #expect(hdr.bytes == 2 && hdr.pixels == 1 && hdr.maxDelta == 2)
        #expect(throws: ProbeFailure.self) {
            try PixelDiff([], [], width: 0, format: .rgba16Float)
        }
        #expect(!GradientTriangleParity.Summary().passed)
    }

    #if canImport(Metal) || os(Linux) || os(Windows)
    @Test func gatePreservesProductionPixelsAndDetectsContinuousRamp() throws {
        let summary: GradientTriangleParity.Summary
        do { summary = try GradientTriangleParity.execute() }
        catch OffscreenRenderError.unavailable { return }
        #expect(summary.checks == 23 && summary.failures == 0)
        #expect(summary.eligible == 885)
        #expect(summary.controls == 3 && summary.divergent == 3)
        #expect(summary.passed)
    }
    #endif
}

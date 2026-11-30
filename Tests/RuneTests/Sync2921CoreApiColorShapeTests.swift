import Foundation
import Testing
@testable import Rune

@Suite("Wave 1A Core API — Color, Shape, Area, Triangulation & SVG 2 Path Tests")
struct Sync2921CoreApiColorShapeTests {
    private let red = Color.srgb(1.0, 0.0, 0.0)
    private let green = Color.srgb(0.0, 1.0, 0.0)
    private let blue = Color.srgb(0.0, 0.0, 1.0)

    // MARK: - Wide-Gamut Color (P3, Extended Linear sRGB, oklch_wide)

    @Test("Extended sRGB transfer preserves negative and >1 values symmetrically")
    func extendedSrgbTransferSymmetry() {
        for v: Float in [-0.75, -0.02, 0.0, 0.003, 0.5, 1.0, 1.45] {
            let encoded = Color.extendedSrgbEncode(v)
            let roundTripped = Color.extendedSrgbDecode(encoded)
            #expect(abs(roundTripped - v) < 1e-4)
        }
        #expect(Color.extendedSrgbEncode(-0.5) == -Color.extendedSrgbEncode(0.5))
        #expect(Color.extendedSrgbDecode(-0.5) == -Color.extendedSrgbDecode(0.5))
    }

    @Test("Color.p3 and Color.p3a round-trip through toP3 including out-of-sRGB P3 green")
    func displayP3RoundTrip() {
        let p3Green = Color.p3(0.0, 1.0, 0.0)
        // Display P3 primary green lies outside sRGB gamut, so its linear sRGB red channel is negative.
        #expect(p3Green.r < -0.01)
        #expect(p3Green.g > 0.9)
        let back = p3Green.toP3()
        #expect(back.count == 4)
        #expect(abs(back[0] - 0.0) < 1e-3)
        #expect(abs(back[1] - 1.0) < 1e-3)
        #expect(abs(back[2] - 0.0) < 1e-3)
        #expect(abs(back[3] - 1.0) < 1e-5)

        let p3Red = Color.p3a(1.0, 0.0, 0.0, 0.65)
        #expect(p3Red.r > 1.0)
        #expect(p3Red.g < 0.0)
        #expect(abs(p3Red.a - 0.65) < 1e-5)
        let backRed = p3Red.toP3()
        #expect(abs(backRed[0] - 1.0) < 1e-3)
        #expect(abs(backRed[1] - 0.0) < 1e-3)
        #expect(abs(backRed[2] - 0.0) < 1e-3)
    }

    @Test("oklch_wide / Color.oklchWide preserves out-of-sRGB chroma instead of clamping to sRGB")
    func oklchWidePreservesWideGamut() {
        let narrow = oklch(0.75, 0.28, 145)
        let wide = oklch_wide(0.75, 0.28, 145)
        let wideStatic = Color.oklchWide(0.75, 0.28, 145)
        #expect(wide == wideStatic)
        // High-chroma green in Display P3 has negative linear sRGB R; sRGB-clamped `oklch` keeps R >= 0.
        #expect(narrow.r >= 0)
        #expect(wide.r < 0)

        let wideAlpha = oklcha_wide(0.65, 0.25, 30, 0.4)
        #expect(wideAlpha == Color.oklchaWide(0.65, 0.25, 30, 0.4))
        #expect(abs(wideAlpha.a - 0.4) < 1e-5)
    }

    @Test("fromOklabUnclamped returns extended linear sRGB without clamping negative channels")
    func fromOklabUnclampedAllowsExtendedRange() {
        let c = Color.fromOklabUnclamped([0.75, -0.25, 0.18])
        #expect(c.r < 0)
        #expect(abs(c.a - 1.0) < 1e-5)
    }

    // MARK: - Path.polygon & SVG 2 Path Parser

    @Test("Path.polygon builds closed vertex sequence")
    func pathPolygon() {
        let tri = Path().polygon([Vec2(0, 0), Vec2(10, 0), Vec2(5, 10)])
        #expect(tri.subpaths.count == 1)
        #expect(tri.subpaths[0].closed == true)
        #expect(tri.subpaths[0].points.count == 3)
    }

    @Test("Path.fromSvg parses M/L/H/V/C/S/Q/T/A/Z, compact arc flags, and Blink number tokenization")
    func svgPathParserCoreAndArcs() {
        // Basic rectangle with implicit LineTo after M and H/V/Z
        let rectPath = Path.fromSvg("M10 20 50 20 V60 H10 Z")
        #expect(rectPath.subpaths.count == 1)
        #expect(rectPath.subpaths[0].closed == true)
        let area = Area(rectPath, rule: .nonZero)
        #expect(area.contains(Vec2(30, 40)))
        #expect(!area.contains(Vec2(5, 40)))

        // Compact arc flags (no space between large-arc-flag, sweep-flag, and x)
        let circleSvg = "M 50 0 A 50 50 0 10 50 100 A 50 50 0 10 50 0 Z"
        let circlePath = Path.fromSvg(circleSvg)
        let circleArea = Area(circlePath, rule: .nonZero)
        #expect(!circleArea.isEmpty)
        #expect(circleArea.contains(Vec2(50, 50)))
        #expect(!circleArea.contains(Vec2(1, 1)))

        // Blink number tokenization: "10.5.5" => (10.5, 0.5) and invalid tail stops cleanly
        let partial = Path.fromSvg("M0 0 L10.5.5 20 10 L0 20 Z @invalid")
        #expect(partial.subpaths.count == 1)
        #expect(partial.subpaths[0].points.count >= 3)
    }

    @Test("Path.fromSvg handles cubic/smooth cubic and quadratic/smooth quadratic curves")
    func svgPathCurves() {
        let cubic = Path.fromSvg("M 0 0 C 0 10 10 10 10 0 S 20 -10 20 0")
        #expect(cubic.subpaths.count == 1)
        #expect(cubic.subpaths[0].points.count > 4)

        let quad = Path.fromSvg("M 0 0 Q 5 10 10 0 T 20 0")
        #expect(quad.subpaths.count == 1)
        #expect(quad.subpaths[0].points.count > 4)
    }

    // MARK: - FillRule, Area & Compound Triangulation

    @Test("Area respects NonZero vs EvenOdd for concentric same-winding and opposite-winding holes")
    func areaFillRuleNonZeroVsEvenOdd() {
        // Outer square CW [0..100], inner square SAME winding CW [25..75]
        let sameWinding = Path()
            .moveTo(0, 0).lineTo(100, 0).lineTo(100, 100).lineTo(0, 100).close()
            .moveTo(25, 25).lineTo(75, 25).lineTo(75, 75).lineTo(25, 75).close()

        let nzSame = Area(sameWinding, rule: .nonZero)
        let eoSame = Area(sameWinding, rule: .evenOdd)

        #expect(nzSame.rule == .nonZero)
        #expect(eoSame.rule == .evenOdd)
        #expect(nzSame.contains(Vec2(10, 10)))
        #expect(nzSame.contains(Vec2(50, 50))) // winding = 2 -> filled under NonZero
        #expect(eoSame.contains(Vec2(10, 10)))
        #expect(!eoSame.contains(Vec2(50, 50))) // winding = 2 -> hole under EvenOdd

        // Outer square CW [0..100], inner square OPPOSITE winding CCW [25..75]
        let oppositeWinding = Path()
            .moveTo(0, 0).lineTo(100, 0).lineTo(100, 100).lineTo(0, 100).close()
            .moveTo(25, 25).lineTo(25, 75).lineTo(75, 75).lineTo(75, 25).close()

        let nzOpp = Area(oppositeWinding, rule: .nonZero)
        let eoOpp = Area(oppositeWinding, rule: .evenOdd)
        #expect(!nzOpp.contains(Vec2(50, 50))) // winding = 0 -> hole
        #expect(!eoOpp.contains(Vec2(50, 50)))
        #expect(nzOpp.contains(Vec2(10, 50)))
        #expect(nzOpp.triangles().triangles.count >= 8)
    }

    @Test("Area triangulates self-intersecting bowtie cleanly and shares storage on copy")
    func areaSelfIntersectingAndSharing() {
        let bowtie = Path().polygon([Vec2(0, 0), Vec2(100, 100), Vec2(100, 0), Vec2(0, 100)])
        let a1 = Area(bowtie, rule: .evenOdd)
        let a2 = a1
        #expect(a1.shares(a2))
        #expect(a1 == a2)
        #expect(!a1.isEmpty)
        #expect(a1.bounds == [0, 0, 100, 100])
        #expect(a1.contains(Vec2(20, 50)))
        #expect(a1.contains(Vec2(80, 50)))
        #expect(!a1.contains(Vec2(50, 10)))
        #expect(!a1.contains(Vec2(50, 90)))

        let degenerate = Area(Path().moveTo(0, 0).lineTo(10, 10), rule: .nonZero)
        #expect(degenerate.isEmpty)
        #expect(degenerate.bounds == nil)
    }

    @Test("Shape builders: rect, roundedRect, roundedRectCorners, triangles, fillArea, fillSvg, strokeSvg, trimmed")
    func shapeNewBuilders() {
        let shape = Shape()
            .rect([0, 0, 40, 20], color: .white)
            .roundedRect([5, 5, 30, 10], radius: 4, color: red)
            .roundedRectCorners([0, 0, 20, 20], radii: [2, 4, 6, 8], color: blue)
            .triangles(
                [Vec2(0, 0), Vec2(10, 0), Vec2(5, 10)],
                colors: [green, green, green]
            )
            .fillSvg("M0 0 H10 V10 H0 Z", color: .white)
            .fillSvgWith("M0 0 H20 V20 H0 Z M5 5 H15 V15 H5 Z", rule: .evenOdd, color: red)
            .strokeSvg("M0 0 L100 0", width: 2.0, color: .white)

        #expect(shape.ops.count == 7)
        #expect(shape.pieceCount >= 7)

        let area = Area.new(Path().polygon([Vec2(0, 0), Vec2(10, 0), Vec2(0, 10)]), .nonZero)
        let areaShape = Shape().fillArea(area, color: .white)
        #expect(areaShape.ops.count == 1)

        let strokeOnly = Shape().strokeSvg("M0 0 L100 0", width: 2.0, color: .white)
        let half = strokeOnly.trimmed(start: 0.0, end: 0.5)
        #expect(half.ops.count == 1)
    }
}

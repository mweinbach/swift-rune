import Foundation
import Testing
@testable import Rune

@Suite("Text 2D Geometry-Aware Subpixel Core")
struct TextSubpixel2DCoreTests {
    // MARK: - Canonical 2D Subpixel Panel Geometries (matching TextDisplayPolicy presets)

    private static let pentileDiamond = OutlineSubpixel2D(
        red: SIMD4<Float>(-0.25, 0.0, 0.70, 0.65),
        green: SIMD4<Float>(0.0, 0.0, 0.50, 0.50),
        blue: SIMD4<Float>(0.25, 0.0, 0.70, 0.65),
        strength: 0.75
    )

    private static let qdOledTriangular = OutlineSubpixel2D(
        red: SIMD4<Float>(-0.25, 0.25, 0.55, 0.58),
        green: SIMD4<Float>(0.0, -0.25, 0.52, 0.58),
        blue: SIMD4<Float>(0.25, 0.25, 0.55, 0.58),
        strength: 0.85
    )

    private static let sStripeRgb = OutlineSubpixel2D(
        red: SIMD4<Float>(-0.25, -0.25, 0.55, 0.58),
        green: SIMD4<Float>(-0.25, 0.25, 0.55, 0.58),
        blue: SIMD4<Float>(0.25, 0.0, 0.55, 0.52),
        strength: 0.85
    )

    private static let sStripeGrb = OutlineSubpixel2D(
        red: SIMD4<Float>(-0.25, 0.25, 0.55, 0.58),
        green: SIMD4<Float>(-0.25, -0.25, 0.55, 0.58),
        blue: SIMD4<Float>(0.25, 0.0, 0.55, 0.52),
        strength: 0.85
    )

    private static let largeBlueRgb = OutlineSubpixel2D(
        red: SIMD4<Float>(-0.375, 0.0, 0.54, 0.50),
        green: SIMD4<Float>(-0.125, 0.0, 0.52, 0.50),
        blue: SIMD4<Float>(0.25, 0.0, 0.62, 0.50),
        strength: 0.90
    )

    private static let woledRwbg = OutlineSubpixel2D(
        red: SIMD4<Float>(-0.375, 0.0, 0.58, 0.50),
        green: SIMD4<Float>(0.375, 0.0, 0.58, 0.50),
        blue: SIMD4<Float>(0.125, 0.0, 0.58, 0.50),
        strength: 0.65
    )

    private static let woledRgwb = OutlineSubpixel2D(
        red: SIMD4<Float>(-0.375, 0.0, 0.56, 0.50),
        green: SIMD4<Float>(-0.125, 0.0, 0.56, 0.50),
        blue: SIMD4<Float>(0.375, 0.0, 0.58, 0.50),
        strength: 0.70
    )

    private static let custom2D = OutlineSubpixel2D(
        red: SIMD4<Float>(0.30, -0.20, 0.60, 0.45),
        green: SIMD4<Float>(-0.10, 0.35, 0.48, 0.62),
        blue: SIMD4<Float>(-0.35, -0.15, 0.55, 0.55),
        strength: 0.95
    )

    private static let allGeometries: [(String, OutlineSubpixel2D)] = [
        ("none", .none),
        ("pentileDiamond", pentileDiamond),
        ("qdOledTriangular", qdOledTriangular),
        ("sStripeRgb", sStripeRgb),
        ("sStripeGrb", sStripeGrb),
        ("largeBlueRgb", largeBlueRgb),
        ("woledRwbg", woledRwbg),
        ("woledRgwb", woledRgwb),
        ("custom2D", custom2D),
    ]

    // MARK: - Helpers

    private struct TestFailure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private func makeBoxOutline(
        in store: OutlineStore,
        key: UInt32 = 1,
        x0: Double,
        y0: Double,
        x1: Double,
        y1: Double,
        upem: Float = 16
    ) throws -> OutlineStore.Glyph {
        let built = store.glyph(.init(font: 1, glyph: key)) {
            OutlineBuilder.build(commands: [
                .moveTo(SIMD2(x0, y0)),
                .lineTo(SIMD2(x1, y0)),
                .lineTo(SIMD2(x1, y1)),
                .lineTo(SIMD2(x0, y1)),
                .close,
            ], upem: upem)
        }
        guard case let .outline(record) = built else {
            throw TestFailure("Expected non-empty box outline")
        }
        return record
    }

    private func makeCurvedOutline(in store: OutlineStore, key: UInt32 = 2) throws -> OutlineStore.Glyph {
        let built = store.glyph(.init(font: 1, glyph: key)) {
            OutlineBuilder.build(commands: [
                .moveTo(SIMD2(1.0, 0.5)),
                .lineTo(SIMD2(9.25, 0.5)),
                .quadTo(SIMD2(11.5, 5.5), SIMD2(6.0, 10.75)),
                .quadTo(SIMD2(0.5, 7.25), SIMD2(1.0, 0.5)),
                .close,
            ], upem: 12)
        }
        guard case let .outline(record) = built else {
            throw TestFailure("Expected non-empty curved outline")
        }
        return record
    }

    /// Reads `(R, G, B)` bytes for logical pixel `(lx, ly)` from a 3×-wide R8 mask.
    private func rgbAt(_ mask: [UInt8], logicalWidth: Int, x lx: Int, y ly: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
        let base = ly * (logicalWidth * 3) + lx * 3
        return (mask[base], mask[base + 1], mask[base + 2])
    }

    // MARK: - 1. Energy Conservation & .none Grayscale Equivalence

    @Test("Solid interior energy conservation (== 255) and exterior (== 0) for modes 10, 11, 12 across all 2D layouts")
    func solidInteriorEnergyConservationAllLayouts() throws {
        let store = OutlineStore()
        // 12x12 logical box placed at logical x in [3, 15], y_down in [3, 15] inside 18x18 canvas.
        let glyph = try makeBoxOutline(in: store, x0: 0, y0: 0, x1: 12, y1: 12, upem: 12)
        let logicalW = 18
        let logicalH = 18
        let packedW = UInt32(logicalW * 3)
        let packedH = UInt32(logicalH)
        let pen = SIMD2<Float>(3.0 * 3.0, 15.0)

        for (name, geom) in Self.allGeometries {
            for mode: UInt32 in [10, 11, 12] {
                let fill = OutlineFillParams(
                    record: glyph.record,
                    scale: 1,
                    pen: pen,
                    coverage: mode,
                    subpixel2D: geom
                )
                let mask = OutlineMaskFiller.fillMask(store: store, fill: fill, atX: 0, atY: 0, width: packedW, height: packedH)
                #expect(mask.count == Int(packedW) * Int(packedH))

                // Deep interior logical pixels (7..11, 7..11) must be exact 255 across R, G, and B.
                for ly in 7...11 {
                    for lx in 7...11 {
                        let px = rgbAt(mask, logicalWidth: logicalW, x: lx, y: ly)
                        #expect(px.r == 255 && px.g == 255 && px.b == 255,
                                "\(name) mode \(mode) interior (\(lx),\(ly)) got \(px)")
                    }
                }

                // Deep exterior logical pixel (0, 0) and (17, 17) must be exact 0 across R, G, and B.
                let ext0 = rgbAt(mask, logicalWidth: logicalW, x: 0, y: 0)
                let ext1 = rgbAt(mask, logicalWidth: logicalW, x: 17, y: 17)
                #expect(ext0 == (0, 0, 0), "\(name) mode \(mode) exterior (0,0) got \(ext0)")
                #expect(ext1 == (0, 0, 0), "\(name) mode \(mode) exterior (17,17) got \(ext1)")
            }
        }
    }

    @Test("OutlineSubpixel2D.none in mode 10 matches grayscale mode 0 with identical R == G == B")
    func noneGeometryMatchesGrayscale() throws {
        let store = OutlineStore()
        let curved = try makeCurvedOutline(in: store)
        let logicalW = 14
        let logicalH = 13
        let penLogical = SIMD2<Float>(1.25, 11.45)

        let grayFill = OutlineFillParams(record: curved.record, scale: 1, radius: 0.05, pen: penLogical, coverage: 0)
        let grayMask = OutlineMaskFiller.fillMask(
            store: store, fill: grayFill, atX: 0, atY: 0, width: UInt32(logicalW), height: UInt32(logicalH)
        )

        let subFill = OutlineFillParams(
            record: curved.record,
            scale: 1,
            radius: 0.05,
            pen: SIMD2<Float>(penLogical.x * 3.0, penLogical.y),
            coverage: 10,
            subpixel2D: .none
        )
        let subMask = OutlineMaskFiller.fillMask(
            store: store, fill: subFill, atX: 0, atY: 0, width: UInt32(logicalW * 3), height: UInt32(logicalH)
        )

        for ly in 0..<logicalH {
            for lx in 0..<logicalW {
                let g = grayMask[ly * logicalW + lx]
                let px = rgbAt(subMask, logicalWidth: logicalW, x: lx, y: ly)
                #expect(px.r == g && px.g == g && px.b == g, "Mismatch at (\(lx),\(ly)): gray=\(g) sub=\(px)")
            }
        }
    }

    // MARK: - 2. QD-OLED Triangular 2D Edge Pre-Compensation

    @Test("QD-OLED triangular separates vertical (top/bottom) and horizontal (left/right) edges to cancel triangular fringing")
    func qdOledTriangularEdgeOrdering() throws {
        let store = OutlineStore()
        // Sharp 8x8 box at logical x in [4, 12], y_down in [4, 12] on a 16x16 logical canvas.
        let glyph = try makeBoxOutline(in: store, x0: 0, y0: 0, x1: 8, y1: 8, upem: 8)
        let logicalW = 16
        let logicalH = 16
        let pen = SIMD2<Float>(4.0 * 3.0, 12.0)

        for mode: UInt32 in [10, 11, 12] {
            let fill = OutlineFillParams(
                record: glyph.record, scale: 1, pen: pen, coverage: mode, subpixel2D: Self.qdOledTriangular
            )
            let mask = OutlineMaskFiller.fillMask(
                store: store, fill: fill, atX: 0, atY: 0, width: UInt32(logicalW * 3), height: UInt32(logicalH)
            )

            // Top horizontal edge (row 3 just outside/above y=4; row 4 just inside/below y=4):
            // Physical R & B sit at the bottom of the pixel (+0.25, closer to interior below),
            // while G sits at the top (-0.25, closer to exterior above).
            // Thus on the top edge R > G and B > G (pre-compensating QD-OLED's physical green-top fringe),
            // and R == B symmetrically on the pure horizontal edge!
            let topOutside = rgbAt(mask, logicalWidth: logicalW, x: 8, y: 3)
            let topInside = rgbAt(mask, logicalWidth: logicalW, x: 8, y: 4)
            #expect(topOutside.r == topOutside.b && topInside.r == topInside.b)
            #expect(topOutside.r > topOutside.g && topOutside.b > topOutside.g,
                    "QD-OLED mode \(mode) top outside edge expected R,B > G, got \(topOutside)")
            #expect(topInside.r > topInside.g && topInside.b > topInside.g,
                    "QD-OLED mode \(mode) top inside edge expected R,B > G, got \(topInside)")

            // Bottom horizontal edge (row 11 just inside/above y=12; row 12 just outside/below y=12):
            // Physical G sits at the top (-0.25, closer to interior above), while R & B sit at the bottom (+0.25).
            // Thus on the bottom edge G > R and G > B (pre-compensating QD-OLED's physical magenta-bottom fringe)!
            let bottomInside = rgbAt(mask, logicalWidth: logicalW, x: 8, y: 11)
            let bottomOutside = rgbAt(mask, logicalWidth: logicalW, x: 8, y: 12)
            #expect(bottomInside.r == bottomInside.b && bottomOutside.r == bottomOutside.b)
            #expect(bottomInside.g > bottomInside.r && bottomInside.g > bottomInside.b,
                    "QD-OLED mode \(mode) bottom inside edge expected G > R,B, got \(bottomInside)")
            #expect(bottomOutside.g > bottomOutside.r && bottomOutside.g > bottomOutside.b,
                    "QD-OLED mode \(mode) bottom outside edge expected G > R,B, got \(bottomOutside)")

            // Left vertical edge (col 3 just outside/left of x=4; col 4 just inside/right of x=4):
            // Physical B is right (+0.25, closer to interior), G centered (0), R left (-0.25) -> B > G > R.
            let leftOutside = rgbAt(mask, logicalWidth: logicalW, x: 3, y: 8)
            let leftInside = rgbAt(mask, logicalWidth: logicalW, x: 4, y: 8)
            #expect(leftOutside.b > leftOutside.g && leftOutside.g >= leftOutside.r && leftOutside.b > leftOutside.r,
                    "QD-OLED mode \(mode) left outside edge expected B > R, got \(leftOutside)")
            #expect(leftInside.b >= leftInside.g && leftInside.g > leftInside.r && leftInside.b > leftInside.r,
                    "QD-OLED mode \(mode) left inside edge expected B > R, got \(leftInside)")

            // Right vertical edge (col 11 just inside/left of x=12; col 12 just outside/right of x=12):
            // Physical R is left (-0.25, closer to interior), G centered (0), B right (+0.25) -> R > G > B.
            let rightInside = rgbAt(mask, logicalWidth: logicalW, x: 11, y: 8)
            let rightOutside = rgbAt(mask, logicalWidth: logicalW, x: 12, y: 8)
            #expect(rightInside.r > rightInside.g && rightInside.g >= rightInside.b && rightInside.r > rightInside.b,
                    "QD-OLED mode \(mode) right inside edge expected R > B, got \(rightInside)")
            #expect(rightOutside.r >= rightOutside.g && rightOutside.g > rightOutside.b && rightOutside.r > rightOutside.b,
                    "QD-OLED mode \(mode) right outside edge expected R > B, got \(rightOutside)")
        }

        // Verify 2-tier wedding-cake modes (11 fir5 vs 12 light5 vs 10 box) smooth outer edge ramps:
        // At row 3 (outside top edge), mode 11 (wider outer tier 1.35 * 0.45) spreads more energy into the
        // outer neighbor than mode 12 (1.30 * 0.35), which spreads more than single-tier box mode 10.
        let m10 = OutlineMaskFiller.fillMask(
            store: store,
            fill: OutlineFillParams(record: glyph.record, scale: 1, pen: pen, coverage: 10, subpixel2D: Self.qdOledTriangular),
            atX: 0, atY: 0, width: UInt32(logicalW * 3), height: UInt32(logicalH)
        )
        let m11 = OutlineMaskFiller.fillMask(
            store: store,
            fill: OutlineFillParams(record: glyph.record, scale: 1, pen: pen, coverage: 11, subpixel2D: Self.qdOledTriangular),
            atX: 0, atY: 0, width: UInt32(logicalW * 3), height: UInt32(logicalH)
        )
        let m12 = OutlineMaskFiller.fillMask(
            store: store,
            fill: OutlineFillParams(record: glyph.record, scale: 1, pen: pen, coverage: 12, subpixel2D: Self.qdOledTriangular),
            atX: 0, atY: 0, width: UInt32(logicalW * 3), height: UInt32(logicalH)
        )
        let gTop10 = rgbAt(m10, logicalWidth: logicalW, x: 8, y: 3).g
        let gTop12 = rgbAt(m12, logicalWidth: logicalW, x: 8, y: 3).g
        let gTop11 = rgbAt(m11, logicalWidth: logicalW, x: 8, y: 3).g
        #expect(gTop10 < gTop12 && gTop12 < gTop11, "Expected 2-tier tail ordering box(\(gTop10)) < light5(\(gTop12)) < fir5(\(gTop11))")
    }

    // MARK: - 3. S-Stripe RGB vs S-Stripe GRB

    @Test("S-Stripe RGB vs GRB swaps Red and Green vertically while keeping full-height Blue shift identical")
    func sStripeRgbVsGrb() throws {
        let store = OutlineStore()
        // Fractional box edges so both horizontal & vertical corners show rich subpixel separation.
        let glyph = try makeBoxOutline(in: store, x0: 0.2, y0: 0.2, x1: 8.2, y1: 8.2, upem: 10)
        let logicalW = 16
        let logicalH = 16
        let pen = SIMD2<Float>(4.0 * 3.0, 12.0)

        for mode: UInt32 in [10, 11, 12] {
            let rgbMask = OutlineMaskFiller.fillMask(
                store: store,
                fill: OutlineFillParams(record: glyph.record, scale: 1, pen: pen, coverage: mode, subpixel2D: Self.sStripeRgb),
                atX: 0, atY: 0, width: UInt32(logicalW * 3), height: UInt32(logicalH)
            )
            let grbMask = OutlineMaskFiller.fillMask(
                store: store,
                fill: OutlineFillParams(record: glyph.record, scale: 1, pen: pen, coverage: mode, subpixel2D: Self.sStripeGrb),
                atX: 0, atY: 0, width: UInt32(logicalW * 3), height: UInt32(logicalH)
            )

            // Exact pixel-by-pixel R <-> G swap and identical Blue across the entire mask.
            for ly in 0..<logicalH {
                for lx in 0..<logicalW {
                    let a = rgbAt(rgbMask, logicalWidth: logicalW, x: lx, y: ly)
                    let b = rgbAt(grbMask, logicalWidth: logicalW, x: lx, y: ly)
                    #expect(a.r == b.g && a.g == b.r && a.b == b.b,
                            "S-Stripe RGB/GRB mismatch at (\(lx),\(ly)) mode \(mode): rgb=\(a) grb=\(b)")
                }
            }

            // Left edge (col 4, mid-height row 8): full-height Blue sits on the right (+0.25, deeper inside),
            // while stacked R & G both sit on the left (-0.25) -> B > R and B > G (and R == G on pure vertical edge).
            let leftRgb = rgbAt(rgbMask, logicalWidth: logicalW, x: 4, y: 8)
            #expect(leftRgb.r == leftRgb.g && leftRgb.b > leftRgb.r,
                    "S-Stripe mode \(mode) left edge expected B > R == G, got \(leftRgb)")

            // Right edge (col 12, mid-height row 8): R & G on left (-0.25, deeper inside), B on right (+0.25) -> R == G > B.
            let rightRgb = rgbAt(rgbMask, logicalWidth: logicalW, x: 12, y: 8)
            #expect(rightRgb.r == rightRgb.g && rightRgb.r > rightRgb.b,
                    "S-Stripe mode \(mode) right edge expected R == G > B, got \(rightRgb)")

            // Top-left corner (col 4, row 3/4): R is top-left (-0.25,-0.25) and G is bottom-left (-0.25,+0.25) in S-Stripe RGB,
            // so G is closer to the interior below -> G > R in RGB, and R > G in GRB!
            let topLeftRgb = rgbAt(rgbMask, logicalWidth: logicalW, x: 4, y: 4)
            let topLeftGrb = rgbAt(grbMask, logicalWidth: logicalW, x: 4, y: 4)
            #expect(topLeftRgb.g > topLeftRgb.r, "S-Stripe RGB top-left expected G > R, got \(topLeftRgb)")
            #expect(topLeftGrb.r > topLeftGrb.g, "S-Stripe GRB top-left expected R > G, got \(topLeftGrb)")

            // Bottom-left corner (col 4, row 11/12): R is top-left (closer to interior above) in RGB -> R > G in RGB, G > R in GRB!
            let bottomLeftRgb = rgbAt(rgbMask, logicalWidth: logicalW, x: 4, y: 11)
            let bottomLeftGrb = rgbAt(grbMask, logicalWidth: logicalW, x: 4, y: 11)
            #expect(bottomLeftRgb.r > bottomLeftRgb.g, "S-Stripe RGB bottom-left expected R > G, got \(bottomLeftRgb)")
            #expect(bottomLeftGrb.g > bottomLeftGrb.r, "S-Stripe GRB bottom-left expected G > R, got \(bottomLeftGrb)")
        }
    }

    // MARK: - 4. Asymmetric Large-Blue RGB

    @Test("Asymmetric Large-Blue RGB produces R < G < B horizontal ordering and wider Blue transition ramp than R/G")
    func asymmetricLargeBlueRgb() throws {
        let store = OutlineStore()
        // Place edges on pixel centers (x0 = 0.5, x1 = 8.5) so col 4 (left edge) and col 12 (right edge)
        // evaluate right on the edge where all three channels are strictly in (0, 255).
        let glyph = try makeBoxOutline(in: store, x0: 0.5, y0: 0, x1: 8.5, y1: 8, upem: 10)
        let logicalW = 16
        let logicalH = 12
        let pen = SIMD2<Float>(4.0 * 3.0, 10.0)

        for mode: UInt32 in [10, 11, 12] {
            let fill = OutlineFillParams(
                record: glyph.record, scale: 1, pen: pen, coverage: mode, subpixel2D: Self.largeBlueRgb
            )
            let mask = OutlineMaskFiller.fillMask(
                store: store, fill: fill, atX: 0, atY: 0, width: UInt32(logicalW * 3), height: UInt32(logicalH)
            )
            // Left vertical edge (col 4, logicalX = 4.5 -> localX = 0.5 == x0):
            // R (-0.375) < G (-0.125) < B (+0.25) -> strict 0 < R < G < B < 255!
            let leftEdge = rgbAt(mask, logicalWidth: logicalW, x: 4, y: 6)
            #expect(leftEdge.r > 0 && leftEdge.r < leftEdge.g && leftEdge.g < leftEdge.b && leftEdge.b < 255,
                    "Large-Blue mode \(mode) left edge expected 0 < R < G < B < 255, got \(leftEdge)")

            // Right vertical edge (col 12, logicalX = 12.5 -> localX = 8.5 == x1):
            // opposite strict ordering 255 > R > G > B > 0!
            let rightEdge = rgbAt(mask, logicalWidth: logicalW, x: 12, y: 6)
            #expect(rightEdge.r < 255 && rightEdge.r > rightEdge.g && rightEdge.g > rightEdge.b && rightEdge.b > 0,
                    "Large-Blue mode \(mode) right edge expected 255 > R > G > B > 0, got \(rightEdge)")
        }

        // Measure fine subpixel edge slope across x in [-1, +2] (step 0.05 px):
        // Blue has filterRadiusX = 0.62 (full box width 1.24 px) vs Green 0.52 (1.04 px) and Red 0.54 (1.08 px).
        // Therefore Blue's maximum edge slope (per 0.05 px step) is strictly lower (broader ramp) than R and G!
        var maxSlopeR: Float = 0
        var maxSlopeG: Float = 0
        var maxSlopeB: Float = 0
        var prev = OutlineCover.subpixel2DCoverageRGB(
            store: store, record: glyph.record, local: SIMD2(-1.0, 4.0), scale: 1,
            coverage: 10, subpixel2D: Self.largeBlueRgb
        )
        for step in 1...60 {
            let x = -1.0 + Float(step) * 0.05
            let cur = OutlineCover.subpixel2DCoverageRGB(
                store: store, record: glyph.record, local: SIMD2(x, 4.0), scale: 1,
                coverage: 10, subpixel2D: Self.largeBlueRgb
            )
            maxSlopeR = max(maxSlopeR, abs(cur.x - prev.x))
            maxSlopeG = max(maxSlopeG, abs(cur.y - prev.y))
            maxSlopeB = max(maxSlopeB, abs(cur.z - prev.z))
            prev = cur
        }
        #expect(maxSlopeB < maxSlopeR && maxSlopeR < maxSlopeG,
                "Expected broader Blue ramp (lower max slope): B=\(maxSlopeB) < R=\(maxSlopeR) < G=\(maxSlopeG)")
    }

    // MARK: - 5. WOLED RWBG vs WOLED RGWB

    @Test("WOLED RWBG puts Green right of Blue while WOLED RGWB puts Blue right of Green")
    func woledRwbgVsRgwb() throws {
        let store = OutlineStore()
        // Place edges on pixel centers (x0 = 0.5, x1 = 8.5) so col 4 and col 12 sit directly on the edges.
        let glyph = try makeBoxOutline(in: store, x0: 0.5, y0: 0, x1: 8.5, y1: 8, upem: 10)
        let logicalW = 16
        let logicalH = 12
        let pen = SIMD2<Float>(4.0 * 3.0, 10.0)

        for mode: UInt32 in [10, 11, 12] {
            let rwbgMask = OutlineMaskFiller.fillMask(
                store: store,
                fill: OutlineFillParams(record: glyph.record, scale: 1, pen: pen, coverage: mode, subpixel2D: Self.woledRwbg),
                atX: 0, atY: 0, width: UInt32(logicalW * 3), height: UInt32(logicalH)
            )
            let rgwbMask = OutlineMaskFiller.fillMask(
                store: store,
                fill: OutlineFillParams(record: glyph.record, scale: 1, pen: pen, coverage: mode, subpixel2D: Self.woledRgwb),
                atX: 0, atY: 0, width: UInt32(logicalW * 3), height: UInt32(logicalH)
            )

            // WOLED RWBG: R (-0.375) leftmost, B (+0.125) middle-right, G (+0.375) rightmost.
            // Left edge (interior right): 255 > G > B > R > 0. Right edge (interior left): 255 > R > B > G > 0.
            let rwbgLeft = rgbAt(rwbgMask, logicalWidth: logicalW, x: 4, y: 6)
            let rwbgRight = rgbAt(rwbgMask, logicalWidth: logicalW, x: 12, y: 6)
            #expect(rwbgLeft.g < 255 && rwbgLeft.g > rwbgLeft.b && rwbgLeft.b > rwbgLeft.r && rwbgLeft.r > 0,
                    "WOLED RWBG mode \(mode) left edge expected 255 > G > B > R > 0, got \(rwbgLeft)")
            #expect(rwbgRight.r < 255 && rwbgRight.r > rwbgRight.b && rwbgRight.b > rwbgRight.g && rwbgRight.g > 0,
                    "WOLED RWBG mode \(mode) right edge expected 255 > R > B > G > 0, got \(rwbgRight)")

            // WOLED RGWB: R (-0.375) left, G (-0.125) center-left, B (+0.375) rightmost.
            // Left edge (interior right): 255 > B > G > R > 0. Right edge (interior left): 255 > R > G > B > 0.
            let rgwbLeft = rgbAt(rgwbMask, logicalWidth: logicalW, x: 4, y: 6)
            let rgwbRight = rgbAt(rgwbMask, logicalWidth: logicalW, x: 12, y: 6)
            #expect(rgwbLeft.b < 255 && rgwbLeft.b > rgwbLeft.g && rgwbLeft.g > rgwbLeft.r && rgwbLeft.r > 0,
                    "WOLED RGWB mode \(mode) left edge expected 255 > B > G > R > 0, got \(rgwbLeft)")
            #expect(rgwbRight.r < 255 && rgwbRight.r > rgwbRight.g && rgwbRight.g > rgwbRight.b && rgwbRight.b > 0,
                    "WOLED RGWB mode \(mode) right edge expected 255 > R > G > B > 0, got \(rgwbRight)")
        }
    }

    // MARK: - 6. PenTile Metamer Aperture & Checkerboard Parity Flip

    @Test("PenTile Metamer aperture keeps Green sharper than low-pass R/B and supports direct checkerboard parity flip")
    func pentileMetamerApertureAndParity() throws {
        let store = OutlineStore()
        let glyph = try makeBoxOutline(in: store, x0: 0, y0: 0, x1: 8, y1: 8, upem: 8)
        let logicalW = 16
        let logicalH = 16
        let pen = SIMD2<Float>(4.0 * 3.0, 12.0)

        for mode: UInt32 in [10, 11, 12] {
            let fill = OutlineFillParams(
                record: glyph.record, scale: 1, pen: pen, coverage: mode, subpixel2D: Self.pentileDiamond
            )
            let mask = OutlineMaskFiller.fillMask(
                store: store, fill: fill, atX: 0, atY: 0, width: UInt32(logicalW * 3), height: UInt32(logicalH)
            )

            // On a pure horizontal edge (y=4, x=8), offsetX has no effect, so R == B, while Green's
            // sharper aperture (ry=0.50 vs R/B ry=0.65) stays tighter (less bleed outside at y=3,
            // higher contrast inside at y=4 -> sharper step).
            let topOut = rgbAt(mask, logicalWidth: logicalW, x: 8, y: 3)
            let topIn = rgbAt(mask, logicalWidth: logicalW, x: 8, y: 4)
            #expect(topOut.r == topOut.b && topIn.r == topIn.b)
            #expect(topOut.g < topOut.r, "PenTile mode \(mode) outside horizontal edge: G (\(topOut.g)) must bleed less than R/B (\(topOut.r))")
            #expect(topIn.g > topIn.r, "PenTile mode \(mode) inside horizontal edge: G (\(topIn.g)) must reach higher contrast than R/B (\(topIn.r))")
            #expect(Int(topIn.g) - Int(topOut.g) > Int(topIn.r) - Int(topOut.r),
                    "PenTile mode \(mode) Green edge step must be sharper than R/B")
        }

        // Also check horizontal edge slope across a fine vertical scan: G slope > R/B slope.
        var maxSlopeG: Float = 0
        var maxSlopeR: Float = 0
        var maxSlopeB: Float = 0
        var prev = OutlineCover.subpixel2DCoverageRGB(
            store: store, record: glyph.record, local: SIMD2(-1.5, 4.0), scale: 1,
            coverage: 10, subpixel2D: Self.pentileDiamond
        )
        for step in 1...60 {
            let x = -1.5 + Float(step) * 0.05
            let cur = OutlineCover.subpixel2DCoverageRGB(
                store: store, record: glyph.record, local: SIMD2(x, 4.0), scale: 1,
                coverage: 10, subpixel2D: Self.pentileDiamond
            )
            maxSlopeR = max(maxSlopeR, abs(cur.x - prev.x))
            maxSlopeG = max(maxSlopeG, abs(cur.y - prev.y))
            maxSlopeB = max(maxSlopeB, abs(cur.z - prev.z))
            prev = cur
        }
        #expect(maxSlopeG > maxSlopeR && maxSlopeG > maxSlopeB,
                "PenTile horizontal ramp: Green slope (\(maxSlopeG)) must exceed low-pass R (\(maxSlopeR)) and B (\(maxSlopeB))")

        // Direct screen-space checkerboardParityFlip swaps R <-> B on odd pixels while leaving G invariant.
        let even = OutlineCover.subpixel2DCoverageRGB(
            store: store, record: glyph.record, local: SIMD2(0.15, 4.0), scale: 1,
            coverage: 11, subpixel2D: Self.pentileDiamond, checkerboardParityFlip: false
        )
        let odd = OutlineCover.subpixel2DCoverageRGB(
            store: store, record: glyph.record, local: SIMD2(0.15, 4.0), scale: 1,
            coverage: 11, subpixel2D: Self.pentileDiamond, checkerboardParityFlip: true
        )
        #expect(even.x != even.z)
        #expect(abs(even.y - odd.y) < 1e-6)
        #expect(abs(even.x - odd.z) < 1e-6 && abs(even.z - odd.x) < 1e-6)
    }

    // MARK: - 7. 1-Lane, 4-Lane SIMD, Scalar Parity, Non-3-Aligned Atlas Offsets, and Row Sharing

    @Test("1-lane, 4-lane SIMD, fillMask, fillShared, and scalar subpixel2DCoverage match across non-3-aligned atlas offsets")
    func lanesScalarAndNonAlignedAtlasParity() throws {
        let store = OutlineStore()
        let curved = try makeCurvedOutline(in: store)
        let logicalW = 14
        let logicalH = 13
        let w = UInt32(logicalW * 3)
        let h = UInt32(logicalH)
        let pen = SIMD2<Float>(1.25 * 3.0, 11.45)

        let testGeoms: [(String, OutlineSubpixel2D)] = [
            ("qdOled", Self.qdOledTriangular),
            ("sStripe", Self.sStripeRgb),
            ("largeBlue", Self.largeBlueRgb),
            ("woledRwbg", Self.woledRwbg),
            ("pentile", Self.pentileDiamond),
            ("custom2D", Self.custom2D),
        ]

        for (name, geom) in testGeoms {
            for coverage: UInt32 in [10, 11, 12] {
                let fill = OutlineFillParams(
                    record: curved.record, scale: 1, radius: 0.05, pen: pen, coverage: coverage, subpixel2D: geom
                )
                let baseline = OutlineMaskFiller.fillMask(store: store, fill: fill, atX: 0, atY: 0, width: w, height: h)

                // Verify non-3-aligned atlas destinations (atX = 1, 2, 17) produce bit-identical masks.
                for (atX, atY): (UInt32, UInt32) in [(0, 0), (1, 0), (2, 5), (17, 29)] {
                    let queued = [QueuedOutlineFill(rect: SIMD4(atX, atY, w, h), fill: fill)]
                    var outF1: [[UInt8]] = [[]]
                    var outF4: [[UInt8]] = [[]]
                    var censusF1: OutlineFillCensus? = OutlineFillCensus()
                    var censusF4: OutlineFillCensus? = OutlineFillCensus()
                    OutlineMaskFiller.fillShared(Float.self, store: store, fills: queued, group: [0], outs: &outF1, census: &censusF1)
                    OutlineMaskFiller.fillShared(OutlineF4.self, store: store, fills: queued, group: [0], outs: &outF4, census: &censusF4)
                    let direct = OutlineMaskFiller.fillMask(store: store, fill: fill, atX: atX, atY: atY, width: w, height: h)

                    #expect(outF1[0] == outF4[0], "\(name) mode \(coverage) F1 != F4 at (\(atX),\(atY))")
                    #expect(outF4[0] == direct, "\(name) mode \(coverage) fillShared != fillMask at (\(atX),\(atY))")
                    #expect(direct == baseline, "\(name) mode \(coverage) atlas offset (\(atX),\(atY)) shifted channel phase!")
                    #expect(censusF4?.texels == UInt64(w) * UInt64(h))
                }

                // Compare every texel against scalar OutlineCover.subpixel2DCoverage (<= 1 LSB).
                let penLogicalX = pen.x / 3.0
                var maxDiff = 0
                for row in 0..<logicalH {
                    let localY = pen.y - (Float(row) + 0.5)
                    for col in 0..<Int(w) {
                        let chIdx = col % 3
                        let localX = (Float(col / 3) + 0.5) - penLogicalX
                        let cov = OutlineCover.subpixel2DCoverage(
                            store: store,
                            record: curved.record,
                            local: SIMD2(localX, localY),
                            scale: 1,
                            radius: 0.05,
                            coverage: coverage,
                            subpixel2D: geom,
                            channel: chIdx
                        )
                        let refByte = UInt8(clamping: Int((cov * 255.0).rounded(.toNearestOrEven)))
                        let actualByte = baseline[row * Int(w) + col]
                        maxDiff = max(maxDiff, abs(Int(refByte) - Int(actualByte)))
                    }
                }
                #expect(maxDiff <= 1, "\(name) mode \(coverage) scalar vs SIMD maxDiff=\(maxDiff)")
            }
        }
    }

    @Test("shareRows separates distinct subpixel2D geometries and shares row tables across identical 2D fills")
    func shareRowsSeparatesAndShares2D() throws {
        let store = OutlineStore()
        let curved = try makeCurvedOutline(in: store)
        let w: UInt32 = 42
        let h: UInt32 = 13

        let fA1 = OutlineFillParams(record: curved.record, scale: 1, pen: SIMD2(3.75, 11.45), coverage: 11, subpixel2D: Self.qdOledTriangular)
        let fA2 = OutlineFillParams(record: curved.record, scale: 1, pen: SIMD2(5.10, 11.45), coverage: 11, subpixel2D: Self.qdOledTriangular)
        let fB = OutlineFillParams(record: curved.record, scale: 1, pen: SIMD2(3.75, 11.45), coverage: 11, subpixel2D: Self.sStripeRgb)
        let fills = [
            QueuedOutlineFill(rect: SIMD4(1, 2, w, h), fill: fA1),
            QueuedOutlineFill(rect: SIMD4(50, 2, w, h), fill: fA2),
            QueuedOutlineFill(rect: SIMD4(100, 2, w, h), fill: fB),
        ]

        let groups = OutlineMaskFiller.shareRows(fills)
        #expect(groups.count == 2)
        let sharedGroup = try #require(groups.first(where: { $0.count == 2 }))
        #expect(Set(sharedGroup) == Set([0, 1]))

        var outs = [[UInt8]](repeating: [], count: 2)
        var census: OutlineFillCensus? = OutlineFillCensus()
        OutlineMaskFiller.fillShared(OutlineF4.self, store: store, fills: fills, group: sharedGroup, outs: &outs, census: &census)
        // Both fills in the shared group must reuse a single built row table set (rowSets == 1).
        #expect(census?.rowSets == 1)
        #expect(outs[0] == OutlineMaskFiller.fillMask(store: store, fill: fA1, atX: 1, atY: 2, width: w, height: h))
        #expect(outs[1] == OutlineMaskFiller.fillMask(store: store, fill: fA2, atX: 50, atY: 2, width: w, height: h))
        #expect(outs[0] != outs[1])
    }

    // MARK: - 8. Multi-Glyph Composite DesktopOutlineTile (Modes 10, 11, 12)

    @Test("Multi-glyph composite DesktopOutlineTile with modes 10, 11, 12 matches per-glyph subpixel2DCoverage within <= 1 LSB")
    func multiGlyphCompositeDesktopOutlineTile2D() throws {
        // Verify coverage classification predicates.
        for mode: UInt32 in [10, 11, 12] {
            #expect(DesktopOutlineTile.isLCDCoverage(mode))
            #expect(DesktopOutlineTile.isHorizontalLCDCoverage(mode))
            #expect(!DesktopOutlineTile.isVerticalLCDCoverage(mode))
            #expect(DesktopOutlineTile.is2DSubpixelCoverage(mode))
        }
        for mode: UInt32 in [0, 1, 2, 3, 5, 6, 7, 8, 9] {
            #expect(!DesktopOutlineTile.is2DSubpixelCoverage(mode))
        }

        let store = OutlineStore()
        let curved = try makeCurvedOutline(in: store, key: 10)
        let box = try makeBoxOutline(in: store, key: 11, x0: 0, y0: 0, x1: 4.5, y1: 6.5, upem: 10)

        let logicalW = 24
        let logicalH = 16
        let packedW = logicalW * 3

        let g1 = TextOutlineGlyph(
            rect: SIMD4(2, 2, 11, 11),
            outline: GlyphOutline(pen: SIMD2(2.35, 13.25), scale: 1, zoom: 1, record: curved.record)
        )
        let g2 = TextOutlineGlyph(
            rect: SIMD4(9, 4, 6, 8),
            outline: GlyphOutline(pen: SIMD2(9.6, 11.4), scale: 1, zoom: 1, record: box.record)
        )
        let g3 = TextOutlineGlyph(
            rect: SIMD4(16, 3, 6, 8),
            outline: GlyphOutline(pen: SIMD2(16.2, 10.7), scale: 1, zoom: 1, record: box.record)
        )
        let group = TextOutlineGroup(
            size: SIMD2(Float(logicalW), Float(logicalH)),
            glyphs: [g1, g2, g3],
            smoothing: .windfoil,
            generation: store.generation
        )

        for (geomName, geom) in [("qdOled", Self.qdOledTriangular), ("sStripe", Self.sStripeRgb), ("custom2D", Self.custom2D)] {
            for mode: UInt32 in [10, 11, 12] {
                let tile = try #require(DesktopOutlineTile(
                    group: group,
                    logicalWidth: logicalW,
                    logicalHeight: logicalH,
                    lcdCoverage: mode,
                    subpixel2D: geom
                ))
                #expect(tile.hasLCD)
                #expect(tile.has2DSubpixel)
                #expect(tile.horizontalScale == 3 && tile.verticalScale == 1)
                #expect(tile.subpixel2D == geom)
                #expect(tile.components.count == 3)
                #expect(tile.components.allSatisfy { $0.fill.coverage == mode && $0.fill.subpixel2D == geom })

                let fill = try #require(store.fill(for: tile))
                #expect(fill.coverage == 4)
                #expect(fill.subpixel2D == geom)

                // Fill at a non-3-aligned atlas coordinate via QueuedOutlineFill.mask(in:).
                let queued = QueuedOutlineFill(rect: SIMD4(7, 5, UInt32(packedW), UInt32(logicalH)), fill: fill)
                let mask = queued.mask(in: store)
                #expect(mask.count == packedW * logicalH)

                // Reference per-glyph scalar evaluation with identical component crop & byte-rounded source-over.
                var ref = [UInt8](repeating: 0, count: packedW * logicalH)
                var overlapCount = 0
                for part in tile.components {
                    let r = part.rect
                    let tilePenX = part.fill.pen.x + Float(r.x)
                    let tilePenY = part.fill.pen.y + Float(r.y)
                    let penLogicalX = tilePenX / 3.0
                    for row in 0..<r.w {
                        let tileRow = r.y + row
                        let localY = tilePenY - (Float(tileRow) + 0.5)
                        for col in 0..<r.z {
                            let tileCol = r.x + col
                            let chIdx = tileCol % 3
                            let localX = (Float(tileCol / 3) + 0.5) - penLogicalX
                            let cov = OutlineCover.subpixel2DCoverage(
                                store: store,
                                record: part.fill.record,
                                hint: part.fill.hint,
                                local: SIMD2(localX, localY),
                                scale: part.fill.scale,
                                radius: part.fill.radius,
                                coverage: mode,
                                subpixel2D: geom,
                                channel: chIdx
                            )
                            let srcByte = Int(UInt8(clamping: Int((cov * 255.0).rounded(.toNearestOrEven))))
                            if srcByte != 0 {
                                let dstIdx = tileRow * packedW + tileCol
                                let prev = Int(ref[dstIdx])
                                if prev > 0 && prev < 255 && srcByte < 255 { overlapCount += 1 }
                                ref[dstIdx] = UInt8(srcByte + (prev * (255 - srcByte) + 127) / 255)
                            }
                        }
                    }
                }
                #expect(overlapCount > 0, "Expected translucent overlap between g1 and g2")

                var maxDiff = 0
                for i in 0..<mask.count {
                    maxDiff = max(maxDiff, abs(Int(mask[i]) - Int(ref[i])))
                }
                #expect(maxDiff <= 1, "\(geomName) mode \(mode) composite tile maxDiff=\(maxDiff)")

                // Verify coveredRows matches exact non-zero ink rows across logical column slices.
                for slice in [0..<logicalW, 2..<12, 9..<15, 16..<22, 0..<1] {
                    let occupied = (0..<logicalH).filter { row in
                        let start = row * packedW + slice.lowerBound * 3
                        let end = row * packedW + slice.upperBound * 3
                        return mask[start..<end].contains { $0 != 0 }
                    }
                    let expectedRows = occupied.first.map { $0..<(occupied.last! + 1) }
                    #expect(tile.coveredRows(columns: slice, store: store) == expectedRows,
                            "\(geomName) mode \(mode) coveredRows mismatch for \(slice)")
                }
            }
        }
    }

    // MARK: - 9. (1, 1) FIR BBox Padding Prevents Tail Clipping on All 4 Edges

    @Test("(1, 1) FIR bbox padding for modes 10, 11, 12 prevents tail clipping on left, right, top, and bottom edges")
    func firPaddingPrevents4SideTailClipping() throws {
        // Existing modes 0..9 unchanged; modes 10, 11, 12 return (1, 1).
        #expect(GlyphOutline.firPadding(forCoverage: 0) == (0, 0))
        #expect(GlyphOutline.firPadding(forCoverage: 3) == (0, 0))
        #expect(GlyphOutline.firPadding(forCoverage: 5) == (1, 0))
        #expect(GlyphOutline.firPadding(forCoverage: 6) == (1, 0))
        #expect(GlyphOutline.firPadding(forCoverage: 7) == (0, 0))
        #expect(GlyphOutline.firPadding(forCoverage: 8) == (0, 1))
        #expect(GlyphOutline.firPadding(forCoverage: 9) == (0, 1))
        #expect(GlyphOutline.firPadding(forCoverage: 10) == (1, 1))
        #expect(GlyphOutline.firPadding(forCoverage: 11) == (1, 1))
        #expect(GlyphOutline.firPadding(forCoverage: 12) == (1, 1))

        let store = OutlineStore()
        let glyph = try makeBoxOutline(in: store, x0: 0, y0: 0, x1: 4, y1: 4, upem: 4)
        let outline = GlyphOutline(pen: SIMD2(10, 10), scale: 1, zoom: 1, record: glyph.record, coverage: 11)
        let bbox = SIMD4<Float>(0, 0, 4, 4)

        let unpadded = outline.rect(bbox: bbox)
        let pad = GlyphOutline.firPadding(forCoverage: outline.coverage)
        let padded = outline.rect(bbox: bbox, padX: pad.padX, padY: pad.padY)
        #expect(padded.x == unpadded.x - 1)
        #expect(padded.y == unpadded.y - 1)
        #expect(padded.z == unpadded.z + 2)
        #expect(padded.w == unpadded.w + 2)

        // Compare an unpadded 6x6 logical rect (1-px default margin around a 4x4 box -> box at [1, 5] x [1, 5])
        // vs a (1, 1)-padded 8x8 logical rect (2-px margin -> box at [2, 6] x [2, 6]) with mode 11 + QD-OLED
        // (max outer reach = |offset| + 1.35 * radius = 0.25*0.85 + 1.35*0.58 = 0.9955 px, plus PenTile 0.70*1.35 = 0.945 px).
        // With a sharp box at [1, 5], pixels at index 0 (distance 0.5 px outside) have substantial non-zero outer tail!
        // With (1, 1) padding (box at [2, 6] on an 8x8 canvas), all 4 outer border pixels (row 0, row 7, col 0, col 7)
        // cleanly reach 0 while all 4 inner halo bands (row 1, row 6, col 1, col 6) preserve the complete tail!
        let largeReachGeom = OutlineSubpixel2D(
            red: SIMD4<Float>(-0.375, 0.25, 0.70, 0.70),
            green: SIMD4<Float>(0.0, -0.25, 0.70, 0.70),
            blue: SIMD4<Float>(0.375, 0.25, 0.70, 0.70),
            strength: 1.0
        )
        let unpaddedFill = OutlineFillParams(
            record: glyph.record, scale: 1, pen: SIMD2(1.0 * 3.0, 5.0), coverage: 11, subpixel2D: largeReachGeom
        )
        let unpaddedMask = OutlineMaskFiller.fillMask(store: store, fill: unpaddedFill, atX: 0, atY: 0, width: 6 * 3, height: 6)
        // On the unpadded 6x6 canvas, all 4 borders still carry non-zero tail energy (meaning outer tails get clipped!).
        let unpaddedLeft = rgbAt(unpaddedMask, logicalWidth: 6, x: 0, y: 3)
        let unpaddedRight = rgbAt(unpaddedMask, logicalWidth: 6, x: 5, y: 3)
        let unpaddedTop = rgbAt(unpaddedMask, logicalWidth: 6, x: 3, y: 0)
        let unpaddedBottom = rgbAt(unpaddedMask, logicalWidth: 6, x: 3, y: 5)
        #expect(unpaddedLeft.b > 0 && unpaddedRight.r > 0 && unpaddedTop.r > 0 && unpaddedBottom.g > 0)

        let paddedFill = OutlineFillParams(
            record: glyph.record, scale: 1, pen: SIMD2(2.0 * 3.0, 6.0), coverage: 11, subpixel2D: largeReachGeom
        )
        let paddedMask = OutlineMaskFiller.fillMask(store: store, fill: paddedFill, atX: 0, atY: 0, width: 8 * 3, height: 8)
        // Padded 8x8 canvas captures all 4 tails cleanly inside the border ring (1, 6) and tapers to 0 at the outer ring (0, 7).
        #expect(rgbAt(paddedMask, logicalWidth: 8, x: 1, y: 4).b > 0)
        #expect(rgbAt(paddedMask, logicalWidth: 8, x: 6, y: 4).r > 0)
        #expect(rgbAt(paddedMask, logicalWidth: 8, x: 4, y: 1).r > 0)
        #expect(rgbAt(paddedMask, logicalWidth: 8, x: 4, y: 6).g > 0)

        for i in 0..<8 {
            #expect(rgbAt(paddedMask, logicalWidth: 8, x: i, y: 0) == (0, 0, 0), "Top outer border clipped at x=\(i)")
            #expect(rgbAt(paddedMask, logicalWidth: 8, x: i, y: 7) == (0, 0, 0), "Bottom outer border clipped at x=\(i)")
            #expect(rgbAt(paddedMask, logicalWidth: 8, x: 0, y: i) == (0, 0, 0), "Left outer border clipped at y=\(i)")
            #expect(rgbAt(paddedMask, logicalWidth: 8, x: 7, y: i) == (0, 0, 0), "Right outer border clipped at y=\(i)")
        }
    }

    // MARK: - 10. Strength Clamping, Minimum Radius Clamp & Zoom Scaling

    @Test("OutlineSubpixel2D clamps strength to [0, 1], filter radii >= 0.05, and scales pxStep with halfWidth")
    func clampingAndZoomScaling() throws {
        let clampedHi = OutlineSubpixel2D(
            red: SIMD4<Float>(-0.25, 0, 0.5, 0.5),
            green: SIMD4<Float>(0, 0, 0.5, 0.5),
            blue: SIMD4<Float>(0.25, 0, 0.5, 0.5),
            strength: 2.5
        )
        let clampedLo = OutlineSubpixel2D(
            red: SIMD4<Float>(-0.25, 0, 0.5, 0.5),
            green: SIMD4<Float>(0, 0, 0.5, 0.5),
            blue: SIMD4<Float>(0.25, 0, 0.5, 0.5),
            strength: -1.0
        )
        let clampedNaN = OutlineSubpixel2D(
            red: SIMD4<Float>(-0.25, 0, 0.5, 0.5),
            green: SIMD4<Float>(0, 0, 0.5, 0.5),
            blue: SIMD4<Float>(0.25, 0, 0.5, 0.5),
            strength: .nan
        )
        #expect(clampedHi.strength == 1.0)
        #expect(clampedLo.strength == 0.0)
        #expect(clampedNaN.strength == 0.0)

        let store = OutlineStore()
        let glyph = try makeBoxOutline(in: store, x0: 0, y0: 0, x1: 6, y1: 6, upem: 6)

        // Post-init mutated out-of-range strength and tiny radii (< 0.05) remain safe and finite.
        var tiny = OutlineSubpixel2D(
            red: SIMD4<Float>(-0.25, 0, 0.0, -2.0),
            green: SIMD4<Float>(0, 0, 0.01, 0.01),
            blue: SIMD4<Float>(0.25, 0, 0.05, 0.05),
            strength: 1.0
        )
        tiny.strength = 5.0
        let covTiny = OutlineCover.subpixel2DCoverageRGB(
            store: store, record: glyph.record, local: SIMD2(3.0, 3.0), scale: 1,
            coverage: 10, subpixel2D: tiny
        )
        #expect(covTiny == SIMD3<Float>(1, 1, 1))

        // Zoom scaling: evaluating with halfWidth = 0.25 (z = 2) halves pxStep (= 0.5) so offsets and
        // filter radii scale identically to doubling outline coordinates at z = 1!
        let cZoom2 = OutlineCover.subpixel2DCoverageRGB(
            store: store, record: glyph.record, local: SIMD2(0.1, 3.0), scale: 1,
            halfWidth: 0.25, coverage: 11, subpixel2D: Self.qdOledTriangular
        )
        let cScale2 = OutlineCover.subpixel2DCoverageRGB(
            store: store, record: glyph.record, local: SIMD2(0.2, 6.0), scale: 2,
            halfWidth: 0.5, coverage: 11, subpixel2D: Self.qdOledTriangular
        )
        #expect(abs(cZoom2.x - cScale2.x) < 1e-5)
        #expect(abs(cZoom2.y - cScale2.y) < 1e-5)
        #expect(abs(cZoom2.z - cScale2.z) < 1e-5)
    }
}

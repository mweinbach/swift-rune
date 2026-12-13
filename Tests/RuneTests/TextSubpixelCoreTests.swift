import Foundation
import Testing
@testable import Rune

@Suite("Text Subpixel & OLED Core (Wave 1)")
struct TextSubpixelCoreTests {
    // MARK: - Helpers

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
            throw TestFailure("Expected non-empty outline")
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

    private struct TestFailure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    // MARK: - 1. OutlineFill: 5-Tap FIR, Box3, Horizontal & Vertical 3x Packing

    @Test("Solid interior energy conservation (== 255) across grayscale, box3, fir5, light5 horizontal and vertical modes")
    func solidInteriorEnergyConservation() throws {
        let store = OutlineStore()
        // Large 12x12 solid box in design coords (scale = 1 => 12x12 logical px).
        let glyph = try makeBoxOutline(in: store, x0: 0, y0: 0, x1: 12, y1: 12, upem: 12)
        let logicalW = 16
        let logicalH = 16
        let basePen = SIMD2<Float>(2.0, 14.0) // box covers logical x in [2, 14], y_down in [2, 14]

        for coverage: UInt32 in [0, 3, 5, 6, 7, 8, 9] {
            let horiz = (coverage == 3 || coverage == 5 || coverage == 6)
            let vert = (coverage == 7 || coverage == 8 || coverage == 9)
            let w = UInt32(horiz ? logicalW * 3 : logicalW)
            let h = UInt32(vert ? logicalH * 3 : logicalH)
            let pen = SIMD2<Float>(horiz ? basePen.x * 3 : basePen.x, vert ? basePen.y * 3 : basePen.y)
            let fill = OutlineFillParams(record: glyph.record, scale: 1, pen: pen, coverage: coverage)
            let mask = OutlineMaskFiller.fillMask(store: store, fill: fill, atX: 0, atY: 0, width: w, height: h)
            #expect(mask.count == Int(w) * Int(h))

            // Deep interior sample at logical (8, 8) must be exactly 255 (full energy conservation).
            let cx = horiz ? 8 * 3 + 1 : 8
            let cy = vert ? 8 * 3 + 1 : 8
            #expect(mask[cy * Int(w) + cx] == 255, "coverage mode \(coverage) interior must be 255")

            // Deep exterior sample at logical (0, 0) must be exactly 0.
            #expect(mask[0] == 0, "coverage mode \(coverage) exterior must be 0")
        }
    }

    @Test("Exact analytical edge profiles and symmetry for box3 vs fir5 vs light5 (horizontal and vertical)")
    func exactEdgeProfilesAndSymmetry() throws {
        let store = OutlineStore()
        // Sharp axis-aligned box: x in [0, 6], y in [0, 6].
        let glyph = try makeBoxOutline(in: store, x0: 0, y0: 0, x1: 6, y1: 6, upem: 6)

        // Horizontal: logical 12x10 canvas, box placed at logical x in [3, 9], y_down in [2, 8].
        // Subpixel columns: left edge sits precisely at packed column 9 (between col 8 and col 9).
        // Right edge sits precisely at packed column 27 (between col 26 and col 27).
        let hW: UInt32 = 36
        let hH: UInt32 = 10
        let hPen = SIMD2<Float>(9.0, 8.0) // packed x = 3 * 3 = 9, y = 8
        let midRow = 5

        let expectedLeftProfiles: [(UInt32, [UInt8])] = [
            // cols 6, 7, 8, 9, 10, 11 relative to edge at col 9:
            // offsets -3, -2, -1, 0, +1, +2
            (3, [0, 0, 85, 170, 255, 255]),
            (5, [0, 8, 85, 170, 247, 255]),
            (6, [0, 28, 85, 170, 227, 255]),
        ]
        for (mode, expected) in expectedLeftProfiles {
            let fill = OutlineFillParams(record: glyph.record, scale: 1, pen: hPen, coverage: mode)
            let mask = OutlineMaskFiller.fillMask(store: store, fill: fill, atX: 0, atY: 0, width: hW, height: hH)
            let slice = (6..<12).map { mask[midRow * Int(hW) + $0] }
            #expect(slice == expected, "Horizontal mode \(mode) left edge mismatch: got \(slice)")

            // Exact mirror symmetry across the box center (col 9..26 mirrors cols 6..11 with cols 29..24).
            let rightMirror = stride(from: 29, through: 24, by: -1).map { mask[midRow * Int(hW) + $0] }
            #expect(rightMirror == expected, "Horizontal mode \(mode) must be symmetric")
        }

        // Verify chromatic defringing ordering at outer tail (col 7 = 2 subpixels outside edge):
        // box3 (0) < fir5 (8) < light5 (28), and at col 10 (2nd subpixel inside): light5 (227) < fir5 (247) < box3 (255).

        // Vertical: logical 10x12 canvas, packed 10x36.
        // Box placed at logical x in [2, 8], y_down in [3, 9] -> packed rows [9, 27).
        let vW: UInt32 = 10
        let vH: UInt32 = 36
        let vPen = SIMD2<Float>(2.0, 27.0) // packed y = 9 * 3 = 27
        let midCol = 5
        let expectedTopProfiles: [(UInt32, [UInt8])] = [
            (7, [0, 0, 85, 170, 255, 255]),
            (8, [0, 8, 85, 170, 247, 255]),
            (9, [0, 28, 85, 170, 227, 255]),
        ]
        for (mode, expected) in expectedTopProfiles {
            let fill = OutlineFillParams(record: glyph.record, scale: 1, pen: vPen, coverage: mode)
            let mask = OutlineMaskFiller.fillMask(store: store, fill: fill, atX: 0, atY: 0, width: vW, height: vH)
            let topSlice = (6..<12).map { mask[$0 * Int(vW) + midCol] }
            #expect(topSlice == expected, "Vertical mode \(mode) top edge mismatch: got \(topSlice)")

            let bottomMirror = stride(from: 29, through: 24, by: -1).map { mask[$0 * Int(vW) + midCol] }
            #expect(bottomMirror == expected, "Vertical mode \(mode) must be symmetric")
        }
    }

    @Test("1-lane, 4-lane, and scalar subpixelCoverage parity across all coverage modes including atX=0, atY=0 and non-zero offsets")
    func lanesAndScalarParityAllModes() throws {
        let store = OutlineStore()
        let curved = try makeCurvedOutline(in: store)

        for coverage: UInt32 in [0, 3, 5, 6, 7, 8, 9] {
            let horiz = (coverage == 3 || coverage == 5 || coverage == 6)
            let vert = (coverage == 7 || coverage == 8 || coverage == 9)
            let w: UInt32 = horiz ? 42 : 14
            let h: UInt32 = vert ? 39 : 13
            let pen = SIMD2<Float>(horiz ? 3.7 : 1.25, vert ? 34.4 : 11.45)

            for (atX, atY): (UInt32, UInt32) in [(0, 0), (17, 29)] {
                let fill = OutlineFillParams(record: curved.record, scale: 1, radius: 0.05, pen: pen, coverage: coverage)
                let queued = [QueuedOutlineFill(rect: SIMD4(atX, atY, w, h), fill: fill)]
                var outF1: [[UInt8]] = [[]]
                var outF4: [[UInt8]] = [[]]
                var censusF1: OutlineFillCensus? = OutlineFillCensus()
                var censusF4: OutlineFillCensus? = OutlineFillCensus()
                OutlineMaskFiller.fillShared(Float.self, store: store, fills: queued, group: [0], outs: &outF1, census: &censusF1)
                OutlineMaskFiller.fillShared(OutlineF4.self, store: store, fills: queued, group: [0], outs: &outF4, census: &censusF4)
                let direct = OutlineMaskFiller.fillMask(store: store, fill: fill, atX: atX, atY: atY, width: w, height: h)

                #expect(outF1[0] == outF4[0], "F1 vs F4 mismatch for coverage \(coverage) at (\(atX), \(atY))")
                #expect(outF4[0] == direct, "fillShared vs fillMask mismatch for coverage \(coverage) at (\(atX), \(atY))")
                #expect(censusF4?.texels == UInt64(w) * UInt64(h))

                // Compare against scalar OutlineCover.subpixelCoverage at every texel.
                let across: Float = horiz ? 3.0 : 1.0
                let down: Float = vert ? 3.0 : 1.0
                let absPenX = Float(atX) + pen.x
                let absPenY = Float(atY) + pen.y
                var maxDiff = 0
                for row in 0..<Int(h) {
                    let ly = (absPenY - (Float(atY) + Float(row) + 0.5)) / down
                    for col in 0..<Int(w) {
                        let lx = (Float(atX) + Float(col) + 0.5 - absPenX) / across
                        let cov = OutlineCover.subpixelCoverage(
                            store: store,
                            record: curved.record,
                            local: SIMD2(lx, ly),
                            scale: 1,
                            radius: 0.05,
                            coverage: coverage
                        )
                        let refByte = UInt8(clamping: Int((cov * 255.0).rounded(.toNearestOrEven)))
                        let actualByte = direct[row * Int(w) + col]
                        maxDiff = max(maxDiff, abs(Int(refByte) - Int(actualByte)))
                    }
                }
                #expect(maxDiff <= 1, "Scalar vs SIMD maxDiff=\(maxDiff) for coverage \(coverage) at (\(atX), \(atY))")
            }
        }
    }

    @Test("FIR +1 px bbox padding prevents clipping of 5-tap filter tails at glyph mask edges")
    func firPaddingPreventsTailClipping() throws {
        #expect(GlyphOutline.firPadding(forCoverage: 0) == (0, 0))
        #expect(GlyphOutline.firPadding(forCoverage: 3) == (0, 0))
        #expect(GlyphOutline.firPadding(forCoverage: 5) == (1, 0))
        #expect(GlyphOutline.firPadding(forCoverage: 6) == (1, 0))
        #expect(GlyphOutline.firPadding(forCoverage: 7) == (0, 0))
        #expect(GlyphOutline.firPadding(forCoverage: 8) == (0, 1))
        #expect(GlyphOutline.firPadding(forCoverage: 9) == (0, 1))

        let store = OutlineStore()
        let glyph = try makeBoxOutline(in: store, x0: 0, y0: 0, x1: 4, y1: 4, upem: 4)
        let outline = GlyphOutline(pen: SIMD2(10, 10), scale: 1, zoom: 1, record: glyph.record, coverage: 6)
        let bbox = SIMD4<Float>(0, 0, 4, 4)

        let unpadded = outline.rect(bbox: bbox)
        let pad = GlyphOutline.firPadding(forCoverage: outline.coverage)
        let padded = outline.rect(bbox: bbox, padX: pad.padX, padY: pad.padY)

        // Default unpadded rect leaves width 6 (margin 1), padded widens X by 2 (1 px each side) and keeps Y unchanged.
        #expect(padded.x == unpadded.x - 1)
        #expect(padded.z == unpadded.z + 2)
        #expect(padded.y == unpadded.y)
        #expect(padded.w == unpadded.w)

        // Tight unpadded box (exact 4x4 logical, 12x4 packed) clips light5 outer tail (28),
        // whereas +1 px padded box (6x4 logical, 18x4 packed) captures the complete 28-value tail cleanly!
        let tightFill = OutlineFillParams(record: glyph.record, scale: 1, pen: SIMD2(0, 4), coverage: 6)
        let tightMask = OutlineMaskFiller.fillMask(store: store, fill: tightFill, atX: 0, atY: 0, width: 12, height: 4)
        #expect(tightMask[1 * 12 + 0] == 170) // edge already right at texel 0 -> outside tails are clipped!

        let paddedFill = OutlineFillParams(record: glyph.record, scale: 1, pen: SIMD2(3, 4), coverage: 6)
        let paddedMask = OutlineMaskFiller.fillMask(store: store, fill: paddedFill, atX: 0, atY: 0, width: 18, height: 4)
        #expect(paddedMask[1 * 18 + 0] == 0)   // leftmost texel reaches zero cleanly (no clipping)
        #expect(paddedMask[1 * 18 + 1] == 28)  // full outer FIR tap preserved
        #expect(paddedMask[1 * 18 + 2] == 85)
        #expect(paddedMask[1 * 18 + 15] == 85)
        #expect(paddedMask[1 * 18 + 16] == 28) // right outer FIR tap preserved
        #expect(paddedMask[1 * 18 + 17] == 0)  // rightmost texel reaches zero cleanly
    }

    // MARK: - 2. OutlineRaster: OLED Stem Darkening & Apple Halation Compensation

    @Test("OLED stem darkening is zero for bright ink, smooth and bounded for small dark ink, and tapers to zero at >= 32 ppem")
    func oledStemDarkeningCurve() {
        // Bright ink on dark OLED (luma >= 0.5) must NEVER thicken (prevents halation/blooming).
        for ppem: Float in [8, 10, 12, 14, 16, 20, 24, 32, 48] {
            for luma: Double in [0.5, 0.65, 0.85, 1.0] {
                #expect(OutlineDilation.oledRadius(ppem: ppem, inkLinearLuma: luma, scale: 1.0) == 0)
                #expect(OutlineDilation.oledRadius(ppem: ppem, inkLinearLuma: luma, scale: 2.0) == 0)
            }
        }

        // Disabled flag always returns 0.
        #expect(OutlineDilation.oledRadius(ppem: 12, inkLinearLuma: 0.0, scale: 1.0, enabled: false) == 0)

        // Dark ink on bright OLED at small UI sizes (12-16 ppem, 1x scale) produces modest stem darkening.
        let r12 = OutlineDilation.oledRadius(ppem: 12, inkLinearLuma: 0.0, scale: 1.0)
        let r14 = OutlineDilation.oledRadius(ppem: 14, inkLinearLuma: 0.0, scale: 1.0)
        let r16 = OutlineDilation.oledRadius(ppem: 16, inkLinearLuma: 0.0, scale: 1.0)
        #expect(r12 >= 0.08 && r12 <= OutlineDilation.maxOLEDRadius)
        #expect(r14 >= 0.08 && r14 <= OutlineDilation.maxOLEDRadius)
        #expect(r16 >= 0.08 && r16 <= OutlineDilation.maxOLEDRadius)

        // Monotonically tapers as ppem grows from 16 -> 32 and reaches exactly 0 at >= 32 ppem.
        let r20 = OutlineDilation.oledRadius(ppem: 20, inkLinearLuma: 0.0, scale: 1.0)
        let r26 = OutlineDilation.oledRadius(ppem: 26, inkLinearLuma: 0.0, scale: 1.0)
        let r32 = OutlineDilation.oledRadius(ppem: 32, inkLinearLuma: 0.0, scale: 1.0)
        let r48 = OutlineDilation.oledRadius(ppem: 48, inkLinearLuma: 0.0, scale: 1.0)
        #expect(r16 > r20 && r20 > r26 && r26 > r32)
        #expect(r32 == 0 && r48 == 0)

        // Monotonically decreases as ink becomes lighter toward 0.5.
        let rDark = OutlineDilation.oledRadius(ppem: 14, inkLinearLuma: 0.0, scale: 1.0)
        let rMid = OutlineDilation.oledRadius(ppem: 14, inkLinearLuma: 0.25, scale: 1.0)
        let rNearHalf = OutlineDilation.oledRadius(ppem: 14, inkLinearLuma: 0.45, scale: 1.0)
        #expect(rDark > rMid && rMid > rNearHalf && rNearHalf > 0)

        // HiDPI scale reduces dilation relative to 1x.
        let rHiDPI = OutlineDilation.oledRadius(ppem: 14, inkLinearLuma: 0.0, scale: 2.0)
        #expect(rHiDPI > 0 && rHiDPI < r14)

        // Apple dilation OLED halation compensation removes macOS's aggressive 2.7x bright-ink thickening.
        let normalBright = OutlineDilation.appleDilation(ppem: 14, inkBucket: 7, ttHinted: false, oledHalationCompensation: false)
        let oledBright = OutlineDilation.appleDilation(ppem: 14, inkBucket: 7, ttHinted: false, oledHalationCompensation: true)
        #expect(normalBright > 0.2)
        #expect(oledBright == 0)

        let normalClassicBright = OutlineDilation.appleClassicRadius(ppem: 14, inkBucket: 7, oledHalationCompensation: false)
        let oledClassicBright = OutlineDilation.appleClassicRadius(ppem: 14, inkBucket: 7, oledHalationCompensation: true)
        #expect(normalClassicBright > 0.2)
        #expect(oledClassicBright == 0)
    }

    // MARK: - 3. DesktopOutlineTile: Preserves LCD Coverage & Packed LCD Tiles

    @Test("A moving Windfoil glyph keeps its outline while the horizontal stripe order flips")
    func movingWindfoilBGRMatchesRGBGeometry() throws {
        let store = OutlineStore()
        let glyph = try makeBoxOutline(in: store, x0: 0, y0: 0, x1: 6, y1: 6, upem: 6)
        let outline = GlyphOutline(pen: SIMD2(1, 7), scale: 1, zoom: 1, record: glyph.record, coverage: 2)
        let item = TextOutlineGlyph(rect: SIMD4(0, 0, 8, 8), outline: outline)
        let group = TextOutlineGroup(
            size: SIMD2(8, 8), glyphs: [item], smoothing: .windfoilRgb, generation: store.generation
        )
        func moved(_ layout: DisplaySubpixelLayout) throws -> RenderInstance {
            var instances: [RenderInstance] = []
            var marks: [UInt32] = []
            let rendered = group.appendInstances(
                into: &instances, marks: &marks, rect: SIMD4(4, 20, 10, 10), ink: SIMD4(repeating: 1),
                gamma: 1, subpixelLayout: layout, lcdFilter: .fir5, clip: SIMD4(0, 0, 40, 40), fade: .zero
            )
            try #require(rendered && marks == [0] && instances.count == 1)
            return instances[0]
        }
        let rgb = try moved(.rgb)
        let bgr = try moved(.bgr)
        #expect(rgb.border.w == 2 && bgr.border.w == 4)
        #expect(rgb.uv.x == DisplaySubpixelLayout.rgb.abiCode)
        #expect(bgr.uv.x == DisplaySubpixelLayout.bgr.abiCode)
        #expect(bgr.uv.y == rgb.uv.y && bgr.uv.y == LcdFilterMode.fir5.abiCode)
        #expect(bgr.rect == rgb.rect && bgr.radii == rgb.radii && bgr.fill == rgb.fill)
        #expect(bgr.border.x == rgb.border.x && bgr.border.y == rgb.border.y && bgr.border.z == rgb.border.z)
        #expect(try moved(.vbgr).border.w == 2)
        #expect(try moved(.none).border.w == 0)
        // CPU tile groups keep their separate tag space when the moving outline is cached.
        let tile = try #require(DesktopOutlineTile(group: group, width: 8, height: 8))
        #expect(tile.components.first?.fill.coverage == 2)
    }

    @Test("DesktopOutlineTile preserves coverage == 2 and LCD modes without stripping to grayscale")
    func desktopOutlineTilePreservesLCD() throws {
        let store = OutlineStore()
        let glyph = try makeBoxOutline(in: store, x0: 0, y0: 0, x1: 6, y1: 6, upem: 6)

        for mode: UInt32 in [0, 1, 2, 3, 5, 6, 7, 8, 9] {
            let outline = GlyphOutline(pen: SIMD2(1, 7), scale: 1, zoom: 1, record: glyph.record, coverage: mode)
            let item = TextOutlineGlyph(rect: SIMD4(0, 0, 8, 8), outline: outline)
            let group = TextOutlineGroup(size: SIMD2(8, 8), glyphs: [item], smoothing: .windfoil, generation: store.generation)
            let tile = try #require(DesktopOutlineTile(group: group, width: 8, height: 8))
            #expect(tile.components.first?.fill.coverage == mode)
            #expect(tile.hasLCD == (mode == 2 || mode == 3 || (mode >= 5 && mode <= 9)))
        }
    }

    @Test("DesktopOutlineTile packed LCD builder supports multi-glyph horizontal and vertical FIR tiles and coveredRows")
    func desktopOutlineTilePackedLCD() throws {
        let store = OutlineStore()
        let glyph = try makeBoxOutline(in: store, x0: 0, y0: 0, x1: 4, y1: 4, upem: 4)
        let g1 = TextOutlineGlyph(
            rect: SIMD4(2, 2, 4, 4),
            outline: GlyphOutline(pen: SIMD2(2, 6), scale: 1, zoom: 1, record: glyph.record)
        )
        let g2 = TextOutlineGlyph(
            rect: SIMD4(7, 3, 4, 4),
            outline: GlyphOutline(pen: SIMD2(7, 7), scale: 1, zoom: 1, record: glyph.record)
        )
        let group = TextOutlineGroup(size: SIMD2(13, 9), glyphs: [g1, g2], smoothing: .windfoil, generation: store.generation)

        // Horizontal 5-tap FIR packed tile (39 x 9 texels).
        let hTile = try #require(DesktopOutlineTile(group: group, logicalWidth: 13, logicalHeight: 9, lcdCoverage: 5))
        #expect(hTile.hasLCD)
        #expect(hTile.horizontalScale == 3 && hTile.verticalScale == 1)
        let hFill = try #require(store.fill(for: hTile))
        #expect(hFill.coverage == 4)
        let hMask = OutlineMaskFiller.fillMask(store: store, fill: hFill, atX: 0, atY: 0, width: 39, height: 9)
        #expect(hMask[4 * 39 + 12] == 255) // interior of g1 (logical x=4, y=4 -> packed x=12, y=4)
        #expect(hMask[5 * 39 + 27] == 255) // interior of g2 (logical x=9, y=5 -> packed x=27, y=5)
        #expect(hTile.coveredRows(columns: 2..<6, store: store) == 2..<6)
        #expect(hTile.coveredRows(columns: 7..<11, store: store) == 3..<7)

        // Vertical 5-tap FIR packed tile (13 x 27 texels).
        let vTile = try #require(DesktopOutlineTile(group: group, logicalWidth: 13, logicalHeight: 9, lcdCoverage: 8))
        #expect(vTile.hasLCD)
        #expect(vTile.horizontalScale == 1 && vTile.verticalScale == 3)
        let vFill = try #require(store.fill(for: vTile))
        #expect(vFill.coverage == 4)
        let vMask = OutlineMaskFiller.fillMask(store: store, fill: vFill, atX: 0, atY: 0, width: 13, height: 27)
        #expect(vMask[(4 * 3 + 1) * 13 + 4] == 255) // interior of g1
        #expect(vMask[(5 * 3 + 1) * 13 + 9] == 255) // interior of g2
        // FIR vertical pad can extend ink by 1 logical row above/below sharp edge.
        let vRowsG1 = try #require(vTile.coveredRows(columns: 2..<6, store: store))
        #expect(vRowsG1.lowerBound <= 2 && vRowsG1.upperBound >= 6)
    }

    // MARK: - 4. MaskCache: Horizontal/Vertical LCD, Color, and displayProfileBits

    @Test("MaskCache round-trips grayscale, horizontal LCD, vertical LCD, color, and separates displayProfileBits")
    func maskCacheRoundTripAndProfileBits() throws {
        let stamp: UInt64 = 0x1234_5678_9ABC_DEF0
        let kGray = MaskCache.StableKey(font: 0xAA, glyph: 10, size: 160, displayProfileBits: 0x0000)
        let kHLCD = MaskCache.StableKey(font: 0xAA, glyph: 10, size: 160, displayProfileBits: 0x0105)
        let kVLCD = MaskCache.StableKey(font: 0xAA, glyph: 10, size: 160, displayProfileBits: 0x0208)
        let kColor = MaskCache.StableKey(font: 0xBB, glyph: 20, size: 200, color: true, displayProfileBits: 0x0300)

        let grayBytes: [UInt8] = [0, 128, 255, 64] // 2x2
        let hlcdBytes: [UInt8] = (0..<(2 * 3 * 3)).map { UInt8($0 * 10) } // logical 2x3 -> packed 6x3
        let vlcdBytes: [UInt8] = (0..<(3 * 2 * 3)).map { UInt8(255 - $0 * 10) } // logical 3x2 -> packed 3x6
        let colorBytes: [UInt8] = [255, 128, 64, 255, 10, 20, 30, 255] // 2x1 RGBA

        let eHLCD = try #require(MaskCache.SnapshotEntry.horizontalLCD(
            key: kHLCD, logicalWidth: 2, logicalHeight: 3, left: -1, top: 9, bytes: hlcdBytes
        ))
        let eVLCD = try #require(MaskCache.SnapshotEntry.verticalLCD(
            key: kVLCD, logicalWidth: 3, logicalHeight: 2, left: 0, top: 8, bytes: vlcdBytes
        ))
        // Wrong payload lengths must be rejected by validated LCD constructors.
        #expect(MaskCache.SnapshotEntry.horizontalLCD(key: kHLCD, logicalWidth: 2, logicalHeight: 3, left: 0, top: 0, bytes: [1, 2]) == nil)
        #expect(MaskCache.SnapshotEntry.verticalLCD(key: kVLCD, logicalWidth: 3, logicalHeight: 2, left: 0, top: 0, bytes: [1, 2]) == nil)

        // Invalid verticalLcd without lcd must be skipped during encode.
        let kInvalid = MaskCache.StableKey(font: 0xCC, glyph: 99, size: 100)
        let invalidEntry = MaskCache.SnapshotEntry(
            key: kInvalid, width: 2, height: 6, left: 0, top: 0, lcd: false, verticalLcd: true, color: false,
            bytes: [UInt8](repeating: 1, count: 12)
        )

        let encoded = MaskCache.encode(
            stamp: stamp,
            items: [
                MaskCache.SnapshotEntry(key: kGray, width: 2, height: 2, left: 1, top: 7, bytes: grayBytes),
                eHLCD,
                eVLCD,
                MaskCache.SnapshotEntry(key: kColor, width: 2, height: 1, left: 0, top: 10, color: true, bytes: colorBytes),
                invalidEntry,
            ]
        )
        let decoded = try #require(MaskCache.decode(encoded, stamp: stamp))
        #expect(decoded.count == 4)
        #expect(decoded.hasColor)
        #expect(decoded.entries[kInvalid] == nil)

        let dg = try #require(decoded.entries[kGray])
        #expect(!dg.lcd && !dg.verticalLcd && !dg.color)
        #expect(dg.logicalWidth == 2 && dg.logicalHeight == 2 && dg.byteCount == 4)
        #expect(Array(try #require(decoded.bytes(for: kGray))) == grayBytes)

        let dh = try #require(decoded.entries[kHLCD])
        #expect(dh.lcd && !dh.verticalLcd && !dh.color)
        #expect(dh.width == 6 && dh.height == 3 && dh.logicalWidth == 2 && dh.logicalHeight == 3)
        #expect(Array(try #require(decoded.bytes(for: kHLCD))) == hlcdBytes)

        let dv = try #require(decoded.entries[kVLCD])
        #expect(dv.lcd && dv.verticalLcd && !dv.color)
        #expect(dv.width == 3 && dv.height == 6 && dv.logicalWidth == 3 && dv.logicalHeight == 2)
        #expect(Array(try #require(decoded.bytes(for: kVLCD))) == vlcdBytes)

        let dc = try #require(decoded.entries[kColor])
        #expect(!dc.lcd && !dc.verticalLcd && dc.color && dc.byteCount == 8)
        #expect(Array(try #require(decoded.bytes(for: kColor))) == colorBytes)

        // Tampering bit 31 of height on a non-LCD entry must fail decode.
        let singleGray = MaskCache.encode(
            stamp: stamp,
            items: [MaskCache.SnapshotEntry(key: kGray, width: 2, height: 2, left: 0, top: 0, bytes: grayBytes)]
        )
        var tampered = singleGray
        // Header (24) + key (40) + wl (4) = offset 68 is hl; byte 71 holds bit 31.
        tampered[71] |= 0x80
        #expect(MaskCache.decode(tampered, stamp: stamp) == nil)
        // Legacy zero-profile key must leave bytes 38..39 (file offsets 62..63) zero.
        #expect(singleGray[62] == 0 && singleGray[63] == 0)
    }

    // MARK: - 5. WindowsTextGamma: Default Parity, Parameterized Curves & OLED Mode

    @Test("WindowsTextGamma default static tables preserve exact FNV-1a parity, and parameterized + OLED tables behave monotonically")
    func windowsTextGammaParityAndOLED() {
        func fnv1a(_ bytes: [UInt8]) -> UInt64 {
            var h: UInt64 = 0xcbf2_9ce4_8422_2325
            for b in bytes {
                h ^= UInt64(b)
                h &*= 0x0000_0100_0000_01b3
            }
            return h
        }
        // Pinned hashes from WindowsTextParityTests.skiaTablesMatchPinnedRust.
        let pinned: [UInt64] = [
            0x4c4b_a693_f001_6fdd,
            0x2ed7_19c2_1583_56ab,
            0x7582_aa23_3ba9_3112,
            0x560e_c937_2636_fd51,
            0x1122_2f1e_848b_ea8d,
            0xf79e_9d37_5466_031c,
            0x5f7d_2c76_284c_70a2,
            0xe083_b227_1608_fc7e,
        ]
        #expect(WindowsTextGamma.tables.map(fnv1a) == pinned)

        // Identity check at gamma = 1.0, contrast = 0.0, oledMode = false.
        let identity = WindowsTextGamma.makeTables(gamma: 1.0, contrast: 0.0, oledMode: false)
        #expect(identity.count == 8)
        for bucket in 0..<8 {
            #expect(identity[bucket] == (0..<256).map(UInt8.init))
        }

        // Monotonicity & boundary invariants across representative gamma, contrast, and OLED combos.
        for gamma: Float in [1.0, 1.4, 1.8, 2.2, 2.6] {
            for contrast: Float in [0.0, 0.5, 1.0] {
                for oled in [false, true] {
                    let tables = WindowsTextGamma.tables(gamma: gamma, contrast: contrast, oledMode: oled)
                    #expect(tables.count == 8)
                    for bucket in 0..<8 {
                        let t = tables[bucket]
                        #expect(t.count == 256)
                        #expect(t[0] == 0 && t[255] == 255)
                        for i in 0..<255 {
                            #expect(t[i] <= t[i + 1], "Non-monotonic at g=\(gamma) c=\(contrast) oled=\(oled) b=\(bucket) i=\(i)")
                        }
                    }
                }
            }
        }

        // Higher contrast increases dark-on-light (bucket 0) mid-coverage alpha.
        let lowContrast = WindowsTextGamma.makeTables(gamma: 2.2, contrast: 0.0, oledMode: false)
        let highContrast = WindowsTextGamma.makeTables(gamma: 2.2, contrast: 1.0, oledMode: false)
        #expect(highContrast[0][128] > lowContrast[0][128])

        // OLED mode reduces bright-ink (buckets 5, 6, 7) mid-coverage thickening while keeping dark ink (bucket 0) intact.
        let lcd22 = WindowsTextGamma.makeTables(gamma: 2.2, contrast: 0.5, oledMode: false)
        let oled22 = WindowsTextGamma.makeTables(gamma: 2.2, contrast: 0.5, oledMode: true)
        #expect(oled22[0] == lcd22[0])
        for bucket in 5...7 {
            #expect(oled22[bucket][128] < lcd22[bucket][128], "OLED must reduce bright-ink thickening for bucket \(bucket)")
        }

        // Cache hit returns identical tables for quantized queries.
        let cachedA = WindowsTextGamma.tables(gamma: 1.8, contrast: 0.5, oledMode: true)
        let cachedB = WindowsTextGamma.tables(gamma: 1.8, contrast: 0.5, oledMode: true)
        #expect(cachedA == cachedB)
    }
}

extension TextSubpixelCoreTests {
    @Test func negativeSubphaseMotionIsBitIdenticalAtRest() {
        let rest = TextBoxGeometry.glyphPenY(at: -0.25, glide: 0)
        let moving = TextBoxGeometry.glyphPenY(at: -0.25, glide: -0.05)
        #expect(rest.pixel.bitPattern == 0 && moving.pixel.bitPattern == 0)
        #expect(rest.phase == moving.phase && moving.phase == 0)
        let quarter = TextBoxGeometry.glyphPenY(at: -0.25, glide: -0.25)
        #expect(quarter.pixel == -1 && quarter.phase == 3)
        let direct = PositionedGlyph(rect: SIMD4(0, -0.0, 8, 10), uv: .zero)
        #expect(direct.rect.y.bitPattern == 0)
    }

    @Test func nonfiniteAndVeryLargePensDoNotTrapDuringPhaseQuantization() {
        for x: Float in [.nan, -.infinity, .infinity, .greatestFiniteMagnitude] {
            let classic = TextBoxGeometry.glyphPen(at: x, ppem: 16, glide: x, smoothing: .on)
            let outline = TextBoxGeometry.glyphPen(at: x, ppem: 16, glide: x, smoothing: .directWrite)
            #expect(classic.phase == 0 && outline.phase == 0)
            #expect(classic.pixel.isFinite && outline.pixel.isFinite)
        }
    }
}

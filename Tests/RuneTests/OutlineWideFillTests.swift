import Testing
@testable import Rune

@Suite("Eight-lane Windfoil and channel-ordered LCD masks")
struct OutlineWideFillTests {
    private func sample(_ store: OutlineStore, coverage: UInt32, width: UInt32) throws -> QueuedOutlineFill {
        let result = store.nativeGlyph(.init(font: 1, glyph: 16)) {
            NativeOutlinePath(commands: [
                .moveTo(SIMD2(0.125, 0)), .lineTo(SIMD2(9.75, 1.5)), .lineTo(SIMD2(5, 11)),
                .lineTo(SIMD2(4, 3)), .close
            ], upem: 12)
        }
        guard case .outline(let glyph) = result else { throw MissingOutline() }
        let fill = OutlineFillParams(record: glyph.record, scale: 1, pen: SIMD2(2.375, 12.75), coverage: coverage)
        return .init(rect: [7, 2, width, 14], fill: fill)
    }

    private struct MissingOutline: Error {}

    private func evaluate<L: OutlineCoverageLanes>(
        _ lane: L.Type, store: OutlineStore, jobs: [QueuedOutlineFill]
    ) -> [[UInt8]] {
        var outs = [[UInt8]](repeating: [], count: jobs.count)
        var census: OutlineFillCensus?
        for group in OutlineMaskFiller.shareRows(jobs) {
            var result = [[UInt8]](repeating: [], count: group.count)
            OutlineMaskFiller.fillShared(lane, store: store, fills: jobs, group: group, outs: &result, census: &census)
            for (i, j) in group.enumerated() { outs[Int(j)] = result[i] }
        }
        return outs
    }

    @Test func sharedAndSingleFillsMatchAtOddWidthsAndSubpixelOffsets() throws {
        let store = OutlineStore()
        var jobs: [QueuedOutlineFill] = []
        for coverage: UInt32 in [0, COVERAGE_LCD_RGB, COVERAGE_LCD_BGR, 5, 6, 7, 8, 9, 11] {
            for width: UInt32 in [9, 21, 24, 27, 30, 39, 45, 48] {
                var job = try sample(store, coverage: coverage, width: width)
                job.fill.pen.x += Float(width % 7) * 0.125
                jobs.append(job)
            }
        }
        let wide = evaluate(OutlineF8.self, store: store, jobs: jobs)
        #expect(wide == evaluate(OutlineF4.self, store: store, jobs: jobs))
        #expect(wide == evaluate(Float.self, store: store, jobs: jobs))
        for (job, bytes) in zip(jobs, wide) { #expect(job.mask(in: store) == bytes) }
    }

    @Test func bgrPairsSwapOnlyRedAndBlueAndKeepFIR5Distinct() throws {
        let store = OutlineStore()
        let rgb = try sample(store, coverage: COVERAGE_LCD_RGB, width: 45)
        let bgr = try sample(store, coverage: COVERAGE_LCD_BGR, width: 45)
        let fir = try sample(store, coverage: 5, width: 45)
        #expect(rgb.isLCD && !rgb.isLCDBGR && bgr.isLCD && bgr.isLCDBGR && !fir.isLCDBGR)
        var expected = rgb.mask(in: store)
        SubpixelOrder.swapLCDBGR(&expected)
        #expect(expected != rgb.mask(in: store))
        #expect(expected == bgr.mask(in: store))
        #expect(expected != fir.mask(in: store))
        let encoded = try #require(OutlineFillSet(store: store, fills: [bgr]).encode())
        #expect(Array(encoded.suffix(4)) == [5, 0, 0, 0])
        #expect(OutlineFillSet.decode(encoded)?.fills == [bgr])
        #expect(OutlineFillSet.decode(encoded, legacySwiftCoverage: true)?.fills == [fir])
        let saved = try #require(OutlineFillSet(store: store, fills: [rgb, bgr, fir]).encode())
        #expect(OutlineFillSet.decode(saved)?.fills == [rgb, bgr, fir])
    }

    @Test func settledMasksEvictOnlyOnOverlappingRowsIncludingGutter() {
        var mask = AtlasFillResidency.gpuMask(page: 2, x: 1, y: 20, w: 7, h: 4)
        let other = mask.step(.rowsUploaded(page: 1, y0: 21, y1: 25))
        let below = mask.step(.rowsUploaded(page: 2, y0: 25, y1: 30))
        let gutter = mask.step(.rowsUploaded(page: 2, y0: 19, y1: 20))
        let last = mask.step(.rowsUploaded(page: 2, y0: 24, y1: .max))
        #expect(other.isEmpty && below.isEmpty && gutter == [.evict] && last == [.evict])
    }
}

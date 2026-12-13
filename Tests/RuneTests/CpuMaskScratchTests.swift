import Testing
@testable import Rune

@Suite("CPU outline fill scratch")
struct CpuMaskScratchTests {
    private struct MissingOutline: Error {}

    private func queued(_ store: OutlineStore, count: Int, coverage: UInt32,
                        width: UInt32 = 48) throws -> [QueuedOutlineFill] {
        let glyph = store.nativeGlyph(.init(font: 17, glyph: 3)) {
            NativeOutlinePath(commands: [
                .moveTo([2.5, 1]), .lineTo([11.5, 3]), .lineTo([7, 14]),
                .lineTo([6, 5]), .lineTo([2, 9]), .close
            ], upem: 16)
        }
        guard case let .outline(record) = glyph else { throw MissingOutline() }
        return (0..<count).map { i in
            let pen = SIMD2<Float>(1.125 + Float(i % 7) / 8, 15.5)
            let fill = OutlineFillParams(record: record.record, scale: 1, pen: pen, coverage: coverage)
            return .init(rect: [4, UInt32(2 + i * 20), width, 18], fill: fill)
        }
    }

    @Test func pendingBatchesNeverPublishPreviousPixels() throws {
        let pool = CpuBootPool(threads: 3)
        let scratch = pool.rasterScratch.maskFill
        let store = OutlineStore()
        let rgb = try queued(store, count: 10, coverage: COVERAGE_LCD_RGB)
        let bgr = try queued(store, count: 5, coverage: COVERAGE_LCD_BGR)
        let both = rgb + bgr
        let expected = both.map { $0.mask(in: store) }

        func check() {
            let result = pool.fillRetainedMasks(both, store: store)
            #expect(result.isReady)
            #expect(result.texels == 15 * 48 * 18)
            #expect(zip(result.masks, expected).allSatisfy { $0 == $1 })
        }
        check()
        let warm = scratch.stats
        #expect(warm.buffers == 8 + 5)
        check()
        #expect(scratch.stats.hits > warm.hits)
        #expect(scratch.stats.bytes == warm.bytes)

        let pending = CpuBootMaskBatch(both, scratch: scratch)
        #expect(!pending.isReady)
        #expect(pending.masks.allSatisfy { $0.isEmpty })
        let other = pool.fillRetainedMasks(bgr, store: store)
        pending.work(store, using: OutlineF8.self)
        #expect(pending.isReady)
        #expect(zip(pending.masks, expected).allSatisfy { $0 == $1 })
        #expect(other.masks == Array(expected.suffix(5)))
    }

    @Test func explicitDrainsWriteOnlyPendingMasksAndReportWork() throws {
        let painter = CpuPainter(threads: 3)
        for gpu in [false, true] {
            let atlas = GlyphAtlas(width: 64, height: 64)
            if gpu { atlas.setBacking(.gpu) }
            atlas.defersOutlineMasks = true
            #expect(painter.fillMasks(atlas) == CpuBoot.FillReport())
            #expect(CpuBoot.fillMasks(atlas, threads: 4) == CpuBoot.FillReport())

            let gray = try #require(atlas.withOutlineStore { try? queued($0, count: 1, coverage: 0).first })
            _ = try #require(atlas.placeOutlineMask(width: 16, height: 18, fill: gray.fill))
            let submitted = atlas.takeFills().flatMap(\.fills)
            #expect(submitted.count == 1)
            #expect(painter.fillMasks(atlas).masks == 0)

            var entries: [(GlyphAtlas.Entry, [UInt8])] = []
            for coverage in [COVERAGE_LCD_RGB, COVERAGE_LCD_BGR] {
                let jobs = try #require(atlas.withOutlineStore { try? queued($0, count: 4, coverage: coverage) })
                for job in jobs {
                    let entry = try #require(atlas.placeOutlineMask(width: 48, height: 18, fill: job.fill))
                    let reference = atlas.withOutlineStore { job.mask(in: $0) }
                    entries.append((entry, reference))
                }
            }
            #expect(atlas.pageCount > 1)
            let report = gpu ? painter.fillMasks(atlas) : CpuBoot.fillMasks(atlas, threads: 3)
            #expect(report.masks == 8 && report.texels == 8 * 48 * 18)
            #expect(report.threads >= 1 && report.threads <= 3)
            #expect(!atlas.hasPendingFills)
            for (entry, expected) in entries {
                let read = atlas.readMask(page: Int(entry.page), origin: entry.pixelOrigin,
                                          size: entry.pixelSize, recover: false)
                #expect(read?.pixels == expected)
            }
            #expect(painter.fillMasks(atlas) == CpuBoot.FillReport())
            atlas.refillGPUMasks()
            #expect(atlas.takeCPUFills().flatMap(\.fills) == submitted)
        }
    }

    @Test func oversizedPhasesAndLateReturnsRespectRest() throws {
        let pool = CpuBootPool(threads: 1)
        let scratch = pool.rasterScratch.maskFill
        let store = OutlineStore()
        let large = try queued(store, count: 2, coverage: 0, width: 260)
        _ = pool.fillRetainedMasks(large, store: store)
        #expect(scratch.stats.buffers == 0)

        let small = try queued(store, count: 3, coverage: 0, width: 16)
        _ = pool.fillRetainedMasks(small, store: store)
        pool.rasterScratch.trim()
        #expect(scratch.stats.buffers == 3)
        pool.rasterScratch.trim()
        #expect(scratch.stats.bytes == 0)

        var held: CpuBootMaskBatch? = pool.fillRetainedMasks(small, store: store)
        pool.rasterScratch.giveBack(all: false)
        #expect(held?.masks == small.map { $0.mask(in: store) })
        held = nil
        #expect(scratch.stats.bytes == 0)
    }
}

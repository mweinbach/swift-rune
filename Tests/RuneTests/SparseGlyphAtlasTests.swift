import Testing
@testable import Rune

@Suite("GPU-backed glyph atlas")
struct SparseGlyphAtlasTests {
    private func dummy(_ record: UInt32 = 1) -> OutlineFillParams {
        OutlineFillParams(record: record, scale: 1, pen: SIMD2(1, 9))
    }

    /// A CPU drain requires a real outline record. An opaque GPU address
    /// alone is intentionally left pending when a CPU fill is requested.
    private func cpuFill(_ atlas: GlyphAtlas) throws -> OutlineFillParams {
        let record: UInt32? = atlas.withOutlineStore { store in
            let result = store.nativeGlyph(.init(font: 1, glyph: 1)) {
                NativeOutlinePath(commands: [.moveTo(.zero), .lineTo(SIMD2(6, 0)), .lineTo(SIMD2(6, 6)),
                                             .lineTo(SIMD2(0, 6)), .close], upem: 10)
            }
            guard case .outline(let glyph) = result else { return nil }
            return glyph.record
        }
        return dummy(try #require(record))
    }

    @discardableResult
    private func drain(
        _ atlas: GlyphAtlas, into image: inout [UInt8], stride: Int, full: Bool = false
    ) -> [SIMD4<Int>] {
        var rects: [SIMD4<Int>] = []
        atlas.drainSparseUploads(page: 0, forceFull: full) { x, y, w, h, bytes in
            #expect(bytes.count == w * h)
            rects.append(SIMD4(x, y, w, h))
            for row in 0..<h {
                let dst = (y + row) * stride + x
                image.replaceSubrange(dst..<(dst + w), with: bytes[(row * w)..<(row * w + w)])
            }
        }
        return rects
    }

    @Test func deferredReservationsNeverAllocateAnAlphaShadow() throws {
        let atlas = GlyphAtlas()
        atlas.defersOutlineMasks = true
        for i in 0..<10 {
            let entry = try #require(atlas.placeOutlineMask(width: 2_000, height: 300, fill: dummy(UInt32(i + 1))))
            if i == 0 { #expect(entry.page == 0) }
        }
        #expect(atlas.pageCount >= 2)
        #expect(!atlas.hasAllocatedBacking)
        #expect(atlas.allocatedBackingBytes == 0)
        #expect(atlas.cpuBytes == 0)
        #expect(atlas.trackedMaskBytes == 0)
        #expect(atlas.hasPendingFills)
        let jobs = atlas.takeFills()
        #expect(jobs.count == atlas.pageCount)
        #expect(jobs.flatMap(\.fills).count == 10)
        #expect(jobs.flatMap(\.fills).allSatisfy { $0.rect.y + 300 <= GlyphAtlas.atlasSize })
        #expect(!atlas.hasPendingFills)
    }

    @Test func cpuMasksIconsAndSoftwareFillsMigrateWithoutChangingUVs() throws {
        let atlas = GlyphAtlas()
        let plain = (0..<120).map { UInt8(truncatingIfNeeded: $0 * 7 + 1) }
        let icon = (0..<256).map { UInt8(truncatingIfNeeded: $0 * 3 + 5) }
        let glyph = try #require(atlas.placeMask(width: 12, height: 10, bitmap: plain))
        let slot = try #require(atlas.putBordered(px: 16, coverage: icon))
        atlas.defersOutlineMasks = true
        _ = try #require(atlas.placeOutlineMask(width: 8, height: 8, fill: try cpuFill(atlas)))
        let jobs = atlas.takeCPUFills()
        let fill = try #require(jobs.first?.fills.first)
        atlas.writeCPUFill(page: 0, rect: SIMD4<Int>(clamping: fill.rect), mask: [UInt8](repeating: 123, count: 64))
        let before = try #require(atlas.pageData(0))
        #expect(atlas.cpuBytes >= GlyphAtlas.atlasSize * GlyphAtlas.cpuStartRows)
        let generation = atlas.pageGen(slot.page)
        atlas.releaseCPUPages()
        let bytes = atlas.cpuBytes
        #expect(atlas.backing == .gpu && atlas.hasSparseMasks(0))
        #expect(!atlas.hasAllocatedBacking && atlas.allocatedBackingBytes == 0)
        #expect(atlas.pageData(0)?.isEmpty == true)
        #expect(bytes < 4_096 && bytes == atlas.trackedMaskBytes)
        #expect(atlas.pageGen(slot.page) == generation)
        let alpha = atlas.readPageAlpha(0)
        #expect(alpha.elementsEqual(before.prefix(alpha.count)))
        var contents: [UInt8] = []
        #expect(atlas.copyGlyphMask(glyph, into: &contents) == SIMD2(12, 10))
        #expect(contents == plain)
        let frame = atlas.framePages()
        #expect(frame.bases[0].materializedByteCount == nil)
        let update = [UInt8](repeating: 201, count: 256)
        #expect(atlas.writeBordered(slot: slot, px: 16, coverage: update))
        #expect(frame.bases[0].texels.prefix(before.count).elementsEqual(before))
        #expect(atlas.pageGen(slot.page) == generation)
        let offset = (slot.y + 1) * GlyphAtlas.atlasSize + slot.x + 1
        #expect(atlas.atlas.texels[offset] == 201)
        atlas.setBacking(.cpu)
        #expect(atlas.hasAllocatedBacking && !atlas.hasSparseMasks(0))
        #expect(atlas.pageData(0)?[offset] == 201)
        #expect(atlas.pageGen(slot.page) == generation)
    }

    @Test func exactGuttersAndCoalescedInPlaceUpdates() throws {
        let atlas = GlyphAtlas(width: 64, height: 64)
        atlas.releaseCPUPages()
        let plain = (1...24).map(UInt8.init)
        let icon = (10..<26).map(UInt8.init)
        let glyph = try #require(atlas.placeMask(width: 6, height: 4, bitmap: plain))
        let slot = try #require(atlas.putBordered(px: 4, coverage: icon))
        #expect(atlas.pageNeedsUpload(0))
        #expect(!atlas.hasAllocatedBacking)
        var pixels = [UInt8](repeating: 255, count: 64 * 64)
        let rects = drain(atlas, into: &pixels, stride: 64)
        #expect(slot.x == glyph.pixelOrigin.x + 7 && slot.y == glyph.pixelOrigin.y)
        #expect(rects == [SIMD4(glyph.pixelOrigin.x - 1, glyph.pixelOrigin.y - 1, 15, 8)])
        #expect(!atlas.pageNeedsUpload(0))
        #expect(drain(atlas, into: &pixels, stride: 64).isEmpty)
        for y in 0..<4 {
            let g = (glyph.pixelOrigin.y + y) * 64 + glyph.pixelOrigin.x
            let i = (slot.y + 1 + y) * 64 + slot.x + 1
            #expect(pixels[g..<(g + 6)].elementsEqual(plain[(y * 6)..<(y * 6 + 6)]))
            #expect(pixels[i..<(i + 4)].elementsEqual(icon[(y * 4)..<(y * 4 + 4)]))
            #expect(pixels[g - 1] == 0 && pixels[g + 6] == 0)
            #expect(pixels[i - 1] == 0 && pixels[i - 2] == 0 && pixels[i + 4] == 0 && pixels[i + 5] == 0)
        }
        let size = atlas.cpuBytes
        #expect(atlas.writeBordered(slot: slot, px: 4, coverage: [UInt8](repeating: 201, count: 16)))
        #expect(atlas.writeBordered(slot: slot, px: 4, coverage: [UInt8](repeating: 202, count: 16)))
        #expect(drain(atlas, into: &pixels, stride: 64).count == 1)
        #expect(atlas.cpuBytes == size)
        #expect(pixels[(slot.y + 1) * 64 + slot.x + 1] == 202)
    }

    @Test func deltasPreserveResidentFillsAndFullResendsRequeueThem() throws {
        let atlas = GlyphAtlas(width: 64, height: 64)
        atlas.defersOutlineMasks = true
        atlas.releaseCPUPages()
        _ = try #require(atlas.placeOutlineMask(width: 10, height: 12, fill: try cpuFill(atlas)))
        #expect(atlas.takeFills().count == 1)
        _ = try #require(atlas.putBordered(px: 12, coverage: [UInt8](repeating: 77, count: 144)))
        var pixels = [UInt8](repeating: 0, count: 64 * 64)
        #expect(drain(atlas, into: &pixels, stride: 64).count == 1)
        #expect(!atlas.hasPendingFills)
        atlas.resendPage(0)
        #expect(drain(atlas, into: &pixels, stride: 64).count == 1)
        #expect(atlas.takeFills().first?.fills.count == 1)
        atlas.rowsUploaded(page: 0, rows: (13, 14))
        #expect(atlas.takeFills().count == 1)
        atlas.rowsUploaded(page: 0, rows: (20, 24))
        #expect(!atlas.hasPendingFills)
        atlas.refillGPUMasks()
        #expect(atlas.takeCPUFills().count == 1)
        atlas.refillGPUMasks()
        #expect(!atlas.hasPendingFills)
    }

    @Test func externalRowsAreNeverDiscardedOnBackingSwitch() throws {
        let atlas = GlyphAtlas(width: 128, height: 96)
        #expect(atlas.withMutablePageData(0, dirtyRows: 10..<11) { bytes in bytes[10 * 128 + 5] = 240 })
        #expect(atlas.takeDirtyRect(0) == SIMD4(0, 10, 128, 11))
        atlas.releaseCPUPages()
        #expect(atlas.pageData(0)?[10 * 128 + 5] == 240)
        #expect(!atlas.withMutablePageData(1, dirtyRows: 1..<4) { _ in })
        #expect(!atlas.withMutablePageData(0, dirtyRows: 0..<97) { _ in })

        atlas.releaseMasks()
        atlas.setBacking(.gpu)
        let icon = try #require(atlas.putBordered(px: 4, coverage: [UInt8](repeating: 111, count: 16)))
        atlas.drainSparseUploads(page: 0) { _, _, _, _, _ in }
        let placed = try #require(atlas.placeMask(width: 4, height: 4, bitmap: [UInt8](repeating: 77, count: 16)))
        #expect(atlas.withMutablePageData(0, dirtyRows: 50..<51) { $0[50 * 128 + 99] = 231 })
        let rect = try #require(atlas.takeDirtyRect(0))
        #expect(rect.x == 0 && rect.z == 128 && rect.w >= 51)
        #expect(!atlas.pageNeedsUpload(0))
        atlas.releaseCPUPages()
        let bytes = try #require(atlas.pageData(0))
        #expect(bytes[(icon.y + 1) * 128 + icon.x + 1] == 111)
        #expect(bytes[placed.pixelOrigin.y * 128 + placed.pixelOrigin.x] == 77)
        #expect(bytes[50 * 128 + 99] == 231)
    }

    @Test func releaseAndEvictionDropMasksAndAdvanceGenerations() throws {
        let atlas = GlyphAtlas(width: 64, height: 64)
        atlas.setBacking(.gpu)
        atlas.prepareGPUOutlines()
        let first = try #require(atlas.putBordered(px: 8, coverage: [UInt8](repeating: 7, count: 64)))
        atlas.withOutlineStore { store in
            #expect(store.hint([Double](repeating: 1, count: 11)) > 0)
            store.drainDirtyRects { _, _, _, _, _ in }
            #expect(store.cpuTexelBytes == 0)
        }
        let initial = atlas.withOutlineStore { $0.generation }
        _ = try #require(atlas.placeMask(width: 60, height: 45, bitmap: [UInt8](repeating: 3, count: 2700)))
        let overflow = try #require(atlas.placeMask(width: 16, height: 16, bitmap: [UInt8](repeating: 5, count: 256)))
        #expect(overflow.page == 1)
        let resets = atlas.resets, clock = atlas.placementClock
        atlas.releaseMasksKeepingBacking()
        #expect(atlas.backing == .gpu)
        #expect(atlas.pageCount == 1 && atlas.cpuBytes == 0 && !atlas.hasMasks)
        #expect(atlas.resets > resets && atlas.placementClock > clock)
        #expect(atlas.pageGen(first.page) != first.pageGen)
        #expect(!atlas.writeBordered(slot: first, px: 8, coverage: [UInt8](repeating: 9, count: 64)))
        atlas.withOutlineStore { store in
            #expect(store.backing == .gpu && store.generation != initial && !store.hasRecords)
        }
        _ = try #require(atlas.placeMask(width: 8, height: 8, bitmap: [UInt8](repeating: 1, count: 64)))
        let capacity = atlas.cpuBytes
        #expect(capacity > 0)
        atlas.evictPage(0)
        #expect(!atlas.hasSparseMasks(0))
        #expect(atlas.cpuBytes == capacity)
        #expect(atlas.cpuResidency().evictableBytes > 0)
        atlas.trimUnused()
        #expect(atlas.cpuBytes == 0 && atlas.trackedMaskBytes == 0)
        atlas.releaseMasks()
        #expect(atlas.backing == .cpu)
        #expect(atlas.withOutlineStore { $0.backing } == .cpu)
    }

    @Test func failedUploadRetainsTheEntireBatchAndLaterWritesStayPending() throws {
        enum Retry: Error { case failed }
        let atlas = GlyphAtlas(width: 32, height: 32)
        atlas.setBacking(.gpu)
        let slot = try #require(atlas.putBordered(px: 4, coverage: [UInt8](repeating: 5, count: 16)))
        // Start a second shelf so there are still two independent writes after coalescing.
        _ = try #require(atlas.placeMask(width: 24, height: 2, bitmap: [UInt8](repeating: 7, count: 48)))
        var count = 0
        do {
            try atlas.drainSparseUploads(page: 0) { _, _, _, _, _ in
                count += 1
                if count == 2 { throw Retry.failed }
            }
            Issue.record("failed batch was silently consumed")
        } catch Retry.failed {}
        #expect(atlas.pageNeedsUpload(0))
        count = 0
        atlas.drainSparseUploads(page: 0) { _, _, _, _, _ in
            count += 1
            if count == 1 {
                #expect(atlas.writeBordered(slot: slot, px: 4, coverage: [UInt8](repeating: 8, count: 16)))
            }
        }
        #expect(count == 2)
        #expect(atlas.pageNeedsUpload(0))
        var pixels = [UInt8](repeating: 0, count: 32 * 32)
        #expect(drain(atlas, into: &pixels, stride: 32).count == 1)
        #expect(pixels[(slot.y + 1) * 32 + slot.x + 1] == 8)
    }

    @Test func croppedGrayLCDAndVerticalLCDFromEitherBacking() throws {
        for backing in [AtlasBacking.cpu, .gpu] {
            let atlas = GlyphAtlas(width: 64, height: 64)
            atlas.setBacking(backing)
            let system = TextSystem(glyphAtlas: atlas)
            let mask: [UInt8] = [30, 60, 90, 100, 120, 140]
            let horizontal = try #require(atlas.placeMask(width: 6, height: 1, bitmap: mask))
            let vertical = try #require(atlas.placeMask(width: 2, height: 3, bitmap: [30, 100, 60, 120, 90, 140]))
            var out = [UInt8]()
            #expect(system.copyGlyphMask(horizontal, into: &out, lcd: true) == SIMD2(2, 1))
            #expect(out == [60, 120])
            #expect(atlas.copyGlyphMask(vertical, into: &out, verticalLCD: true) == SIMD2(2, 1))
            #expect(out == [60, 120])
            var uv = horizontal.uv
            uv.x += 1.0 / 64
            uv.z -= 2.0 / 64
            var glyph = PositionedGlyph(rect: SIMD4(0, 0, 3, 1), uv: uv)
            #expect(system.copyGlyphMask(glyph, into: &out) == SIMD2(3, 1))
            #expect(out == [60, 90, 100])
            glyph.colorGlyphIndex = 3
            #expect(system.copyGlyphMask(glyph, into: &out) == nil)
            glyph.colorGlyphIndex = nil
            glyph.uv.x = .nan
            #expect(system.copyGlyphMask(glyph, into: &out) == nil)
        }
    }

    @Test func comparisonSheetsUseSparseAlphaWithoutExpandingTheAtlas() {
        let harness = PixelCompareHarness()
        let sample = PixelCompareCase(name: "ink", family: .systemUI, weight: 400, size: 18, lineHeight: 23,
                                      wrap: nil, text: "Testing 123", origin: SIMD2(5, 5),
                                      region: SIMD4(0, 0, 160, 48), wholeRegion: true)
        func render() -> PixelCompareImage {
            harness.render(pair: PixelComparePair(name: "black", fg: "000000", bg: "ffffff"),
                           scale: 1, srgbBlend: true, smoothing: .off, cases: [sample], size: SIMD2(160, 48))
        }
        let dense = render()
        #expect(dense.rgb.contains { $0 < 255 })
        let atlas = harness.textSystem.glyphAtlas
        atlas.releaseCPUPages()
        let sparse = render()
        #expect(sparse == dense)
        #expect(!atlas.hasAllocatedBacking)
    }

    @Test func textSystemCopiesReleasedOutlineWhileAtlasHasNoCPURecord() throws {
        let atlas = GlyphAtlas(width: 64, height: 64)
        atlas.setBacking(.gpu)
        atlas.prepareGPUOutlines()
        atlas.defersOutlineMasks = true
        let system = TextSystem(glyphAtlas: atlas)
        let found = atlas.withOutlineStore { store in
            store.nativeGlyph(.init(font: 1, glyph: 1)) {
                NativeOutlinePath(commands: [.moveTo(.zero), .lineTo(SIMD2(7, 0)), .lineTo(SIMD2(7, 7)),
                                             .lineTo(SIMD2(0, 7)), .close], upem: 10)
            }
        }
        guard case .outline(let glyph) = found else { Issue.record("Fixture requires an outline"); return }
        let entry = try #require(atlas.placeOutlineMask(width: 10, height: 12, fill: dummy(glyph.record)))
        var expected: [UInt8] = []
        #expect(atlas.copyGlyphMask(entry, into: &expected) == SIMD2(10, 12))
        #expect(expected.contains { $0 > 0 })
        let submitted = atlas.takeFills()
        #expect(submitted.count == 1)
        atlas.withOutlineStore { store in
            store.drainDirtyRects { _, _, _, _, _ in }
            #expect(store.cpuTexelBytes == 0)
        }
        var replayed: [UInt8] = []
        #expect(atlas.copyGlyphMask(entry, into: &replayed) == nil)
        #expect(system.copyGlyphMask(entry, into: &replayed) == SIMD2(10, 12))
        #expect(replayed == expected)
        #expect(atlas.gpuFills().first?.bytes == expected)
        let fx = TextFxPaintState()
        let quad = PositionedGlyph(rect: SIMD4(0, 0, 10, 12), uv: entry.uv, atlasPage: entry.page)
        let effectMask = try #require(fx.glyphMask(quad, atlas: atlas))
        #expect(effectMask.bytes == expected)
        #expect(effectMask.width == 10 && effectMask.height == 12)
        #expect(effectMask.origin == entry.pixelOrigin)
        fx.clear()
        #expect(atlas.withOutlineStore { $0.cpuTexelBytes } == 0)
        #expect(atlas.allocatedBackingBytes == 0)
        atlas.invalidateOutlines()
        #expect(atlas.gpuFills().isEmpty)
        #expect(system.copyGlyphMask(entry, into: &replayed) == nil)
    }
}

extension SparseGlyphAtlasTests {
    @Test func concurrentUploadClientsDistinguishFreshPagesFromLaterWrites() throws {
        let atlas = GlyphAtlas(width: 128, height: 128)
        let other = GlyphAtlas(width: 128, height: 128)
        let epoch = atlas.pageEpoch(0)
        #expect(epoch != 0 && other.pageEpoch(0) != epoch)
        #expect(atlas.pageEpoch(-1) == 0 && atlas.pageEpoch(1) == 0)
        #expect(atlas.pageEpoch(Int.max) == 0)
        #expect(atlas.pageContentRev(0) == 0 && atlas.pageDrainedRev(0) == 0)
        #expect(!atlas.pageNeedsFullResend(0) && !atlas.pageHasPendingFills(0))

        _ = try #require(atlas.placeMask(width: 3, height: 3, bitmap: Array(repeating: 127, count: 9)))
        #expect(atlas.pageContentRev(0) == 1 && atlas.pageDrainedRev(0) == 0)
        atlas.defersOutlineMasks = true
        _ = try #require(atlas.placeOutlineMask(width: 8, height: 8, fill: dummy()))
        #expect(atlas.pageHasPendingFills(0) && atlas.pageContentRev(0) == 2)
        #expect(atlas.takeDirtyRect(0) != nil)
        #expect(atlas.pageDrainedRev(0) == 0)
        #expect(atlas.takeFills().count == 1)
        #expect(!atlas.pageHasPendingFills(0) && atlas.pageDrainedRev(0) == 2)
        atlas.resendPage(0)
        #expect(atlas.pageNeedsFullResend(0) && atlas.pageContentRev(0) == 2)
        #expect(atlas.takeDirtyRect(0) != nil)
        #expect(!atlas.pageNeedsFullResend(0))
        let slot = try #require(atlas.putBordered(px: 4, coverage: Array(repeating: 128, count: 16)))
        #expect(atlas.pageContentRev(0) == 3)
        #expect(atlas.writeBordered(slot: slot, px: 4, coverage: Array(repeating: 255, count: 16)))
        #expect(atlas.pageContentRev(0) == 4 && atlas.pageDrainedRev(0) == 2)
        #expect(atlas.pageEpoch(0) == epoch)
        atlas.evictPage(0)
        #expect(atlas.pageEpoch(0) != epoch)
        #expect(atlas.pageContentRev(0) == 0 && atlas.pageDrainedRev(0) == 0)
        #expect(!atlas.writeBordered(slot: slot, px: 4, coverage: Array(repeating: 0, count: 16)))
    }

    @Test func sparseRevisionsAdvanceOnlyAfterASuccessfulDrain() throws {
        enum Interrupt: Error { case deviceLost }
        let atlas = GlyphAtlas(width: 128, height: 128)
        atlas.releaseCPUPages()
        _ = try #require(atlas.placeMask(width: 4, height: 3, bitmap: Array(repeating: 123, count: 12)))
        #expect(throws: Interrupt.self) {
            try atlas.drainSparseUploads(page: 0) { _, _, _, _, _ in throw Interrupt.deviceLost }
        }
        #expect(atlas.pageDrainedRev(0) == 0)
        #expect(atlas.pageNeedsUpload(0))
        var pixels = [UInt8](repeating: 0, count: 128 * 128)
        drain(atlas, into: &pixels, stride: 128)
        #expect(atlas.pageContentRev(0) == 1 && atlas.pageDrainedRev(0) == 1)
        #expect(!atlas.pageNeedsUpload(0))
        atlas.resendPage(0)
        #expect(atlas.pageNeedsFullResend(0))
        drain(atlas, into: &pixels, stride: 128)
        #expect(!atlas.pageNeedsFullResend(0) && atlas.pageContentRev(0) == 1)
    }
}

extension SparseGlyphAtlasTests {
    @Test func adjacentMasksBatchButGpuReservationsSplitTheStrip() throws {
        let atlas = GlyphAtlas(width: 256, height: 64)
        atlas.setBacking(.gpu)
        atlas.defersOutlineMasks = true
        var image = [UInt8](repeating: 249, count: 256 * 64)
        var glyphs: [GlyphAtlas.Entry] = []
        for i in 0..<12 {
            let bytes = [UInt8](repeating: UInt8(20 + i * 10), count: 120)
            glyphs.append(try #require(atlas.placeMask(width: 10, height: 12, bitmap: bytes)))
        }
        let writes = drain(atlas, into: &image, stride: 256)
        #expect(writes == [SIMD4(0, 0, 133, 14)])
        for (i, glyph) in glyphs.enumerated() {
            let offset = glyph.pixelOrigin.y * 256 + glyph.pixelOrigin.x
            #expect(image[offset] == UInt8(20 + i * 10))
            #expect(image[offset - 1] == 0 && image[offset + 10] == 0)
        }

        let left = try #require(atlas.placeMask(width: 8, height: 12, bitmap: Array(repeating: 77, count: 96)))
        let fill = try #require(atlas.placeOutlineMask(width: 8, height: 12, fill: dummy()))
        let right = try #require(atlas.placeMask(width: 8, height: 12, bitmap: Array(repeating: 88, count: 96)))
        let offset = fill.pixelOrigin.y * 256 + fill.pixelOrigin.x
        image[offset] = 183
        #expect(drain(atlas, into: &image, stride: 256).count == 2)
        #expect(image[offset] == 183)
        #expect(image[left.pixelOrigin.y * 256 + left.pixelOrigin.x] == 77)
        #expect(image[right.pixelOrigin.y * 256 + right.pixelOrigin.x] == 88)
    }

    @Test func evictionReusesPackedStorageAndIdleTrimFreesIt() throws {
        let page = SparseMaskPage()
        let bytes = [UInt8](repeating: 90, count: 120)
        func fill() throws {
            for i in 0..<12 {
                let slot = try #require(SparseMaskSlot(x: 1 + 11 * i, y: 1, w: 10, h: 12))
                page.write(slot, bytes: bytes)
            }
        }
        func slabAddress() throws -> UInt {
            let data = try #require(page.mask(x: 1, y: 1, width: 10, height: 12))
            return data.withUnsafeBytes { UInt(bitPattern: $0.baseAddress!) }
        }
        try fill()
        let previous = try slabAddress(), before = page.heapBytes
        page.evict()
        #expect(page.heapBytes == before)
        #expect(page.residency().evictableBytes == UInt64(before))
        try fill()
        let next = try slabAddress()
        #expect(next == previous)
        page.evict()
        page.recordCPU(try #require(SparseMaskSlot(x: 1, y: 1, w: 7, h: 9)))
        page.evict()
        #expect(page.residency().evictableBytes == UInt64(page.heapBytes))
        page.trimUnused()
        #expect(page.heapBytes == 0)
    }

    @Test func oversizedSparseMaskUsesBoundedBandsWithoutSeams() throws {
        let atlas = GlyphAtlas()
        atlas.setBacking(.gpu)
        let side = 1024, stride = 1026
        let source = (0..<(side * side)).map { UInt8(truncatingIfNeeded: $0 &+ ($0 >> 10)) }
        _ = try #require(atlas.placeMask(width: side, height: side, bitmap: source))
        var scratch: [UInt8] = []
        var copy: [UInt8] = []
        var rows = 0, uploads = 0
        let overwrite = atlas.drainSparseUploads(page: 0, scratch: &scratch) { x, y, w, h, data in
            #expect(x == 0 && y == rows && w == stride)
            #expect(data.count == w * h && data.count <= 256 * 1024)
            rows += h
            uploads += 1
            copy.append(contentsOf: data)
        }
        #expect(!overwrite && uploads > 1 && rows == stride)
        #expect(scratch.count <= 256 * 1024)
        try #require(copy.count == stride * stride)
        #expect(copy.prefix(stride).allSatisfy { $0 == 0 })
        #expect(copy.suffix(stride).allSatisfy { $0 == 0 })
        for y in 0..<side {
            let i = (y + 1) * stride
            #expect(copy[i] == 0 && copy[i + stride - 1] == 0)
            #expect(copy[(i + 1)..<(i + 1 + side)].elementsEqual(source[(y * side)..<((y + 1) * side)]))
        }
    }

    @Test func appendOnlyProofSurvivesSkippedPublicationsButNeverAnOverwrite() throws {
        for backing in [AtlasBacking.cpu, .gpu] {
            let atlas = GlyphAtlas(width: 64, height: 64)
            atlas.setBacking(backing)
            let mask = [UInt8](repeating: 80, count: 16)
            let icon = try #require(atlas.putBordered(px: 4, coverage: mask))
            let initial = atlas.framePages()
            let first = atlas.drainSparseUploads(page: 0) { _, _, _, _, _ in }
            #expect(!first)
            _ = try #require(atlas.placeMask(width: 4, height: 4, bitmap: mask))
            let appended = atlas.framePages()
            #expect(initial.overwriteEpochs == appended.overwriteEpochs)
            #expect(initial.pageEpochs == appended.pageEpochs)
            #expect(atlas.writeBordered(slot: icon, px: 4, coverage: mask))
            _ = atlas.framePages()
            _ = try #require(atlas.placeMask(width: 4, height: 4, bitmap: mask))
            let overwritten = atlas.framePages()
            #expect(overwritten.overwriteEpochs != initial.overwriteEpochs)
            #expect(overwritten.pageEpochs == initial.pageEpochs)
            if backing == .gpu {
                let changed = atlas.drainSparseUploads(page: 0) { _, _, _, _, _ in }
                let empty = atlas.drainSparseUploads(page: 0) { _, _, _, _, _ in }
                let forced = atlas.drainSparseUploads(page: 0, forceFull: true) { _, _, _, _, _ in }
                #expect(changed && !empty && forced)
            }
        }
    }
}

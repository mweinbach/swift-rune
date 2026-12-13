import Testing
@testable import Rune

@Suite("CPU replay of GPU outline records")
struct OutlineRecoveryTests {
    private func gpu() -> OutlineStore {
        let store = OutlineStore()
        store.setBacking(.gpu)
        return store
    }

    @discardableResult
    private func glyph(_ id: UInt32, in store: OutlineStore, dx: Double = 0) throws -> UInt32 {
        let found = store.nativeGlyph(.init(font: 2, glyph: id)) {
            NativeOutlinePath(commands: [
                .moveTo(SIMD2(dx, 0)), .lineTo(SIMD2(dx + 8, 0)),
                .curveTo(SIMD2(dx + 10, 3), SIMD2(dx + 9, 5), SIMD2(dx + 8, 8)),
                .quadTo(SIMD2(dx + 4, 11), SIMD2(dx, 8)), .close,
            ], upem: 12)
        }
        guard case .outline(let glyph) = found else { throw FixtureError.noGlyph }
        return glyph.record
    }

    private enum FixtureError: Error { case noGlyph, noDiagram }

    private func mask(_ fill: OutlineFillParams, in store: OutlineStore) -> [UInt8] {
        OutlineMaskFiller.fillMask(store: store, fill: fill, atX: 0, atY: 0, width: 16, height: 16)
    }

    @Test func acknowledgedPrefixCanBeRecoveredWithoutMutatingLiveStore() throws {
        let store = gpu()
        try glyph(1, in: store)
        let record = try glyph(2, in: store, dx: 0.1)
        let hint = store.hint([1, 3, 5, 8, 9, 0, 0, 0, 0, 0, 0])
        let fill = OutlineFillParams(record: record, hint: hint, scale: 1, pen: SIMD2(2.25, 12.75))
        let before = mask(fill, in: store)
        #expect(before.contains { $0 > 0 })
        let frame = try #require(store.snapshot())
        #expect(store.hasCPURecord(record, hint: hint))
        frame.acknowledgeUpload()
        #expect(!store.beginFrame(pinned: true))
        #expect(store.gpuUploadedTexels == frame.usedTexels)
        #expect(!store.hasCPURecord(record, hint: hint))
        #expect(store.texel(record) == .zero)
        #expect(mask(fill, in: store) == before)
        #expect(store.sourceBytes > 0)
        let next = try #require(store.snapshot())
        #expect(next.payload.values.isEmpty)
        #expect(next.texels == frame.texels)
        #expect(store.generation == frame.generation)
        #expect(store.usedLen == frame.usedTexels)
        #expect(!store.hasFullCPUTexels)
    }

    @Test func deltaAndCompleteReplayHaveTheSameAddresses() throws {
        let store = gpu()
        try glyph(1, in: store)
        let first = try #require(store.snapshot())
        first.acknowledgeUpload()
        try glyph(2, in: store, dx: 1.25)
        store.acceptCompletedUploads()
        let second = try #require(store.snapshot())
        let tail = try #require(second.payload.uploadData(after: first.usedTexels))
        #expect(tail.base == first.usedTexels)
        #expect(tail.values.count == second.usedTexels - first.usedTexels)
        let complete = try #require(second.payload.uploadData(after: 0))
        #expect(complete.base == 0)
        let expected = first.texels.prefix(first.usedTexels) + tail.values
        #expect(complete.values.prefix(second.usedTexels).elementsEqual(expected))
        second.acknowledgeUpload()
        first.acknowledgeUpload()
        store.acceptCompletedUploads()
        #expect(store.gpuUploadedTexels == second.usedTexels)
        #expect(store.snapshot()?.texels == complete.values)
    }

    @Test func staleAcknowledgementDoesNotReleaseReusedAddresses() throws {
        let store = gpu()
        try glyph(1, in: store)
        let first = try #require(store.snapshot())
        first.acknowledgeUpload()
        store.acceptCompletedUploads()
        let retired = try #require(store.snapshot())
        #expect(store.invalidate())
        let next = try glyph(2, in: store, dx: 1)
        retired.acknowledgeUpload()
        store.acceptCompletedUploads()
        #expect(store.gpuUploadedTexels == 0)
        #expect(store.hasCPURecord(next))
        #expect(store.generation != first.generation)
        #expect(retired.texels == first.texels)
        #expect(store.snapshot()?.texels != retired.texels)
    }

    @Test func groupedMasksMayMixUploadedAndPendingGlyphs() throws {
        let store = gpu()
        let first = try glyph(1, in: store)
        let prefix = try #require(store.snapshot())
        let second = try glyph(2, in: store, dx: 0.125)
        let parts = [first, second].enumerated().map { index, address in
            let glyph = GlyphOutline(pen: SIMD2(0.25 + Float(index) * 4, 12.25), scale: 1, zoom: 1, record: address)
            return TextOutlineGlyph(rect: SIMD4(0, 0, 16, 16), outline: glyph)
        }
        let group = TextOutlineGroup(size: SIMD2(16, 16), glyphs: parts, smoothing: .windfoil,
                                     generation: store.generation)
        let tile = try #require(DesktopOutlineTile(group: group, width: 16, height: 16))
        let fill = try #require(store.fill(for: tile))
        let queued = QueuedOutlineFill(rect: SIMD4(0, 0, 16, 16), fill: fill)
        let baseline = queued.mask(in: store)
        #expect(baseline.contains { $0 > 0 })
        prefix.acknowledgeUpload()
        store.acceptCompletedUploads()
        #expect(queued.mask(in: store) == baseline)
        let partial = try #require(store.snapshot())
        partial.acknowledgeUpload()
        store.acceptCompletedUploads()
        let complete = try #require(store.snapshot())
        #expect(complete.payload.values.isEmpty)
        #expect(queued.isUnitWindfoil(in: complete))
        #expect(queued.mask(in: store) == baseline)
        #expect(complete.texels == partial.texels)
    }

    @Test func releasedDesktopCurvesRetainCellBoundsAcrossLCDGeometries() throws {
        let store = gpu()
        let record = try glyph(1, in: store)
        let shape = GlyphOutline(pen: SIMD2(2.25, 12.75), scale: 1, zoom: 1, record: record)
        let part = TextOutlineGlyph(rect: SIMD4(0, 0, 16, 16), outline: shape)
        let group = TextOutlineGroup(size: SIMD2(16, 16), glyphs: [part], smoothing: .windfoil,
                                     generation: store.generation)
        let geometry = OutlineSubpixel2D(red: SIMD4(-0.25, -0.25, 0.25, 0.25),
                                         green: SIMD4(0, 0.25, 0.25, 0.25),
                                         blue: SIMD4(0.25, -0.25, 0.25, 0.25))
        func rows(_ mode: UInt32) throws -> [Range<Int>?] {
            let tile = try #require(DesktopOutlineTile(group: group, logicalWidth: 16, logicalHeight: 16,
                                                       lcdCoverage: mode, subpixel2D: geometry))
            return [1..<5, 3..<9, 10..<14, 14..<16].map { tile.coveredRows(columns: $0, store: store) }
        }
        let modes: [UInt32] = [3, 5, 6, 7, 8, 9, 10, 11, 12]
        let before = try modes.map(rows)
        #expect(before.allSatisfy { $0[1] != nil && $0[3] == nil })
        let center = SIMD2<Float>(4, 4)
        let coverage = OutlineCover.coverage(store: store, record: record, local: center, scale: 1)
        #expect(coverage > 0)
        let first = try #require(store.snapshot())
        first.acknowledgeUpload()
        store.acceptCompletedUploads()
        #expect(store.cpuTexelBytes == 0)
        let restored = try modes.map(rows)
        #expect(restored == before)
        #expect(OutlineCover.coverage(store: store, record: record, local: center, scale: 1) == coverage)
        #expect(store.cpuTexelBytes == 0)
    }

    @Test func sharedDiagramRecordsSurviveRelease() throws {
        let store = gpu()
        try glyph(1, in: store)
        let spec = DiagramPathSpec.ellipse(center: .zero, rx: 18, ry: 12)
        let hit = store.resolveDiagramPath(spec, transform: .uniform2D(scale: 2))
        guard case .analytic = hit else { throw FixtureError.noDiagram }
        let frame = try #require(store.snapshot())
        frame.acknowledgeUpload()
        store.acceptCompletedUploads()
        let offscreen = try #require(store.snapshot())
        store.release()
        #expect(offscreen.payload.values.isEmpty)
        #expect(offscreen.texels == frame.texels)
        #expect(store.sourceBytes == 0)
    }
}

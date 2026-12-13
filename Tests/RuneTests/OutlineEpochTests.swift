import Testing
@testable import Rune

@Suite("Settled outline mask lifetime")
struct OutlineEpochTests {
    @Test func glidePolicyOnlyInvalidatesEmission() {
        let text = TextSystem()
        text.setFontSmoothing(.windfoil)
        let key = text.emitKey()
        let shape = text.textEpoch
        #expect(text.outlineGliding)
        #expect(text.drawsOutlineGlides == text.drawsOutlines)
        #expect(!text.setOutlineGliding(true))
        #expect(text.emitKey() == key)
        let drawing = text.drawsOutlines
        #expect(text.setOutlineGliding(false))
        #expect(!text.outlineGliding && !text.drawsOutlineGlides)
        #expect(text.drawsOutlines == drawing)
        #expect(text.emitKey() != key)
        #expect(text.textEpoch == shape)
        #expect(text.setOutlineGliding(true))
        #expect(text.emitKey() == key)
    }

    @Test func transitionsRespectPinsAndTwoQuietTrims() {
        var state = OutlineEpochState.empty
        let release7 = state.step(.fillQueued)
        #expect(!release7)
        #expect(state == .filling)
        state.step(.beginFrame(pinned: true, hasPending: true, hasRecords: true))
        state.step(.fillsDrained(hasRecords: true))
        state.step(.fillQueued)
        #expect(state == .pinned)
        let release13 = state.step(.rest(canRelease: true))
        #expect(!release13)
        state.step(.beginFrame(pinned: false, hasPending: true, hasRecords: true))
        #expect(state == .filling)
        state.step(.fillsDrained(hasRecords: true))
        #expect(state == .settled(idleTrims: 0))
        let release18 = state.step(.trimUnused(canRelease: false))
        #expect(!release18)
        let release19 = state.step(.trimUnused(canRelease: true))
        #expect(!release19)
        state.step(.beginFrame(pinned: false, hasPending: false, hasRecords: true))
        #expect(state == .settled(idleTrims: 1))
        let release22 = state.step(.trimUnused(canRelease: true))
        #expect(release22)
        #expect(state == .empty)
        state.step(.fillsDrained(hasRecords: true))
        let release25 = state.step(.rest(canRelease: true))
        #expect(release25)
        state.step(.beginFrame(pinned: true, hasPending: false, hasRecords: false))
        state.step(.cleared)
        #expect(state == .empty)
    }

    @Test func masksOnlyQueuesFillsAndDisablesDirectDrawing() {
        #expect(OutlineSupport.untried.drawsOutlines && !OutlineSupport.untried.queuesFills)
        #expect(OutlineSupport.drawn.drawsOutlines && OutlineSupport.drawn.queuesFills)
        #expect(!OutlineSupport.masksOnly.drawsOutlines && OutlineSupport.masksOnly.queuesFills)
        #expect(!OutlineSupport.unavailable.drawsOutlines && !OutlineSupport.unavailable.queuesFills)
        let atlas = GlyphAtlas()
        CpuBoot.attachText(atlas)
        #expect(atlas.withOutlineStore { $0.support } == .drawn)
        let pool = CpuBootPool(threads: 2)
        atlas.fillMasks(on: pool)
        #expect(atlas.withOutlineStore { $0.support } == .masksOnly)
        atlas.fillMasks(on: nil)
        #expect(atlas.withOutlineStore { $0.support } == .drawn)
    }

    private func fixture(rows: Int = 6, gpu: Bool = true) throws -> (GlyphAtlas, OutlineFillParams) {
        let atlas = GlyphAtlas(width: 64, height: 64)
        if gpu { atlas.setBacking(.gpu) }
        atlas.defersOutlineMasks = true
        let record = atlas.withOutlineStore { store -> UInt32? in
            if gpu { store.setBacking(.gpu) }
            let value = store.nativeGlyph(.init(font: 1, glyph: 11)) {
                NativeOutlinePath(commands: [
                    .moveTo(SIMD2(0.125, 0)), .lineTo(SIMD2(9.75, 1.5)),
                    .lineTo(SIMD2(5, 11)), .lineTo(SIMD2(4, 3)), .close
                ], upem: 12)
            }
            guard case .outline(let glyph) = value else { return nil }
            if rows > 0 {
                let padding = [SIMD4<UInt32>](repeating: .zero, count: (rows - 1) * Int(OutlineStore.width))
                guard store.push(padding, relative: false) != nil else { return nil }
            }
            return glyph.record
        }
        return (atlas, OutlineFillParams(record: try #require(record), scale: 1, pen: SIMD2(2.375, 12.75)))
    }

    @Test func droppedCPUOutlinesDeferGPUWorkAndEvictOnlyUnfillableBGR() throws {
        for drainBGR in [false, true] {
            let (atlas, gray) = try fixture(rows: 0)
            atlas.withOutlineStore { store in
                store.drainDirtyRects { _, _, _, _, _ in }
                #expect(!store.hasFullCPUTexels)
                #expect(!store.hasCPURecord(gray.record))
            }
            var bgr = gray
            bgr.coverage = COVERAGE_LCD_BGR
            _ = try #require(atlas.placeOutlineMask(width: 45, height: 14, fill: bgr))
            _ = try #require(atlas.placeOutlineMask(width: 16, height: 14, fill: gray))
            let clock = atlas.placementClock
            if drainBGR {
                #expect(!atlas.flushCPUOnlyFills())
            }
            #expect(atlas.takeCPUFills().isEmpty)
            #expect(atlas.placementClock > clock)
            #expect(atlas.hasPendingFills)
            #expect(atlas.materializePendingMasks(on: nil, threads: 1).masks == 0)
            #expect(atlas.hasPendingFills)
            #expect(atlas.takeFills().flatMap(\.fills).map(\.fill) == [gray])
            #expect(!atlas.hasPendingFills)
        }
    }

    @Test func mixedCPUOnlyFillsRespectPackingAndGPUHandover() throws {
        for gpu in [false, true] {
            let (atlas, gray) = try fixture(rows: 0, gpu: gpu)
            var bgr = gray
            bgr.coverage = COVERAGE_LCD_BGR
            let first = try #require(atlas.placeOutlineMask(width: 45, height: 14, fill: bgr))
            _ = try #require(atlas.placeOutlineMask(width: 16, height: 14, fill: gray))
            let expected = atlas.withOutlineStore {
                OutlineMaskFiller.fillMask(store: $0, fill: bgr, atX: 0, atY: 0, width: 45, height: 14)
            }
            #expect(expected.contains { $0 != 0 })
            #expect(atlas.flushCPUOnlyFills())
            #expect(!atlas.flushCPUOnlyFills())
            #expect(atlas.pageNeedsUpload(0))
            #expect(atlas.hasPendingFills)
            let remaining = atlas.takeFills().flatMap(\.fills)
            #expect(remaining.count == 1 && remaining.first?.fill == gray)
            #expect(!atlas.hasPendingFills)
            #expect(atlas.readMask(page: 0, origin: first.pixelOrigin, size: first.pixelSize, recover: false)?.pixels == expected)
            #expect(atlas.hasSparseMasks(0) == gpu)
            atlas.refillGPUMasks()
            #expect(atlas.takeCPUFills().flatMap(\.fills) == remaining)
            atlas.refillGPUMasks()
            #expect(!atlas.hasPendingFills)
        }
    }

    #if !os(WASI)
    @Test func retainedPagesAndMovingNodesHaveIndependentOutlinePins() throws {
        let (atlas, fill) = try fixture()
        let text = TextSystem(glyphAtlas: atlas)
        _ = try #require(atlas.placeOutlineMask(width: 16, height: 16, fill: fill))
        #expect(atlas.takeFills().count == 1)
        text.setGlyphInks(.white)
        text.setGlyphEffect(.stroke(widthPx: 1))
        text.beginFramePinned(1)
        #expect(text.glyphEmission == nil && atlas.currentOutlineEpoch == .pinned)
        text.beginFrameWithPins(1, false)
        #expect(atlas.currentOutlineEpoch == .settled(idleTrims: 0))
        text.outlinePaths.keepMoving(43)
        text.beginFrameWithPins(1, false)
        #expect(atlas.currentOutlineEpoch == .pinned)
        #expect(text.outlinePaths.step(node: 43, frame: .resting).0 == .landing)
        text.beginFrame()
        #expect(atlas.currentOutlineEpoch == .pinned)
        #expect(text.outlinePaths.step(node: 43, frame: .resting).0 == .still)
        text.beginFrame()
        #expect(atlas.currentOutlineEpoch == .settled(idleTrims: 0))
    }

    @Test func referencePaintRetiresMovingCurvesFromThePreviousRenderer() {
        let text = TextSystem()
        let runtime = Runtime(state: (), viewport: Vec2(64, 64), pixelScale: 1, textSystem: text) { _, _ in
            el()
        }
        _ = runtime.frame(at: 0)
        text.outlinePaths.keepMoving(43)
        // A reference paint switches away from direct GPU sampling. Change
        // the viewport to require a real paint rather than an idle replay.
        runtime.setViewport(Vec2(65, 64))
        _ = runtime.frame(at: 0.01)
        #expect(text.outlinePaths.isEmpty)
        #expect(text.outlinePaths.step(node: 43, frame: .resting).0 == .landing)
        runtime.setViewport(Vec2(66, 64))
        _ = runtime.frame(at: 0.02)
        #expect(text.outlinePaths.isEmpty)
        #expect(text.outlinePaths.step(node: 43, frame: .resting).0 == .still)
    }

    @Test func pendingPinnedAndSettledReservations() throws {
        let (atlas, fill) = try fixture()
        let entry = try #require(atlas.placeOutlineMask(width: 16, height: 16, fill: fill))
        let old = atlas.atlas.texels
        atlas.withOutlineStore { $0.drainDirtyRects { _, _, _, _, _ in } }
        #expect(atlas.currentOutlineEpoch == .filling)
        atlas.trimUnused()
        atlas.trimUnused()
        atlas.restOutlines()
        #expect(atlas.hasOutlineRecords && atlas.hasPendingFills)
        #expect(atlas.takeFills().count == 1)
        #expect(atlas.currentOutlineEpoch == .settled(idleTrims: 0))
        atlas.beginFrame(pinnedMask: 1)
        atlas.trimUnused()
        atlas.trimUnused()
        atlas.restOutlines()
        #expect(atlas.hasOutlineRecords && atlas.currentOutlineEpoch == .pinned)
        atlas.beginFrame(pinnedMask: 1, pinOutlines: false)
        let resets = atlas.resets
        let pageGeneration = atlas.pageGen(0)
        atlas.trimUnused()
        #expect(atlas.currentOutlineEpoch == .settled(idleTrims: 1))
        atlas.trimUnused()
        #expect(atlas.currentOutlineEpoch == .empty)
        #expect(atlas.hasGPUMasks(onPage: 0) && !atlas.hasGPUMasks(onPage: 1))
        #expect(atlas.pageGen(0) == pageGeneration && atlas.resets == resets)
        atlas.withOutlineStore { store in
            #expect(store.backing == .gpu && store.rows == 0)
            #expect(store.glyphEntries == 0 && store.hintEntries == 0 && store.sourceBytes == 0)
        }
        #expect(!atlas.hasPendingFills && !atlas.hasAllocatedBacking)
        #expect(atlas.atlas.texels == old)
        #expect(atlas.readMask(page: 0, origin: entry.pixelOrigin, size: entry.pixelSize, recover: false) == nil)
        let recovered = try #require(atlas.readMask(page: 0, origin: entry.pixelOrigin, size: entry.pixelSize, recover: true))
        #expect(recovered.pixels.contains { $0 != 0 })
        for row in 0..<entry.pixelSize.y {
            let start = (entry.pixelOrigin.y + row) * 64 + entry.pixelOrigin.x
            #expect(recovered.pixels[(16 * row)..<(16 * row + 16)].elementsEqual(old[start..<(start + 16)]))
        }
        let sample = atlas.framePages()
        #expect(sample.fills.isEmpty)
        let gen = atlas.withOutlineStore { $0.generation }
        atlas.rowsUploaded(page: 0, rows: (18, 22))
        #expect(atlas.hasGPUMasks)
        atlas.rowsUploaded(page: 0, rows: (17, 18))
        #expect(!atlas.hasGPUMasks)
        #expect(atlas.withOutlineStore { $0.generation } > gen)
        #expect(sample.bases[0].texels == old)
    }

    @Test func staleGpuCompletionCannotRetireAChangedPage() throws {
        let (atlas, fill) = try fixture()
        _ = try #require(atlas.placeOutlineMask(width: 16, height: 16, fill: fill))
        let first = try #require(atlas.framePages().fills.first ?? nil)
        _ = try #require(atlas.placeOutlineMask(width: 16, height: 16, fill: fill))
        let second = try #require(atlas.framePages().fills.first ?? nil)
        #expect(first.receipt !== second.receipt)
        first.curves.acknowledgeUpload()
        first.receipt.acknowledge()
        atlas.restOutlines()
        #expect(!atlas.hasGPUMasks && atlas.hasOutlineRecords)
        second.receipt.acknowledge()
        atlas.restOutlines()
        #expect(atlas.hasGPUMasks && !atlas.hasOutlineRecords)
        let sparse = try #require(atlas.framePages().bases.first?.sparseMasks)
        var stamp = try #require(second.base.sparseMasks?.stamp)
        var scratch: [UInt8] = []
        var count = 0
        stamp.promoted = second.receipt
        #expect(sparse.preserves(stamp))
        sparse.upload(since: stamp, scratch: &scratch) { _, _ in count += 1 }
        #expect(count == 0)
        stamp.promoted = first.receipt
        #expect(!sparse.preserves(stamp))
        sparse.upload(since: stamp, scratch: &scratch) { _, _ in count += 1 }
        #expect(count == 2)
        #expect(sparse.makeTexels() == second.cpuAtlas().texels)
    }

    @Test func immediateRestAndActiveCeilingOnGPUOnly() throws {
        for gpu in [false, true] {
            for atRest in [true, false] {
                let (atlas, fill) = try fixture(rows: atRest ? 6 : 258, gpu: gpu)
                _ = try #require(atlas.placeOutlineMask(width: 16, height: 16, fill: fill))
                atlas.withOutlineStore { $0.drainDirtyRects { _, _, _, _, _ in } }
                #expect(atlas.takeFills().count == 1)
                if atRest { atlas.restOutlines() }
                else { atlas.beginFrame(pinnedMask: 1, pinOutlines: false) }
                #expect(atlas.hasGPUMasks == gpu && atlas.hasOutlineRecords != gpu)
                if gpu {
                    let gen = atlas.withOutlineStore { $0.generation }
                    if atRest { atlas.invalidateOutlines() }
                    else { atlas.setBacking(.cpu) }
                    #expect(!atlas.hasGPUMasks)
                    #expect(atlas.withOutlineStore { $0.generation } > gen)
                }
            }
        }
    }
    #endif
}

#if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
extension OutlineEpochTests {
    @MainActor
    @Test func rendererKeepsPromotedTextureAndReplaysOnAnotherDevice() throws {
        let (atlas, fill) = try fixture()
        _ = try #require(atlas.placeOutlineMask(width: 16, height: 16, fill: fill))
        func frame() -> RenderFrame {
            let pages = atlas.framePages()
            var output = RenderFrame(width: 64, height: 64, srgbBlend: true, clearColor: SIMD4(0, 0, 0, 1),
                                     glyphPages: pages.bases, glyphGeneration: pages.generation,
                                     instances: [
                                        RenderInstance(rect: SIMD4(0, 0, 64, 64), fill: SIMD4(repeating: 1),
                                                       params: SIMD4(0, KIND_GLYPH, 0, 1))
                                     ])
            output.glyphPageFills = pages.fills
            return output
        }
        var reference: [UInt8] = []
        try withTestGLTarget { gl, capture in
            let initial = frame()
            reference = try capture(64, 64) { try gl.draw(initial) }.rgba
            #expect(gl.gpuMaskFillCount == 1)
            #expect(reference.enumerated().contains { $0.offset % 4 == 0 && $0.element > 200 })
            atlas.restOutlines()
            try #require(atlas.hasGPUMasks)
            let bytes = gl.sparseMaskUploadBytes
            let settled = frame()
            #expect(settled.glyphPageFills.isEmpty)
            let next = try capture(64, 64) { try gl.draw(settled) }
            #expect(next.rgba == reference)
            #expect(gl.sparseMaskUploadBytes == bytes && gl.gpuMaskFillCount == 1)
        }
        try withTestGLTarget { gl, capture in
            let migrated = frame()
            let result = try capture(64, 64) { try gl.draw(migrated) }
            #expect(gl.sparseMaskUploadBytes > 0 && gl.gpuMaskFillCount == 0)
            #expect(zip(result.rgba, reference).allSatisfy { abs(Int($0.0) - Int($0.1)) <= 1 })
        }
    }
}
#endif

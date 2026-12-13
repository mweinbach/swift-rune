import Foundation
import RuneRef
import Testing
@testable import Rune

private func compactGlyph(_ index: Int, page: Float = 0, shade: Float = 0.5) -> RenderInstance {
    RenderInstance(rect: SIMD4(Float(index % 20) * 5 + 0.5, Float(index / 20) * 6 + 0.25, 4, 5),
                   fill: SIMD4(shade, 0.1, 0.3, 0.9), params: SIMD4(0, KIND_GLYPH, page, 0.85),
                   uv: SIMD4(Float(index % 8), Float(index % 6), 0, 0), clip: SIMD4(1.25, 0, 97.5, 80))
}

@Suite("Compact gray glyph ABI and upload transactions")
struct CompactGlyphTests {
    @Test func binaryLayoutAndBitExactStyles() throws {
        #expect(WIDE_INSTANCE_BYTES == 128)
        #expect(COMPACT_GLYPH_BYTES == 24 && MemoryLayout<CompactGlyphInstance>.alignment == 4)
        #expect(MemoryLayout<CompactGlyphInstance>.offset(of: \.x) == 0)
        #expect(MemoryLayout<CompactGlyphInstance>.offset(of: \.uvOrigin) == 16)
        #expect(MemoryLayout<CompactGlyphInstance>.offset(of: \.styleIndex) == 20)
        #expect(COMPACT_STYLE_ENTRY_BYTES == 64 && COMPACT_STYLE_BLOCK_BYTES == 4096)
        #expect(MemoryLayout<CompactGlyphStyle>.alignment == 4)
        #expect(MemoryLayout<CompactGlyphStyle>.offset(of: \.fillWords) == 0)
        #expect(MemoryLayout<CompactGlyphStyle>.offset(of: \.clipWords) == 16)
        #expect(MemoryLayout<CompactGlyphStyle>.offset(of: \.fadeWords) == 32)
        #expect(MemoryLayout<CompactGlyphStyle>.offset(of: \.gammaWords) == 48)
        #expect(MemoryLayout<CompactGlyphRun>.stride == 20)
        var first = compactGlyph(3)
        first.fill.x = -0.0
        var second = first
        second.fill.x = 0
        #expect(GlyphStyleKey(first) != GlyphStyleKey(second))
        let style = CompactGlyphStyle(GlyphStyleKey(first))
        #expect(style.fill.x.bitPattern == first.fill.x.bitPattern)
        let words = withUnsafeBytes(of: style) { bytes in
            (0..<16).map { bytes.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self) }
        }
        #expect(words[0] == first.fill.x.bitPattern)
        #expect(words[4] == first.clip.x.bitPattern)
        #expect(words[8] == 0 && words[11] == 0)
        #expect(words[12] == first.params.w.bitPattern)
        #expect(words.suffix(3).allSatisfy { $0 == 0 })
    }

    @Test func lcdPipelineOnlyWarmsForContiguousRootMaskRuns() {
        let count = MIN_COMPACT_GLYPH_RUN
        var items = (0..<count).map { compactGlyph($0) }
        #expect(hasCompactGlyphCandidate(items))
        #expect(!hasCompactLCDCandidate(items))
        for i in items.indices { items[i].radii.x = 2 }
        #expect(hasCompactLCDCandidate(items))
        #expect(!hasCompactLCDCandidate(Array(items.dropLast())))
        let layer = RenderInstance.beginLayer(bounds: SIMD4(0, 0, 64, 64), clip: NO_CLIP, spec: LayerSpec(opacity: 0.9))
        #expect(!hasCompactLCDCandidate([layer] + items + [.endLayer()]))
        #expect(hasCompactLCDCandidate([layer] + items + [.endLayer()] + items))
        for field in [\RenderInstance.radii.w, \.params.x, \.uv.z, \.uv.w, \.params.w] {
            var split = items
            split[count / 2][keyPath: field] = -1
            #expect(!hasCompactLCDCandidate(split))
        }
    }

    @Test func sparseHolesCoalesceOnlyWithinBothWasteBounds() {
        let quarter = [10..<42, 100..<132, 200..<232, 300..<332]
        #expect(!shouldCoalesceWideSpan(0..<511, excluded: quarter))
        #expect(shouldCoalesceWideSpan(0..<512, excluded: quarter))
        #expect(!shouldCoalesceWideSpan(0..<512, excluded: [9..<42] + quarter.dropFirst()))
        #expect(!shouldCoalesceWideSpan(0..<600, excluded: Array(quarter.dropLast())))
        #expect(!shouldCoalesceWideSpan(0..<600, excluded: [10..<30, 30..<50, 50..<70, 70..<90]))
        let maxWaste = [30..<94, 110..<174, 200..<264, 280..<344]
        #expect(shouldCoalesceWideSpan(0..<2048, excluded: maxWaste))
        #expect(!shouldCoalesceWideSpan(0..<2048, excluded: maxWaste + [512..<513]))
        #expect(!shouldCoalesceWideSpan(94..<2048, excluded: maxWaste))
        #expect(shouldCoalesceWideSpan(93..<2048, excluded: maxWaste))
        #expect(!shouldCoalesceWideSpan(0..<512, excluded: [1..<1, 3..<5, 6..<8, 9..<10]))
        var frame = Array(repeating: RenderInstance(), count: 512)
        for hole in quarter {
            for i in hole { frame[i] = compactGlyph(i) }
        }
        let delta = CompactGlyphUpload(previous: nil, baseline: nil, instances: frame,
                                       dirty: [frame.indices], allowed: true)
        #expect(delta.next.wideSkipped == quarter)
        #expect(delta.wideWrites == [0..<512])
    }

    @Test func shortLCDRunsRememberEvaluatedStateUntilEitherGateChanges() {
        let items = (0..<24).map { compactGlyph($0) }
        func change(_ prior: CompactGlyphState?, _ requested: Bool, _ built: Bool,
                    _ stamp: TimeInterval) -> CompactGlyphState {
            CompactGlyphUpload(previous: prior, baseline: nil, instances: items, dirty: [],
                               allowed: true, allowLCD: requested && built, effectiveLCD: requested,
                               lcdPipelineBuilt: built, now: stamp).next
        }
        let first = change(nil, true, false, 1)
        #expect(first.plan.matchesSyncBasis(effectiveLCD: true, lcdPipelineBuilt: false))
        let repeatFrame = change(first, true, false, 2)
        #expect(repeatFrame.lastUpload == 1)
        let promoted = change(repeatFrame, true, true, 3)
        #expect(promoted.lastUpload == 3 && promoted.plan.packedAllowLCD)
        let gray = change(promoted, false, true, 4)
        #expect(gray.lastUpload == 4 && !gray.plan.packedAllowLCD)
        var plan = gray.plan
        plan.clear()
        #expect(plan.syncBasis == .unset)
    }

    @Test func thresholdLayerAndAtlasBoundaries() {
        let glyphs = (0..<8).map { compactGlyph($0) }
        var plan = CompactGlyphPlan()
        let short = Array(glyphs.dropLast())
        #expect(!hasCompactGlyphCandidate(short))
        plan.pack(short)
        #expect(plan.isEmpty && plan.styles.isEmpty)
        #expect(hasCompactGlyphCandidate(glyphs))
        plan.pack(glyphs)
        #expect(plan.runs == [CompactGlyphRun(wideStart: 0, wideEnd: 8, compactStart: 0, styleBlock: 0, page: 0)])
        #expect(plan.glyphs.count == 8 && plan.styleBlocks == 1 && plan.styles.count == 1)
        #expect(plan.glyphs[2].rect == glyphs[2].rect && plan.glyphs[2].uvOrigin == SIMD2(2, 2))
        let layer = RenderInstance.beginLayer(bounds: SIMD4(0, 0, 120, 40), clip: NO_CLIP)
        let nested = [layer, layer] + glyphs + [.endLayer()] + glyphs + [.endLayer()]
        #expect(!hasCompactGlyphCandidate(nested))
        let page = (0..<9).map { compactGlyph($0, page: 2) }
        plan.pack(short + page + nested + glyphs)
        #expect(plan.runs.map(\.wideRange) == [7..<16, 36..<44])
        #expect(plan.runs.map(\.page) == [2, 0])
        #expect(plan.runs.map(\.compactStart) == [0, 9])
        #expect(plan.styleBlocks == 1 && plan.styles.count == 1)
        var rounded = glyphs
        rounded[4].fade.w = 4
        plan.pack(rounded)
        #expect(plan.runs.count == 1 && plan.styles.count == 2)
        #expect(plan.styles[1].fade.w == 4)
    }

    @Test func compactLCDAndFadesKeepSharedStylesAndPainterOrder() {
        var items = (0..<29).map { compactGlyph($0, page: $0 >= 20 ? 1 : 0) }
        let bounds = items[0].clip
        let fade = packFade(width: SIMD4(16, 0, 16, 0), origin: bounds, clip: bounds)
        var second = packFade(width: SIMD4(0, -8, 0, 8), origin: bounds, clip: bounds)
        second.w = packClipRadii(clip: bounds, radii: SIMD4(repeating: 7))
        for i in items.indices {
            items[i].fade = i >= 20 ? second : fade
            if i >= 10 { items[i].radii.x = 1 }
        }
        let logical = classifyLogicalInstances(items)
        #expect(logical.eligibleGrayGlyphInstances == 10 && logical.eligibleLCDGlyphInstances == 19)
        #expect(classifyGlyphInstance(items[10]) == .eligibleLCDGlyph(GlyphStyleKey(items[10])))
        #expect(RunKind.of(items[10]) == .lcdGlyph)
        var bad = items[10]
        bad.params.w = -1
        #expect(classifyGlyphInstance(bad) == .invalidOrOtherGlyph)
        #expect(RunKind.of(bad) == .lcdOutlineGlyph)
        var plan = CompactGlyphPlan()
        plan.pack(items)
        #expect(plan.glyphs.count == 10 && !plan.hasLCDRuns)
        let retained = plan.packFromWithLCD(items, firstDirty: 28, allowLCD: true)
        #expect(retained == 0 && plan.packedAllowLCD && plan.hasLCDRuns)
        #expect(plan.runs.map(\.wideRange) == [0..<10, 10..<20, 20..<29])
        #expect(plan.runs.map(\.isLCD) == [false, true, true])
        #expect(plan.styles.map(\.fade) == [fade, second])
        #expect(plan.glyphs[19].styleIndex == 0 && plan.glyphs[20].styleIndex == 1)
        var segments: [GlyphDrawSegment] = []
        forEachDrawSegment(3..<21, runs: plan.runs) { segments.append($0) }
        #expect(segments.map(\.isLCD) == [false, true, true])
        #expect(segments.last == .compact(wide: 20..<21, compact: 20..<21, styleBlock: 0, isLCD: true))
        var stats = GlyphPackStats()
        stats.recordEmittedDraw(items, run: 10..<20, slot: .lcd, eligibleWindowPass: true, expectedPage: 0)
        #expect(stats.eligibleWholeDrawGlyphs == 10 && stats.eligiblePinnedGlyphs == 10)
        stats.recordEmittedDraw(items, run: 0..<20, slot: .lcd, eligibleWindowPass: true, expectedPage: 0)
        #expect(stats.rejectReasons.subpixelLCD.draws == 1)
        stats.recordEmittedDraw(items, run: 10..<20, slot: .general, eligibleWindowPass: true, expectedPage: 0)
        #expect(stats.rejectReasons.subpixelLCD.draws == 2)
    }

    @Test func incrementalPacksMatchFreshAcrossModeChangesAndBlockBoundaries() {
        var items = (0..<180).map { compactGlyph($0, page: Float($0 / 24), shade: Float($0) / 180) }
        for i in items.indices where (i / 24) % 2 == 1 { items[i].radii.x = 1 }
        var plan = CompactGlyphPlan()
        plan.packWithLCD(items, allowLCD: true)
        for (i, lcd) in [(133, true), (76, false), (179, false), (92, true), (137, true), (48, true)] {
            let old = plan.packedAllowLCD
            items[i].fade.x ^= 0x4800
            let n = plan.packFromWithLCD(items, firstDirty: i, allowLCD: lcd)
            if old != lcd { #expect(n == 0) } else { #expect(n > 0) }
            var fresh = CompactGlyphPlan()
            fresh.packWithLCD(items, allowLCD: lcd)
            #expect(plan.runs == fresh.runs)
            #expect(plan.glyphs == fresh.glyphs)
            #expect(plan.styles == fresh.styles)
            #expect(plan.styleBlocks == fresh.styleBlocks)
        }
        let on = CompactGlyphUpload(previous: nil, baseline: nil, instances: items,
                                  dirty: [items.indices], allowed: true, allowLCD: true)
        let off = CompactGlyphUpload(previous: on.next, baseline: nil, instances: items,
                                   dirty: [], allowed: true, allowLCD: false)
        #expect(!off.next.plan.hasLCDRuns)
        #expect(off.wideWrites == [24..<48, 72..<96, 120..<144, 168..<180])
    }

    @Test func styleOverflowRetriesShortPrefixesAndLeavesShortTailsWide() {
        let many = (0..<80).map { compactGlyph($0, shade: Float($0) / 100) }
        var plan = CompactGlyphPlan()
        plan.pack(many)
        #expect(plan.runs.map(\.wideRange) == [0..<64, 64..<80])
        #expect(plan.runs.map(\.styleBlock) == [0, 1])
        #expect(plan.glyphs[63].styleIndex == 63 && plan.glyphs[64].styleIndex == 0)
        #expect(plan.styleBlocks == 2 && plan.styles.count == 80)
        plan.pack(Array(many.prefix(71)))
        #expect(plan.runs.map(\.wideRange) == [0..<64] && plan.glyphs.count == 64)
        let mixed = Array(many.prefix(60)) + [.zero] + Array(many.suffix(8))
        plan.pack(mixed)
        #expect(plan.runs.map(\.wideRange) == [0..<60, 61..<69])
        #expect(plan.styleBlocks == 2 && plan.styles.count == 72)
        #expect(plan.styles[60] == CompactGlyphStyle())
        #expect(plan.styles[64].fill == mixed[61].fill)
        #expect(plan.glyphs[60].styleIndex == 0 && plan.glyphs.count == 68)
        let big = (0..<1800).map { compactGlyph($0) }
        plan.pack(big)
        let heap = plan.heapBytes
        plan.clear()
        plan.shrinkOversized()
        #expect(plan.heapBytes < heap)
    }

    @Test func visibilityAndRepairPartitionExactRanges() {
        let runs = [CompactGlyphRun(wideStart: 10, wideEnd: 20, compactStart: 0, styleBlock: 0, page: 0),
                    CompactGlyphRun(wideStart: 23, wideEnd: 40, compactStart: 10, styleBlock: 1, page: 2)]
        var segments: [GlyphDrawSegment] = []
        forEachDrawSegment(14..<36, runs: runs) { segments.append($0) }
        #expect(segments == [.compact(wide: 14..<20, compact: 4..<10, styleBlock: 0), .wide(20..<23),
                             .compact(wide: 23..<36, compact: 10..<23, styleBlock: 1)])
        var writes: [Range<Int>] = []
        forEachExcluding(5..<50, excluded: runs.map(\.wideRange)) { writes.append($0) }
        #expect(writes == [5..<10, 20..<23, 40..<50])
        writes.removeAll()
        forEachRepairRange(previous: runs.map(\.wideRange), skipped: [9..<13, 18..<30],
                           flushed: [14..<16, 29..<33], maxLength: 38) { writes.append($0) }
        #expect(writes == [13..<14, 16..<18, 33..<38])
    }

    @Test func exactDeltaAndShadowLifecycle() {
        var sync = CompactGPUSync.unsynced
        #expect(sync.step(.shadowReleased) == .clearShadow && !sync.isSynced)
        #expect(sync.step(.uploadedWithShadow) == .none && sync.isSynced)
        #expect(sync.step(.shadowReleased) == .clearShadow && sync == .syncedIdle)
        #expect(sync.step(.buffersRecreated) == .none && !sync.isSynced)
        #expect(sync.step(.forgotten) == .clearPlanAndShadow && !sync.isSynced)
        var items = (0..<12).map { compactGlyph($0) }
        func update(_ previous: CompactGlyphState?, _ dirty: [Range<Int>], _ allowed: Bool = true) -> CompactGlyphUpload {
            CompactGlyphUpload(previous: previous, baseline: nil, instances: items, dirty: dirty, allowed: allowed, now: 2)
        }
        let all = update(nil, [items.indices])
        #expect(all.glyphWrites == 0..<12 && all.styleWrites == [0..<1] && all.wideWrites.isEmpty)
        let same = update(all.next, [])
        #expect(same.glyphWrites.isEmpty && same.styleWrites.isEmpty && same.wideWrites.isEmpty)
        items[4].rect.x += 0.25
        let moved = update(same.next, [4..<5])
        #expect(moved.glyphWrites == 4..<5 && moved.styleWrites.isEmpty)
        for i in items.indices { items[i].clip.y = -0.0 }
        let retinted = update(moved.next, [items.indices])
        #expect(retinted.glyphWrites.isEmpty && retinted.styleWrites == [0..<1])
        var idle = retinted.next
        idle.trimCPUShadow(at: 3)
        #expect(idle.sync == .syncedWithShadow && idle.plan.glyphs.count == 12)
        idle.trimCPUShadow(at: 5)
        #expect(idle.sync == .syncedIdle && idle.plan.glyphs.isEmpty && idle.wideSkipped == [0..<12])
        let unchanged = update(idle, [])
        #expect(unchanged.glyphWrites.isEmpty && unchanged.wideWrites.isEmpty)
        items[5].rect.x += 0.5
        let rewritten = update(unchanged.next, [5..<6])
        #expect(rewritten.glyphWrites == 0..<12 && rewritten.styleWrites == [0..<1])
        let disabled = update(rewritten.next, [], false)
        #expect(disabled.wideWrites == [0..<12])
        items[6].params.y = KIND_RECT
        let broken = update(rewritten.next, [6..<7])
        #expect(broken.next.plan.isEmpty && broken.wideWrites == [0..<12])
    }
}

#if canImport(CRuneOffscreenGL) || canImport(Metal)
@MainActor
@Suite("Compact gray glyph readback")
struct CompactGlyphGPUTests {
    private func scene(_ count: Int, srgbBlend: Bool = true) -> RenderFrame {
        let bits = (0..<256).map { UInt8(($0 * 71 + 23) & 255) }
        let masks = [R8Atlas(width: 16, height: 16, texels: bits),
                     R8Atlas(width: 16, height: 16, texels: bits.map { 255 - $0 })]
        let items = (0..<count).map { compactGlyph($0) }
        return RenderFrame(width: 104, height: 80, srgbBlend: srgbBlend,
                           clearColor: SIMD4(0.05, 0.05, 0.05, 1), glyphPages: masks, instances: items)
    }

    @Test(arguments: [true, false])
    func lcdAndGrayFadesMatchWideWithOpaqueAndTranslucentRoots(srgb: Bool) throws {
        let gpu = try OffscreenGPURenderer()
        gpu.setGlyphPackTelemetry(true)
        var frame = scene(60, srgbBlend: srgb)
        for index in frame.instances.indices {
            let bounds = frame.instances[index].clip
            let mode: Float = index < 20 ? 0 : Float(1 + index % 4)
            frame.instances[index].radii.x = mode
            frame.instances[index].uv = .zero
            frame.instances[index].fade = packFade(width: SIMD4(10, -8, 0, 9), origin: bounds, clip: bounds)
            if index >= 40 {
                frame.instances[index].fade.w = packClipRadii(clip: bounds, radii: SIMD4(repeating: 15))
            }
        }
        for alpha: Float in [1, 0, 1] {
            frame.clearColor = SIMD4(0.05 * alpha, 0.05 * alpha, 0.05 * alpha, alpha)
            gpu.setCompactGlyphsEnabled(true)
            gpu.resetGlyphPackStats()
            let compact = try gpu.renderOffscreen(frame)
            let stats = gpu.takeGlyphPackStats()
            // Devices without dual-source blending keep their wide LCD pass.
            if alpha == 0 {
                #expect(stats.compactDrawnGlyphs == 20)
            } else {
                #expect(stats.compactDrawnGlyphs == 20 || stats.compactDrawnGlyphs == 60)
            }
            gpu.setCompactGlyphsEnabled(false)
            let wide = try gpu.renderOffscreen(frame)
            #expect(compact.rgba == wide.rgba)
        }
    }

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    @Test(arguments: [false, true])
    func wideAtlasLCDUsesOnlyPureBitmapRuns(srgb: Bool) throws {
        try withTestGLTarget { renderer, render in
            try renderer.prepareFrameProgram()
            guard renderer.prepareOutlineText(lcd: true).lcd else { return }
            renderer.setCompactGlyphsEnabled(false)
            renderer.setWholeFramesReason("wide LCD comparison")
            renderer.pinnedPrograms.enabled = []
            var frame = scene(9, srgbBlend: srgb)
            for index in frame.instances.indices {
                let bounds = frame.instances[index].clip
                frame.instances[index].radii.x = Float(1 + index % 4)
                frame.instances[index].uv = .zero
                frame.instances[index].fade = packFade(width: SIMD4(3, 0, 0, 0), origin: bounds, clip: bounds)
            }
            func read(_ enabled: Bool) throws -> Frame {
                renderer.compactGlyphs.wideLCDEnabled = enabled
                return try render(frame.width, frame.height) { try renderer.draw(frame) }
            }
            let ordinary = try read(false)
            let baseline = renderer.wideLCDAtlasDraws
            let wide = try read(true)
            #expect(wide.rgba == ordinary.rgba)
            #expect(renderer.wideLCDAtlasDraws > baseline)
            let accepted = renderer.wideLCDAtlasDraws

            // No pipeline split is requested. A single gray glyph in the
            // middle means the whole range retains dual-source Windfoil.
            frame.instances[4].radii.x = 0
            let mixedReference = try read(false)
            let mixed = try read(true)
            #expect(mixed.rgba == mixedReference.rgba)
            #expect(renderer.wideLCDAtlasDraws == accepted)

            frame.instances[4].radii.x = 2
            frame.clearColor = .zero
            let translucent = try read(true)
            let translucentReference = try read(false)
            #expect(translucent.rgba == translucentReference.rgba)
            #expect(renderer.wideLCDAtlasDraws == accepted)
        }
    }

    @Test func coldCompactLinkKeepsWidePixelsAndRepairsAfterPromotion() throws {
        try withTestGLTarget { renderer, render in
            let signal = DispatchSemaphore(value: 0)
            // An unchanged window can present the already rendered image.
            // Force the draw to exercise promotion and both buffer transfers.
            renderer.setWholeFramesReason("compact promotion")
            renderer.setFrameWake(Waker { signal.signal() })
            renderer.setGlyphPackTelemetry(true)
            let frame = scene(24)
            let first = try render(frame.width, frame.height) { try renderer.draw(frame) }
            let cold = renderer.takeGlyphPackStats()
            if renderer.compactGlyphs.pending {
                #expect(cold.compactDrawnGlyphs == 0)
                #expect(renderer.asyncPipelinesPending)
                try #require(signal.wait(timeout: .now() + 10) == .success)
                #expect(renderer.takeElementShaderRefresh())
            } else {
                // A driver without parallel links can return a complete state.
                #expect(cold.compactDrawnGlyphs == 24)
            }
            renderer.waitCompactGlyphs()
            #expect(!renderer.compactGlyphs.pending)
            let promoted = try render(frame.width, frame.height) { try renderer.draw(frame) }
            #expect(renderer.takeGlyphPackStats().compactDrawnGlyphs == 24)
            #expect(promoted.rgba == first.rgba)
            renderer.setCompactGlyphsEnabled(false)
            let repaired = try render(frame.width, frame.height) { try renderer.draw(frame) }
            #expect(renderer.takeGlyphPackStats().actualUploadBytes == 24 * 128)
            #expect(repaired.rgba == promoted.rgba)
        }
    }
    #endif

    @Test func compactAndWideMatchAcrossPagesFractionalClipsAndLayers() throws {
        for srgb in [false, true] {
            // Independent devices start with cold wide and compact storage.
            let gpu = try OffscreenGPURenderer()
            gpu.setGlyphPackTelemetry(true)
            var frame = scene(96, srgbBlend: srgb)
            for i in frame.instances.indices {
                frame.instances[i].fill.x = Float(i) / 120
                if i >= 80 { frame.instances[i].params.z = 1 }
            }
            var nested = Array(frame.instances.prefix(8))
            for i in nested.indices { nested[i].rect.y += 40 }
            frame.instances += [.beginLayer(bounds: SIMD4(0, 35, 50, 20), clip: NO_CLIP)]
            frame.instances += nested
            frame.instances.append(.endLayer())
            gpu.setCompactGlyphsEnabled(true)
            gpu.resetGlyphPackStats()
            let compact = try gpu.renderOffscreen(frame)
            let report = gpu.takeGlyphPackStats()
            #expect(report.compactUploadGlyphs == 96 && report.compactUploadBytes == 2304)
            #expect(report.compactStyleUploadBytes == 96 * 64)
            #expect(report.compactDrawnRuns == 3 && report.compactDrawnGlyphs == 96)
            #expect(report.actualUploadInstances == 10)
            gpu.setCompactGlyphsEnabled(false)
            let ordinary = try gpu.renderOffscreen(frame)
            let repaired = gpu.takeGlyphPackStats()
            #expect(repaired.compactDrawnRuns == 0 && repaired.actualUploadInstances == 96)
            #expect(compact.rgba == ordinary.rgba)
        }
    }

    @Test func secondStyleBlockPatchAndPoseRoundTrip() throws {
        let gpu = try OffscreenGPURenderer()
        gpu.setGlyphPackTelemetry(true)
        var frame = scene(80)
        for i in frame.instances.indices { frame.instances[i].fill.x = Float(i) / 100 }
        let first = try gpu.renderOffscreen(frame)
        #expect(gpu.takeGlyphPackStats().compactDrawnRuns == 2)
        frame.instances[70].fill.y = 0.75
        let patch = try gpu.renderOffscreen(frame)
        let report = gpu.takeGlyphPackStats()
        #expect(report.compactStyleUploadBytes == 64 && report.compactUploadBytes == 0)
        #expect(first.rgba != patch.rgba)
        let plan = PosePlan(encodedFrameId: 37, layerId: 15, contentKey: 123,
                            prefixEnd: 0, retainedStart: 0, retainedEnd: 80, totalInstances: 80,
                            projection: .zero, scissorPx: SIMD4(0, 0, 104, 80))
        let input = PoseArmInput(frame: frame, plan: plan)
        #if canImport(Metal)
        let driver = gpu.metal
        #else
        let driver = gpu.gl
        #endif
        driver.stagePoseArm(input)
        let posed = try gpu.renderOffscreen(frame)
        #expect(driver.lastPoseSubmit() == .projectionOnly && driver.isPoseArmed())
        #expect(posed.rgba == patch.rgba)
        #expect(gpu.takeGlyphPackStats().compactUploadBytes == 0)
        let resumed = try gpu.renderOffscreen(frame)
        #expect(!driver.isPoseArmed() && resumed.rgba == patch.rgba)
        #expect(gpu.takeGlyphPackStats().compactDrawnGlyphs == 80)
    }

    @Test func onlyChangedGlyphsAndStylesTransferAndBrokenRunsRepair() throws {
        let gpu = try OffscreenGPURenderer()
        gpu.setGlyphPackTelemetry(true)
        var frame = scene(12)
        let initial = try gpu.renderOffscreen(frame)
        let first = gpu.takeGlyphPackStats()
        #expect(first.logical.eligibleGrayGlyphInstances == 12 && first.compactDrawnRuns == 1)
        #expect(first.actualUploadBytes == 0 && first.compactUploadBytes == 288 && first.compactStyleUploadBytes == 64)
        _ = try gpu.renderOffscreen(frame)
        let noChange = gpu.takeGlyphPackStats()
        #expect(noChange.compactUploadBytes == 0 && noChange.actualUploadBytes == 0)
        frame.instances[4].rect.x += 2
        let moved = try gpu.renderOffscreen(frame)
        let one = gpu.takeGlyphPackStats()
        #expect(one.compactUploadBytes == 24 && one.compactStyleUploadBytes == 0 && one.actualUploadBytes == 0)
        #expect(moved.rgba != initial.rgba)
        for i in frame.instances.indices { frame.instances[i].fill.y = 0.8 }
        _ = try gpu.renderOffscreen(frame)
        let color = gpu.takeGlyphPackStats()
        #expect(color.compactUploadBytes == 0 && color.compactStyleUploadBytes == 64)
        frame.instances[6].roundClip(3)
        _ = try gpu.renderOffscreen(frame)
        let rounded = gpu.takeGlyphPackStats()
        #expect(rounded.compactDrawnRuns == 1 && rounded.actualUploadInstances == 0)
        // Rounded corners are now carried by the compact style. A rotated
        // glyph still breaks this run into two below-threshold pieces.
        frame.instances[6].params.x = 0.1
        let broken = try gpu.renderOffscreen(frame)
        let repaired = gpu.takeGlyphPackStats()
        #expect(repaired.compactDrawnRuns == 0 && repaired.actualUploadInstances == 12)
        gpu.setCompactGlyphsEnabled(false)
        let ordinary = try gpu.renderOffscreen(frame)
        #expect(broken.rgba == ordinary.rgba)
    }
}
#endif

import Testing
@testable import Rune

@Suite("Glyph eligibility and draw-weighted telemetry")
struct GlyphPackTests {
    private func glyph(_ x: Int = 0) -> RenderInstance {
        RenderInstance(rect: SIMD4(Float(x), 0, 8, 10), fill: SIMD4(0.2, 0.3, 0.4, 0.5),
                       params: SIMD4(0, KIND_GLYPH, 0, 1.18), uv: SIMD4(2, 4, 0, 0))
    }

    @Test func grayStyleEligibilityAndFallbackReasons() {
        let base = glyph()
        #expect(classifyGlyphInstance(base, expectedPage: 0) == .eligibleGrayGlyph(GlyphStyleKey(base)))
        #expect(classifyGlyphInstance(base, expectedPage: 2) == .invalidOrOtherGlyph)
        let invalid: [(inout RenderInstance) -> Void] = [
            { $0.rect.y = .nan }, { $0.fill.x = .infinity }, { $0.clip.w = -.infinity },
            { $0.params.z = -1 }, { $0.params.z = .infinity }, { $0.params.z = 0.5 },
            { $0.params.z = Float(UInt32.max) }, { $0.params.w = -1 }, { $0.radii.y = 0.5 },
            { $0.radii.x = .nan }, { $0.border.w = 1 }, { $0.uv.w = .nan },
            { $0.uv.y = 0.25 }, { $0.uv.x = -0.1 }, { $0.uv.y = Float(GlyphAtlas.atlasSize) }
        ]
        for mutate in invalid {
            var g = base
            mutate(&g)
            #expect(classifyGlyphInstance(g) == .invalidOrOtherGlyph)
        }
        var lcd = base
        lcd.radii.x = 0.25
        #expect(classifyGlyphInstance(lcd) == .subpixelLCD)
        lcd.radii.x = 1
        lcd.uv.z = 12
        #expect(classifyGlyphInstance(lcd) == .rotatedOrTransformed)
        var outline = base
        outline.radii.w = 1
        #expect(classifyGlyphInstance(outline) == .rotatedOrTransformed)
        outline.border.w = 2
        #expect(classifyGlyphInstance(outline) == .subpixelLCD)
        var faded = base
        faded.fade = SIMD4(1, 0, 0, 0)
        #expect(classifyGlyphInstance(faded) == .eligibleGrayGlyph(GlyphStyleKey(faded)))
        faded.fade = SIMD4(0, 0, 0, 1)
        #expect(classifyGlyphInstance(faded) == .eligibleGrayGlyph(GlyphStyleKey(faded)))
        #expect(classifyGlyphInstance(.zero) == .nonGlyph(.rect))
    }

    @Test func wholeDrawEligibleBytesIncludeDeduplicatedStyles() {
        var glyphs = (0..<20).map(glyph)
        for i in glyphs.indices where i % 2 == 1 { glyphs[i].params.w = 1.2 }
        var report = GlyphPackStats()
        report.recordEmittedDraw(glyphs, run: glyphs.indices, slot: .pinnedGlyphAtlas,
                                 eligibleWindowPass: true, expectedPage: 0)
        #expect(report.emittedDraws == 1 && report.emittedGlyphInstances == 20)
        #expect(report.eligibleWholeDrawRuns == 1 && report.eligibleWholeDrawGlyphs == 20)
        #expect(report.compactStyleEntries == 2 && report.eligiblePinnedGlyphs == 20)
        #expect(report.eligibleGlyphPct() == 100)
        #expect(report.hypotheticalFixedBlockStyleBytes() == 4096)
        #expect(report.grossGlyphBytesSaved == 2080 && report.netGlyphBytesSaved() == 1952)
        #expect(report.eligibleRunLenHistogram[4] == 1)
        #expect(report.formatSummary().contains("whole_runs=1/20 (100.0%)"))
        let logical = classifyLogicalInstances(glyphs + [.zero])
        #expect(logical.instances == 21 && logical.glyphInstances == 20 && logical.eligibleGrayGlyphInstances == 20)
    }

    @Test func mixedColorLCDOutlineAndClipAreDrawWeighted() {
        var mixed = (0..<6).map(glyph)
        mixed[1].params.y = KIND_IMAGE
        mixed[2].params.y = KIND_RADIAL
        mixed[3].radii.x = 1
        mixed[4].params.x = 0.1
        mixed[5].border.x = 2
        var report = GlyphPackStats()
        report.recordEmittedDraw(mixed, run: mixed.indices, slot: .lcd, eligibleWindowPass: false, expectedPage: 0)
        #expect(report.emittedDraws == 1 && report.emittedGlyphInstances == 4 && report.eligibleGrayGlyphInstances == 1)
        #expect(report.nonEligibleGlyphInstances == 4 && report.eligibleWholeDrawRuns == 0)
        let reasons = report.rejectReasons
        #expect(reasons.subpixelLCD.glyphs == 4 && reasons.rotatedTransformed.draws == 1)
        #expect(reasons.colorEmoji.glyphs == 4 && reasons.gradientClipFade.glyphs == 4)
        #expect(reasons.mixedWithNonGlyph.draws == 1 && reasons.invalidOrOtherGlyph.draws == 1)
        #expect(reasons.nonPlainPass.draws == 1 && reasons.styleTableOverflow.draws == 0)
        #expect(report.netGlyphBytesSaved() == 0 && report.eligibleGlyphPct() == 0)
        var overflow = (0...64).map(glyph)
        for i in overflow.indices { overflow[i].clip.x = Float(i) }
        report.recordEmittedDraw(overflow, run: overflow.indices, slot: .general, eligibleWindowPass: true, expectedPage: 0)
        #expect(report.rejectReasons.styleTableOverflow.glyphs == 65)
        #expect(report.hypotheticalCompactGlyphBytes == 69 * 128)
    }

    @Test func shadowlessRecordsRecorderAndHighWaterMarks() {
        var stats = GlyphPackStats()
        stats.recordShadowAbsentDraw([.rect, .atlasGlyph, .outlineGlyph, .lcdGlyph, .other], run: 0..<6)
        #expect(stats.unmeasuredShadowAbsentDraws == 1 && stats.unmeasuredShadowAbsentInstances == 6)
        #expect(stats.unmeasuredShadowAbsentGlyphs == 3 && stats.eligibleGlyphPct() == nil)
        #expect(stats.formatSummary().contains("unmeasured=1/3"))
        let recorder = GlyphPackRecorder()
        recorder.merge(stats)
        #expect(recorder.snapshot() == GlyphPackStats())
        recorder.setEnabled(true)
        stats.cpuInstancesCapBytes = 120
        recorder.merge(stats)
        stats.cpuInstancesCapBytes = 112
        recorder.merge(stats)
        #expect(recorder.snapshot().cpuInstancesCapBytes == 120)
        #expect(recorder.take().unmeasuredShadowAbsentGlyphs == 6)
        #expect(recorder.snapshot() == GlyphPackStats())
    }

    @Test func pipelineSelectionUsesExactFallbackAndBoundedDrawBudgets() {
        let pins: RenderPipelinePins = [.rect, .glyph, .image, .imageFast, .glyphAtlas, .triangle]
        let glyphs = Array(repeating: RunKind.atlasGlyph, count: 12)
        let kinds: [RunKind] = [.rectLarge] + glyphs + [.fastImageLarge, .lcdGlyph, .unknown]
        let runs = pipelineRuns(kinds, span: 0..<19, pinned: pins, lcdPass: true)
        #expect(runs.map(\.0) == [0..<1, 1..<13, 13..<14, 14..<19])
        #expect(runs.map(\.1) == [.pinnedRect, .pinnedGlyphAtlas, .pinnedImageFast, .lcd])
        #expect(canUsePinned(plainFrame: false, lcdFrame: true, windowTarget: true, sameFormat: true))
        #expect(!canUsePinned(plainFrame: false, lcdFrame: true, windowTarget: false, sameFormat: true))
        let mixed: [RunKind] = [.other, .triangle, .triangle, .other]
        let coalesced = pipelineRuns(mixed, span: mixed.indices, pinned: pins, lcdPass: false, coalescing: true)
        #expect(coalesced.count == 1 && coalesced[0].1 == .general)
        let triangles = Array(repeating: RunKind.triangle, count: 16)
        let pinned = pipelineRuns(triangles, span: triangles.indices, pinned: pins, lcdPass: false, coalescing: true)
        #expect(pinned.count == 1 && pinned[0].1 == .pinnedTriangle)
        let dense = (0..<500).map { $0 % 2 == 0 ? RunKind.rect : .atlasGlyph }
        var visits: [Range<Int>] = []
        let split = emitSpanDraws(dense, span: dense.indices, pinned: pins, lcdPass: false) { range, _ in
            visits.append(range)
        }
        #expect(!split && visits == [dense.indices])
        let tile = dense + [.fastImageLarge] + dense
        var selected: [RunPipeline] = []
        emitSpanDraws(tile, span: tile.indices, pinned: pins, lcdPass: false) { _, slot in selected.append(slot) }
        #expect(selected == [.general, .pinnedImageFast, .general])
        var forced: [Range<Int>] = []
        emitSpanDraws(mixed, span: mixed.indices, pinned: pins, lcdPass: false, forceSplit: true) {
            range, _ in forced.append(range)
        }
        #expect(forced == [0..<1, 1..<3, 3..<4])
    }
}

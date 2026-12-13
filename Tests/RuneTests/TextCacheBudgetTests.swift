import Foundation
import Testing
@testable import Rune

@Suite("Text cache budgets")
struct TextCacheBudgetTests {
    @Test func cacheChargesAndActiveAndIdleLimits() {
        #if os(iOS) || os(Android) || os(WASI) || arch(wasm32)
        #expect(ParagraphState.staleBytes == 384 << 10)
        #expect(ParagraphState.staleParagraphBytes == 96 << 10)
        #expect(ParagraphState.staleElisionBytes == 96 << 10)
        #expect(ParagraphState.staleRunBytes == 96 << 10)
        let expected = 672 << 10
        #else
        #expect(ParagraphState.staleBytes == 4 << 20)
        #expect(ParagraphState.staleParagraphBytes == 512 << 10)
        #expect(ParagraphState.staleElisionBytes == 256 << 10)
        #expect(ParagraphState.staleRunBytes == 256 << 10)
        let expected = 5_120 << 10
        #endif
        let total = ParagraphState.staleBytes + ParagraphState.staleParagraphBytes
            + ParagraphState.staleElisionBytes + ParagraphState.staleRunBytes
        #expect(total == expected)
        #expect(ParagraphState.layoutCost(textBytes: 500) == 21_280)
        #expect(ParagraphState.layoutCost(textBytes: .max) == Int(clamping: UInt32.max))
        #expect(TabularCache.maxTabularTemplates == 128)
        #expect(TabularCache.maxTabularBytes == 1 << 20)
        #expect(GlyphAtlas.colorGlyphBudgetBytes == 8 << 20)
        #expect(GlyphAtlas.colorGlyphIdleBudgetBytes == 1 << 20)
    }

    @Test func runsBelongToOneSystemAndRetainCurrentAndPreviousCommits() {
        let system = TextSystem()
        let independent = TextSystem()
        let style = TextStyle(size: 13)
        func cells(_ run: String, _ owner: TextSystem) -> TextRunCellLayout {
            owner.cachedRunCellLayout(TextRun(run), style: style, pixelScale: 1)
        }
        let run = "This layout belongs to the main window"
        let held = cells(run, system)
        #expect(cells(run, system) === held)
        #expect(cells(run, independent) !== held)
        for i in 0..<215 { _ = cells("One off run for label \(i) and its icon", system) }
        let count = system.runCellLayouts.count
        #expect(count == 216)
        #expect(system.runCellLayouts.bytes > ParagraphState.staleRunBytes)
        system.endCommit()
        system.endCommit()
        #expect(system.runCellLayouts.count == count)
        _ = cells(run, system)
        system.endCommit()
        #expect(system.runCellLayouts.count < count)
        let heldCost = UInt64(ParagraphState.layoutCost(textBytes: run.utf8.count))
        #expect(system.runCellLayouts.bytes <= heldCost + UInt64(ParagraphState.staleRunBytes))
        #expect(cells(run, system) === held)
        system.endCommit()
        system.endCommit()
        system.trimUnused()
        #if !os(iOS) && !os(Android) && !os(WASI) && !arch(wasm32)
        #expect(system.runCellLayouts.count > 1)
        #expect(system.runCellLayouts.bytes <= heldCost + UInt64(ParagraphState.staleRunBytes))
        for _ in 0..<128 { system.endCommit() }
        system.trimUnused()
        #endif
        #expect(system.runCellLayouts.count == 1)
        #expect(system.runCellLayouts.bytes == heldCost)
        #expect(cells(run, system) === held)
        system.releaseHidden()
        #expect(system.runCellLayouts.count == 0)
        #expect(independent.runCellLayouts.count == 1)
    }

    @Test func elisionStaleSweepBudgetsTheDrawnText() {
        let system = TextSystem()
        var style = TextStyle(size: 14)
        style.wrap = .ellipsis
        for i in 0..<330 {
            _ = system.shape(text: "Elision \(i) in a long label with many words",
                             style: style, maxWidth: 112, pixelScale: 1, emitGlyphs: false)
        }
        let before = system.cachedElisionBytes
        #expect(before > ParagraphState.staleElisionBytes)
        system.endCommit()
        system.endCommit()
        #expect(system.cachedElisionBytes == before)
        system.endCommit()
        #expect(system.cachedElisionBytes <= ParagraphState.staleElisionBytes)
        #expect(system.cachedElisionBytes > ParagraphState.staleElisionBytes * 9 / 10)
        system.releaseHidden()
        #expect(system.cachedElisionBytes == 0)
    }

    #if canImport(CRuneDesktopText) && !canImport(CoreText)
    @Test func idleColorTrimKeepsSmallWorkingSetsAndReplayedGlyphs() throws {
        let system = TextSystem()
        let atlas = system.glyphAtlas
        let font = DesktopFont(style: TextStyle(size: 16), span: nil,
                               families: ("Sans", "Mono"), language: nil, scale: 1)
        func entry(_ name: String, _ width: Int, _ height: Int) throws -> GlyphAtlas.ColorGlyphEntry {
            let key = DesktopMaskKey(text: TextUTF8Key(name), font: font, x: 0, y: 0)
            return try #require(atlas.desktopColor(key: key, width: width, height: height) {
                Data(repeating: 0xFE, count: width * height * 4)
            })
        }
        atlas.beginFrame()
        let old = try entry("old", 64, 64)
        let active = try entry("active", 16, 16)
        var glyph = PositionedGlyph(rect: SIMD4(0, 0, 16, 16), uv: .zero,
                                    color: nil, atlasPage: 0, utf8Offset: 0)
        glyph.colorGlyphIndex = active.index
        atlas.beginFrame()
        #expect(system.colorGlyph(for: glyph) == active)
        system.rest()
        #expect(atlas.colorGlyphEntryCount == 2)
        #expect(atlas.colorGlyph(old.index) == old)
        let burst = try entry("burst", 1_024, 512)
        atlas.beginFrame()
        #expect(system.colorGlyph(for: glyph) == active)
        system.trimUnused()
        #expect(atlas.colorGlyphEntryCount == 3)
        #expect(atlas.currentColorGlyphBytes > GlyphAtlas.colorGlyphIdleBudgetBytes)
        system.rest()
        #expect(atlas.colorGlyphEntryCount == 1)
        #expect(atlas.currentColorGlyphBytes == 16 * 16 * 4)
        #expect(atlas.colorGlyph(old.index) == nil && atlas.colorGlyph(burst.index) == nil)
        #expect(system.colorGlyph(for: glyph) == active)
    }
    #endif
}

extension TextCacheBudgetTests {
    @Test func softTrimKeepsHeldAndLatestLayoutsAndShrinksTheTable() throws {
        let system = TextSystem()
        func layout(_ text: String) -> TextLayoutBox {
            system.layoutKeyed(text: text, style: TextStyle(size: 14), maxWidth: 400,
                               pixelScale: 1, emitGlyphs: false)
        }
        var held: TextLayoutBox? = layout("Externally held layout")
        let oldKey = try #require(held?.shapeKey)
        for i in 0..<300 { _ = layout("Unmounted row " + String(i)) }
        system.endCommit()
        let current = layout("Current view")
        system.endCommit()
        #expect(system.cachedLayoutCount == 302)
        system.trimUnused()
        #if !os(iOS) && !os(Android) && !os(WASI) && !arch(wasm32)
        #expect(system.cachedLayoutCount == 302)
        for _ in 0..<128 {
            _ = layout("Current view")
            system.endCommit()
        }
        system.trimUnused()
        #endif
        #expect(system.cachedLayoutCount == 2)
        #expect(system.cachedLayoutCapacity <= 128)
        #expect(system.cachedLayoutBox(for: oldKey) === held)
        #expect(system.cachedLayoutBox(for: current.shapeKey) === current)
        held = nil
        system.trimUnused()
        #expect(system.cachedLayoutCount == 1)
        #expect(system.cachedLayoutBox(for: oldKey) == nil)
        #expect(system.cachedLayoutBox(for: current.shapeKey) === current)
        system.endCommit()
        system.rest()
        #expect(system.cachedLayoutCount == 0)
    }

    @Test func aClosedViewReclaimsSubFourMiBOfLayoutsWithoutEvictingMountedText() {
        let system = TextSystem()
        func layout(_ text: String, width: Float = 400) -> TextLayoutBox {
            system.layoutKeyed(text: text, style: TextStyle(size: 14), maxWidth: width,
                               pixelScale: 1, emitGlyphs: false)
        }
        let held = layout("Mounted memoized label that must survive cold trim")
        let body = String(repeating: "fn render_code_line(idx: usize, payload: &str) -> usize { payload.len() + idx } ", count: 4)
        let target: UInt64 = ParagraphState.keepsWarmLayouts ? 3_850_000 : 128 << 10
        for i in 0..<1_024 {
            if system.cachedLayoutBytes >= target { break }
            _ = layout("Line \(i) " + body, width: 600)
        }
        system.endCommit()
        let current = layout("Current mounted caption")
        system.endCommit()
        system.rememberIntrinsicWidths((min: 6, max: 24), for: held.shapeKey, probe: held)
        #expect(system.intrinsicWidths(for: held.shapeKey) != nil)
        let before = system.cachedLayoutBytes
        #expect(before >= target)
        if ParagraphState.keepsWarmLayouts {
            #expect(before <= UInt64(ParagraphState.staleBytes))
            system.trimUnused()
            #expect(system.cachedLayoutBytes == before)
        }

        _ = layout(String(repeating: "x", count: (16 << 10) + 256), width: 600)
        system.endCommit()
        _ = layout("Current mounted caption")
        system.endCommit()
        system.trimAfterViewClose()
        #expect(system.cachedLayoutBytes <= (512 << 10) + (64 << 10))
        #expect(system.cachedLayoutBytes < before)
        #expect(system.featureCache.shapeScratchCapacity == 0)
        #expect(system.intrinsicWidths(for: held.shapeKey) == nil)
        #expect(system.cachedLayoutBox(for: held.shapeKey) === held)
        #expect(system.cachedLayoutBox(for: current.shapeKey) === current)
        if !ParagraphState.keepsWarmLayouts { #expect(system.cachedLayoutCount == 2) }
        let retained = system.cachedLayoutBytes
        system.trimAfterViewClose()
        #expect(system.cachedLayoutBytes == retained)
    }

    @Test func secureTransitionAlsoRedactsCachedRunCells() {
        let system = TextSystem()
        let style = TextStyle(size: 14)
        let value = "field changing to secure"
        let old = system.layoutKeyed(text: value, style: style, maxWidth: 400,
                                     pixelScale: 1, emitGlyphs: false)
        _ = system.runLayout(TextRun(value), style: style)
        _ = system.runLayout(TextRun("public"), style: style)
        #expect(system.runCellLayouts.count == 2)
        system.redactPreviousLayout(old.shapeKey, field: 1)
        #expect(system.runCellLayouts.count == 1)
        #expect(system.runCellLayouts.bytes == ParagraphState.layoutCost(textBytes: "public".utf8.count))
    }
}

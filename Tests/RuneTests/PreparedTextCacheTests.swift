import Foundation
import RuneMotion
import Testing
@testable import Rune

@Suite("Prepared text layout cache")
struct PreparedTextCacheTests {
    private func layout(_ text: String, in system: TextSystem) -> TextLayoutBox {
        system.layoutKeyed(text: text, style: TextStyle(size: 16), maxWidth: 160,
                           pixelScale: 1, emitGlyphs: false)
    }

    @Test("Surviving virtual labels replay their masks across remounts with fresh-frame output")
    func survivingVirtualLabelsKeepTheirDraws() {
        func app() -> Runtime<Int> {
            let runtime = Runtime(state: 0, viewport: Vec2(360, 220), pixelScale: 1) { version, _ in
                col().key("scroll").sizeFull().scrollY().child(
                    col().key("items").wFull().virtualRows(1_000, 20, key: { _, i in "r\(i)" }) { _, i in
                        rich([TextSpan("value \(i) ", color: .white), TextSpan("v\(version)")])
                            .size(300, 20).pl(8).noWrap().selectable()
                    }
                )
            }
            runtime.textSystem.smoothing = .off
            return runtime
        }
        let retained = app(), fresh = app()
        var reusedAcrossRemount = false
        for step in 0..<30 {
            let t = Double(step) / 60
            if step > 0 {
                for runtime in [retained, fresh] {
                    runtime.wheel(WheelEvent(dy: -60), at: Vec2(50, 100), now: t)
                }
            }
            if step == 15 {
                for runtime in [retained, fresh] {
                    runtime.update(at: t) { version, tx in version += 1; tx.instant() }
                }
            }
            let prior = retained.labelDraws
            let commits = retained.viewCommitCount, builds = retained.viewCallCount
            fresh.labelDraws.removeAll()
            let a = retained.renderFrame(at: t), b = fresh.renderFrame(at: t)
            #expect(a.instances == b.instances)
            #expect(a.marks == b.marks)
            if retained.viewCommitCount > commits, retained.viewCallCount == builds {
                for (id, next) in retained.labelDraws {
                    guard let previous = prior[id] else { continue }
                    reusedAcrossRemount = reusedAcrossRemount || previous.draws.withUnsafeBufferPointer { lhs in
                        next.draws.withUnsafeBufferPointer { rhs in lhs.baseAddress == rhs.baseAddress }
                    }
                }
            }
        }
        #expect(reusedAcrossRemount)
    }

    @Test func changingRichKeyAttributesPreservesDictionaryLookup() {
        let style = TextStyle(size: 17)
        let shape = TextShapeKey(authText: "mix", spans: nil, pills: [], style: style,
                                 pixelScale: 2, fontEpoch: 1, languageTag: nil, maxWidth: 80)
        var changed = shape
        changed.spans = [TextSpan("mix", italic: true)]
        changed.style.size = 20
        let rebuilt = TextShapeKey(authText: "mix", spans: [TextSpan("mix", italic: true)], pills: [],
                                   style: TextStyle(size: 20), pixelScale: 2, fontEpoch: 1,
                                   languageTag: nil, maxWidth: 80)
        #expect(changed == rebuilt)
        #expect([changed: 1][rebuilt] == 1)
        #expect([shape: 1][rebuilt] == nil)
    }

    @Test func retainedLabelChecksRasterScaleAndAuthoredBytes() {
        let system = TextSystem()
        let value = "café"
        let label: El<Void> = text(value).font(TextStyle(size: 16, wrap: .noWrap))
        let original = ElDisplayResolver.resolveText(el: label, rawText: value, isSecure: false)
        let measured = system.layoutKeyed(text: value, style: original.style, maxWidth: nil, pixelScale: 2, emitGlyphs: false)
        let window = TextRasterWindow(lowerY: -1, upperY: 100)
        let promoted = original.retainedGlyphLayout(in: measured, using: system, maxWidth: nil, pixelScale: 2, window: window)
        let box = system.layoutKeyed(text: value, style: original.style, maxWidth: nil, pixelScale: 2, emitGlyphs: true)
        #expect(promoted === box)
        #expect(!measured.hasGlyphs)
        #expect(original.retainedGlyphLayout(in: box, using: system, maxWidth: nil, pixelScale: 2, window: window) != nil)
        #expect(original.retainedGlyphLayout(in: box, using: system, maxWidth: nil, pixelScale: 1, window: window) == nil)
        let alternate = ElDisplayResolver.resolveText(el: label, rawText: "cafe\u{301}", isSecure: false)
        #expect(alternate.retainedGlyphLayout(in: box, using: system, maxWidth: nil, pixelScale: 2, window: window) == nil)
        _ = system.setLanguage(system.language == "ja" ? "ar" : "ja")
        #expect(original.retainedGlyphLayout(in: box, using: system, maxWidth: nil, pixelScale: 2, window: window) == nil)
    }

    #if canImport(CoreText) && canImport(CoreGraphics)
    @Test func unwrappedLineKeepsNativeSelectionAndGlyphsAcrossWidths() throws {
        let system = TextSystem()
        let spans = [TextSpan("fi e\u{301}\t", color: .srgb(0.2, 0.3, 0.4), monospace: true),
                     TextSpan("אב 🧩", italic: true)]
        let sample = spans.map(\.text).joined()
        let style = TextStyle(size: 15, align: .trailing, wrap: .noWrap, fontSmoothing: system.smoothing)
        let measured = system.layoutKeyed(text: sample, spans: spans, style: style, maxWidth: 170,
                                          pixelScale: 2, emitGlyphs: false)
        let resized = try #require(system.rebreakOwned(measured, maxWidth: 92, emitGlyphs: true))
        let reference = system.shape(text: sample, spans: spans, style: style, maxWidth: 92,
                                     pixelScale: 2, bypassCache: true)
        #expect(resized.shaped.size == reference.size)
        #expect(resized.shaped.glyphs == reference.glyphs)
        #expect(resized.shaped.lineBaselinesPx == reference.lineBaselinesPx)
        let original = try #require(measured.shaped.lineStrings.first?.ctLine)
        let after = try #require(resized.shaped.lineStrings.first?.ctLine)
        #expect(after === original)
        for offset in 0...sample.utf8.count {
            #expect(system.caretRect(in: resized.shaped, utf8Offset: offset, upstream: false, pixelScale: 2) ==
                    system.caretRect(in: reference, utf8Offset: offset, upstream: false, pixelScale: 2))
        }
    }

    @Test func fillingMeasuredGlyphsPreservesBaselinesClustersAndMasks() throws {
        let system = TextSystem()
        let sample = "A fi e\u{301} 漢字\nA ثاني 🧩"
        let style = TextStyle(size: 16, wrap: .wrap)
        let width: Float = 85
        let measured = system.layoutKeyed(text: sample, style: style, maxWidth: width,
                                          pixelScale: 2, emitGlyphs: false)
        let direct = system.layoutKeyed(text: sample, style: style, maxWidth: width,
                                        pixelScale: 2, emitGlyphs: true, keep: .owned)
        let filled = system.layoutKeyed(text: sample, style: style, maxWidth: width,
                                        pixelScale: 2, emitGlyphs: true)
        #expect(filled.shaped.glyphs == direct.shaped.glyphs)
        #expect(filled.shaped.lineGlyphRanges == direct.shaped.lineGlyphRanges)
        #expect(filled.shaped.lineBaselinesPx == direct.shaped.lineBaselinesPx)
        let original = try #require(measured.shaped.lineStrings.first?.ctLine)
        let painted = try #require(filled.shaped.lineStrings.first?.ctLine)
        #expect(original === painted)
        #expect(!measured.hasGlyphs)
    }
    #endif

    @Test func budgetEvictsTheOldestPassAndItsReusableShape() {
        let system = TextSystem()
        let initial = system.layoutKeys()
        let oldest = layout("one", in: system).shapeKey
        #expect(system.keepPrepared(since: initial) == 1)
        let next = system.layoutKeys()
        let latest = layout("two", in: system).shapeKey
        // Upstream counts 1,280 bytes per layout and 40 bytes per UTF-8 byte.
        #expect(system.keepPrepared(since: next, budget: 1_280 + 3 * 40) == 1)
        #expect(system.layoutKeys() == [latest])
        let shaped = system.shapedCount
        #expect(layout("two", in: system).shapeKey == latest)
        #expect(system.shapedCount == shaped)
        #expect(layout("one", in: system).shapeKey == oldest)
        #expect(system.shapedCount == shaped + 1)
    }

    @Test func preparingAnotherWidthKeepsBothBreaksForMounting() {
        let system = TextSystem()
        let words = "A mounted view and a later view can use this text at two different widths."
        func atWidth(_ width: Float) -> TextLayoutBox {
            system.layoutKeyed(text: words, style: TextStyle(size: 16, wrap: .wrap), maxWidth: width,
                               pixelScale: 1, emitGlyphs: false)
        }
        let wide = atWidth(380)
        let lines = wide.shaped.lineCount
        #expect(system.prepareLayouts { _ = atWidth(90) } == 1)
        #expect(system.prepareLayouts { _ = atWidth(90) } == 0)
        let shaped = system.shapedCount
        let rebroken = system.rebrokenCount
        let narrow = atWidth(90)
        #expect(narrow !== wide)
        #expect(narrow.shaped.lineCount > lines)
        #expect(atWidth(380) === wide)
        #expect(wide.shaped.lineCount == lines)
        #expect(atWidth(90) === narrow)
        #expect(system.shapedCount == shaped)
        #expect(system.rebrokenCount == rebroken)
        withExtendedLifetime((wide, narrow)) {
            system.rest()
            #expect(system.cachedLayoutCount == 2)
        }
    }

    @Test func budgetProtectsOrdinaryAndExternallyHeldLayouts() {
        let system = TextSystem()
        let ordinary = layout("already cached", in: system).shapeKey
        let initial = system.layoutKeys()
        var held: TextLayoutBox? = layout("held by the mounted view", in: system)
        let heldKey = held!.shapeKey
        _ = layout("scratch only", in: system)
        withExtendedLifetime(held) {
            #expect(system.keepPrepared(since: initial, budget: 0) == 2)
            #expect(system.layoutKeys() == [ordinary, heldKey])
            system.rest()
            #expect(system.layoutKeys() == [ordinary, heldKey])
        }
        held = nil
        system.rest()
        #expect(system.layoutKeys() == [ordinary])
    }

    @Test func oldBoxesRefreshResidentReplacementsAndEveryPreparedWidth() throws {
        let system = TextSystem()
        let style = TextStyle(size: 16, wrap: .wrap)
        func width(_ width: Float) -> TextLayoutBox {
            system.layoutKeyed(text: "some text that wraps", style: style, maxWidth: width, pixelScale: 1, emitGlyphs: true)
        }
        let old = width(100)
        system.forgetRasterState()
        let replacement = try #require(system.cachedLayoutBox(for: old.shapeKey))
        #expect(replacement !== old)
        typealias Record = RetainedLayoutCoordinator.TextLayoutRecord
        var mounted = [NodeId: Record]()
        let exiting = [NodeId(1): Record(box: old, isInput: false)]
        for _ in 0..<4 { system.endCommit(mounted: mounted.values, exiting: exiting.values) }
        system.rest()
        #expect(system.cachedLayoutBox(for: old.shapeKey) === replacement)
        #expect(replacement.lastUsedCommit == 3)
        #expect(system.prepareLayouts { _ = width(35) } == 1)
        let alternate = try #require(system.cachedLayoutBox(for: old.shapeKey, matchingWidth: 35))
        mounted = [NodeId(2): Record(box: alternate, isInput: false), NodeId(3): Record(box: alternate, isInput: false)]
        for _ in 0..<64 { system.endCommit(mounted: mounted.values, exiting: exiting.values) }
        #expect(alternate.lastUsedCommit == 67)
        #expect(system.cachedLayoutBox(for: old.shapeKey)?.lastUsedCommit == 67)
        system.clearLayoutCaches()
        let newBox = width(100)
        for _ in 0..<4 { system.endCommit(mounted: mounted.values, exiting: exiting.values) }
        system.rest()
        #expect(system.cachedLayoutBox(for: old.shapeKey) === newBox)
        #expect(newBox.lastUsedCommit == 71)
        system.supersede(old.shapeKey)
        let reinserted = width(100)
        for _ in 0..<4 { system.endCommit(mounted: mounted.values, exiting: exiting.values) }
        system.rest()
        #expect(system.cachedLayoutBox(for: old.shapeKey) === reinserted)
        #expect(reinserted.lastUsedCommit == 75)

        system.invalidateWindowFontFaces()
        let otherFont = width(100)
        #expect(otherFont.shapeKey != old.shapeKey)
        for _ in 0..<4 { system.endCommit(mounted: mounted.values, exiting: exiting.values) }
        system.rest()
        #expect(system.cachedLayoutBox(for: otherFont.shapeKey) == nil)
    }

    @Test func commitBudgetKeepsActiveWidthsAndProtectsTheCurrentAndPreviousCommits() {
        let system = TextSystem()
        let style = TextStyle(size: 16, wrap: .wrap)
        func width(_ width: Float) -> TextLayoutBox {
            system.layoutKeyed(text: "a label with two prepared widths", style: style, maxWidth: width,
                               pixelScale: 1, emitGlyphs: false)
        }
        let mounted = width(180)
        #expect(system.prepareLayouts { _ = width(35) } == 1)
        let alternate = width(35)
        let active: Set<TextShapeKey> = [mounted.shapeKey]
        let oldest = layout("oldest", in: system)
        system.endCommit(activeKeys: active)
        // Keep a single view larger than the desktop 4 MiB as well as the mobile
        // 384 KiB budget. Like rune-text's quality_tests, pad each label.
        let padding = String(repeating: "x", count: 80)
        let labels = (0..<1_500).map { String(format: "label %04d ", $0) + padding }
        func show() { for label in labels { _ = layout(label, in: system) } }
        show()
        let all = system.cachedLayoutCount
        for _ in 0..<2 {
            system.endCommit(activeKeys: active)
            #expect(system.cachedLayoutCount == all)
            #expect(system.cachedLayoutBox(for: oldest.shapeKey) === oldest)
        }
        let recent = layout("just mounted", in: system)
        system.endCommit(activeKeys: active)
        #expect(system.cachedLayoutBox(for: oldest.shapeKey) == nil)
        #expect(system.cachedLayoutBox(for: recent.shapeKey) === recent)
        #expect(width(180) === mounted)
        #expect(width(35) === alternate)
        #expect(alternate.lastUsedCommit == mounted.lastUsedCommit)
        let staleCount = system.cachedLayoutCount - 3
        let labelCost = ParagraphState.layoutCost(textBytes: labels[0].utf8.count)
        #expect(staleCount == ParagraphState.staleBytes / labelCost)
        let before = system.shapedCount
        show()
        #expect(Int(system.shapedCount - before) == labels.count - staleCount)
        for _ in 0..<2 {
            system.endCommit(activeKeys: active)
            #expect(system.cachedLayoutCount == labels.count + 3)
        }
    }

    @Test func commitBudgetKeepsRecentStaleLabelsAcrossAReturn() {
        let system = TextSystem()
        let padding = String(repeating: "x", count: 80)
        func label(_ i: Int) -> String { String(format: "label %04d ", i) + padding }
        let first = layout(label(0), in: system)
        system.endCommit()
        for i in 1..<1_500 {
            _ = layout(label(i), in: system)
            system.endCommit()
        }
        let last = layout(label(1_499), in: system)
        for _ in 0..<8 { system.endCommit() }
        let cost = system.cachedLayoutCount * last.cacheCost
        #expect(cost <= ParagraphState.staleBytes)
        #expect(cost > ParagraphState.staleBytes * 9 / 10)
        #expect(system.cachedLayoutBox(for: first.shapeKey) == nil)
        let shaped = system.shapedCount
        #expect(layout(label(1_499), in: system) === last)
        #expect(system.shapedCount == shaped)
    }

    @Test func windowRasterChangesTheFootprintWhileTheCacheChargeStaysWithTheText() throws {
        let system = TextSystem()
        let style = TextStyle(size: 16, wrap: .wrap)
        let measured = system.layoutKeyed(text: "first e\u{301} ink\nsecond row", style: style,
                                          maxWidth: 120, pixelScale: 1, emitGlyphs: false)
        let charge = measured.cacheCost
        let unpainted = measured.estimatedBytes
        let partial = system.layoutKeyed(text: measured.authText, style: style, maxWidth: 120, pixelScale: 1,
                                         emitGlyphs: true, rasterWindow: TextRasterWindow(lowerY: 0, upperY: 20))
        try #require(!partial.shaped.glyphs.isEmpty)
        let painted = measured.estimatedBytes
        #expect(painted > unpainted)
        partial.shaped.glyphs.removeLast()
        #expect(measured.estimatedBytes == painted - MemoryLayout<PositionedGlyph>.stride)
        #expect(measured.cacheCost == charge)
    }

    @Test func cutoffCommitKeepsSmallerLayoutsThatFitItsRemainingRoom() {
        let system = TextSystem()
        let oldest = layout("oldest", in: system)
        system.endCommit()
        let small = layout("é", in: system)
        let large = layout(String(repeating: "界", count: 60), in: system)
        #expect(small.cacheCost == 1_280 + 2 * 40)
        #expect(large.cacheCost == 1_280 + 180 * 40)
        system.endCommit()
        // Leave room for the small entry only, independent of platform budget.
        let charge = ParagraphState.layoutCost(textBytes: "young row 000000".utf8.count)
        let young = (ParagraphState.staleBytes - small.cacheCost) / charge
        let room = ParagraphState.staleBytes - young * charge
        #expect(room >= small.cacheCost && room < large.cacheCost)
        for i in 0..<young { _ = layout(String(format: "young row %06d", i), in: system) }
        for _ in 0..<3 { system.endCommit() }
        #expect(system.cachedLayoutBox(for: oldest.shapeKey) == nil)
        #expect(system.cachedLayoutBox(for: large.shapeKey) == nil)
        #expect(system.cachedLayoutBox(for: small.shapeKey) === small)
        #expect(system.cachedLayoutCount == young + 1)
    }

    @Test func aPassOverBudgetReleasesItsLargestLooseLayoutFirst() {
        let system = TextSystem()
        let before = system.layoutKeys()
        _ = layout("a sizeable paragraph", in: system)
        let small = layout("hi", in: system).shapeKey
        let medium = layout("hello", in: system).shapeKey
        #expect(system.keepPrepared(since: before, budget: 2 * 1_280 + 7 * 40) == 3)
        #expect(system.layoutKeys() == [small, medium])
        #expect(system.keepPrepared(since: system.layoutKeys()) == 0)
    }

    @Test func speculativeElisionProbesLeaveNoUnbudgetedMeasureOrRunEntries() {
        let system = TextSystem()
        var clipped = TextStyle(size: 16)
        clipped.wrap = .ellipsis
        _ = system.measure("already displayed", style: clipped, maxWidth: 40, pixelScale: 1)
        let before = [system.cachedMeasureCount, system.cachedShapedTextCount,
                      system.cachedElisionCount, system.cachedTypesetterCount]
        _ = system.prepareLayouts {
            for index in 0..<12 {
                let value = "Hidden paragraph with several words \(index)"
                _ = system.measure(value, style: clipped, maxWidth: 40, pixelScale: 1)
                _ = system.shape(text: value, style: clipped, maxWidth: 40,
                                 pixelScale: 1, emitGlyphs: false)
            }
        }
        #expect([system.cachedMeasureCount, system.cachedShapedTextCount,
                 system.cachedElisionCount, system.cachedTypesetterCount] == before)
    }

    @Test func runSliceAndItsContainersUseThePaintedFirstBaseline() throws {
        let run = TextRun("AV")
        let style = TextStyle(size: 18, weight: 500, lineHeight: 26)
        for scale: Float in [1, 2] {
            let rt = Runtime<Void>(state: (), viewport: Vec2(280, 60), pixelScale: scale) { _, _ in
                row().key("cells").itemsStart().child(
                    text("A").key("first").font(style).noWrap().advanceIn(run, at: 0).opacity(0)
                ).child(
                    text("V").key("next").font(style).noWrap().advanceIn(run, at: 1)
                )
            }
            _ = rt.renderFrame(at: 0)
            let measured = try #require(rt.textSystem.shapeRunSlice(run, at: 0, style: style,
                pixelScale: scale, emitGlyphs: false))
            let painted = try #require(rt.textSystem.shapeRunSlice(run, at: 0, style: style, pixelScale: scale))
            #expect(measured.lineBaselinesPx == painted.lineBaselinesPx)
            let expected = try #require(painted.lineBaselinesPx.first) / scale
            for key in ["first", "next", "cells"] {
                let info = try #require(rt.element(byKey: key))
                let baseline = try #require(info.baseline)
                #expect(abs(baseline - info.rect[1] - expected) < 0.01)
            }
        }
    }

    @Test func advanceInRunReusesItsPreparedClustersAtTheSameScale() throws {
        let system = TextSystem()
        let run = TextRun("AV e\u{301} אב")
        let style = TextStyle(size: 18)
        var cluster: TextRunCellLayout?
        #expect(system.prepareLayouts {
            cluster = system.cachedRunCellLayout(run, style: style, pixelScale: 2)
        } == 1)
        let prepared = try #require(cluster)
        #expect(system.cachedRunCellLayout(run, style: style, pixelScale: 2) === prepared)
        #expect(system.cachedRunCellLayout(run, style: style, pixelScale: 1) !== prepared)
        #expect(system.glyphAtlas.rasterized == 0)
        system.rest()
        #expect(system.cachedLayoutCount == 0)
        #expect(system.cachedRunCellLayout(run, style: style, pixelScale: 2) !== prepared)
    }

    @Test func preparedRunMountsWithTheSameGraphemeAdvancesAndFrame() throws {
        let run = TextRun("AVe\u{301}Z")
        let view: Runtime<Bool>.ViewFn = { _, _ in
            row().children([0, 1, 2, 5].map { byte in
                text("").key("cell-\(byte)").advanceIn(run, at: byte)
            })
        }
        let root: Runtime<Bool>.ViewFn = { opened, cx in opened ? view(opened, &cx) : el() }
        let size = Vec2(280, 80)
        let warm = Runtime(state: false, viewport: size, view: root)
        let cold = Runtime(state: false, viewport: size, view: root)
        _ = warm.frame(at: 0)
        _ = cold.frame(at: 0)
        let glyphs = warm.textSystem.glyphAtlas.rasterized
        #expect(warm.prepareText(view, size: size) > 0)
        #expect(warm.prepareText(view, size: size) == 0)
        #expect(warm.textSystem.glyphAtlas.rasterized == glyphs)
        let shaped = warm.textSystem.shapedCount
        warm.update(at: 0.1) { state, _ in state = true }
        cold.update(at: 0.1) { state, _ in state = true }
        #expect(warm.frame(at: 0.1).primitives == cold.frame(at: 0.1).primitives)
        for byte in [0, 1, 2, 5] {
            let warmed = try #require(warm.element(byKey: "cell-\(byte)"))
            let direct = try #require(cold.element(byKey: "cell-\(byte)"))
            #expect(warmed.rect == direct.rect)
        }
        #expect(warm.textSystem.shapedCount == shaped)
    }
}

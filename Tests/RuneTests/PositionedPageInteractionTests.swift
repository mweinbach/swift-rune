import Testing
@testable import Rune

@Suite("Positioned page interaction")
@MainActor
struct PositionedPageInteractionTests {
    private let color = Color.rgba8(42, 139, 67)
    private var page: PositionedText {
        PositionedText.new("aé中", rects: [[1, 2, 6, 10], [7, 2, 7, 10], [80, 2, 12, 10]])
            .viewBox(100, 40)
    }

    @Test func explicitEntriesAlsoReachTheNativeRenderer() {
        let entries = PositionedText(entries: [.init(text: "Hi", x: 8, y: 10, style: .init(size: 14))])
        let rt = Runtime(state: entries, viewport: Vec2(200, 120)) { value, _ in
            positionedText(value).sizeFull()
        }
        let frame = rt.renderFrame(at: 0)
        #expect(frame.instances.contains { $0.params.y == KIND_GLYPH })
    }

    @Test func hitSelectionLinkAndPaintAgreeAcrossColumns() throws {
        let color = self.color
        let rt = Runtime(state: page, viewport: Vec2(220, 100), pixelScale: 2) { page, _ in
            positionedText(page).key("page").sizeFull().p(10)
                .selectionColor(color).link(TextLink(1..<6, id: "source"))
        }
        _ = rt.frame(at: 0)
        rt.dispatchFocus(true, at: 0.001)
        let i = try #require(rt.a11yTargetIndex("page"))
        let node = rt.flatNodes[i]
        #expect(rt.textOffsetAt("page", x: 25, y: 20) == 1)
        #expect(rt.selectableHitOffset(node: node, windowPos: Vec2(37, 20)) == 3)
        #expect(rt.selectableHitOffset(node: node, windowPos: Vec2(191, 20)) == 6)
        #expect(rt.linkIndex(atPath: node.path, at: Vec2(25, 20)) == 0)
        #expect(rt.linkIndex(atPath: node.path, at: Vec2(119, 20)) == nil)
        #expect(rt.linkIndex(atPath: node.path, at: Vec2(180, 20)) == 0)
        #expect(rt.linkBoxesByPath[node.path]?.first?.sliceText == "é中")
        rt.update { _, tx in tx.selectText("page", range: 1..<6) }
        let frame = rt.frame(at: 0.01)
        #expect(rt.currentTextSelection()?.text == "é中")
        #expect(rt.computeSelectionBoxes() == [[24, 14, 14, 20], [170, 14, 24, 20]])
        let fills = frame.primitives.filter { $0.fill == color.simd4(srgb: rt.srgbBlend) }
        #expect(fills.map(\.rect) == [SIMD4(48, 28, 28, 40), SIMD4(340, 28, 48, 40)])
        #expect(fills.allSatisfy { $0.radii == SIMD4(repeating: 4) })
        let native = rt.renderFrame(at: 0.02)
        #expect(native.instances.filter { $0.fill == color.simd4(srgb: native.srgbBlend) }.map(\.rect) == fills.map(\.rect))
        #expect(!frame.primitives.contains { $0.kind == .glyph })
    }

    @Test func marksVerifySourceBytesAndHighlightsApplyWithoutSelection() throws {
        let green = self.color
        let red = Color.rgba8(177, 8, 21)
        let page = self.page
        let rt = Runtime(state: [SelectionMark](), viewport: Vec2(200, 80), pixelScale: 1.5) { marks, cx in
            cx.markTexts(marks)
            return positionedText(page).key("page").sizeFull().selectionColor(green)
                .highlightTexts { text in
                    text == "aé中" ? [TextHighlight(0..<1, bg: red, pad: 2, radius: 3)] : []
                }
        }
        let frame = rt.frame(at: 0)
        let highlight = try #require(frame.primitives.first { $0.fill == red.simd4(srgb: rt.srgbBlend) })
        #expect(highlight.rect == SIMD4(0, 3, 24, 36))
        #expect(highlight.radii == SIMD4(repeating: 4.5))
        let node = try #require(rt.element(byKey: "page"))
        rt.update { marks, _ in
            marks = [SelectionMark(path: node.path, range: 1..<3, text: "é"),
                     SelectionMark(path: node.path, range: 3..<6, text: "文")]
        }
        let marked = rt.frame(at: 0.01)
        let marks = marked.primitives.filter { $0.fill == green.simd4(srgb: rt.srgbBlend) }
        #expect(marks.map(\.rect) == [SIMD4(21, 6, 21, 30)])
        #expect(marks.first?.radii == .zero)
    }

    @Test func browsingMovesBetweenPageScalarsWithoutDrawingGlyphs() throws {
        let ink = self.color
        let rt = Runtime(state: page, viewport: Vec2(200, 80), pixelScale: 2) { value, _ in
            positionedText(value).key("page").sizeFull().caretBrowsing().caret(ink)
        }
        rt.setTabVisitsControls(true)
        _ = rt.frame(at: 0)
        rt.dispatchFocus(true, at: 0.001)
        #expect(rt.keyDown(KeyEvent(key: .tab), at: 0.01))
        let start = rt.frame(at: 0.02)
        let caret = try #require(start.primitives.first { $0.fill == ink.simd4(srgb: rt.srgbBlend) })
        #expect(caret.rect == SIMD4(4, 12, 3, 32))
        #expect(rt.keyDown(KeyEvent(key: .arrowRight), at: 0.03))
        let next = rt.frame(at: 0.04)
        #expect(rt.textSelection()?.range == 1..<1)
        #expect(next.primitives.first { $0.fill == ink.simd4(srgb: rt.srgbBlend) }?.rect == SIMD4(28, 12, 3, 32))
        #expect(rt.keyDown(KeyEvent(key: .arrowRight, mods: Mods(shift: true)), at: 0.05))
        let selected = rt.frame(at: 0.06)
        #expect(rt.currentTextSelection()?.text == "é")
        #expect(!selected.primitives.contains { $0.fill == ink.simd4(srgb: rt.srgbBlend) })
    }
}

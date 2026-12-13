import RuneMotion
import RuneRef
import Testing
@testable import Rune

@Suite("Terminal row replay across scroll and scissor changes")
struct TerminalGridReplayTests {
    private typealias V = SIMD4<Float>

    private func makeRow(_ text: String = "row") -> TerminalGridRow {
        let style = TextStyle(size: 12, weight: 400, lineHeight: 18)
        return TerminalGridRow(text: text, style: style)
            .fill(start: 0, end: 5, color: .black)
            .cell(column: 10, text: "k", style: style, color: .white)
            .shape(Shape()
                .line(Vec2(0, 17), Vec2(48, 17), width: 1, cap: .round, color: .white)
                .fill([[2, 4], [10, 4], [3, 10]], color: .white))
    }

    private func runtime() -> Runtime<Int> {
        Runtime(state: 0, viewport: Vec2(180, 100), pixelScale: 1) { _, _ in el() }
    }

    private func paint(
        _ row: TerminalGridRow, in rt: Runtime<Int>, y: Float = 20,
        clip: V = V(3, 4, 138, 76), flow: Flow = .ltr, width: Float = 8
    ) -> [Primitive] {
        let grid = TerminalGrid(columns: 16, cellWidth: width, cellHeight: 18, rows: [row])
        var primitives: [Primitive] = []
        var pages: [(index: Int, page: UInt16)] = []
        var mask: UInt32 = 0
        var glyphs = 0
        rt.paintTerminalGrid(grid, devRect: V(6, y, 128, 18), exactRectPx: V(6, y, 134, y + 18),
            devClip: clip, localAlpha: 1, flow: flow, effRotate: 0, useLayer: false,
            primitives: &primitives, glyphPageEntries: &pages, usedGlyphMask: &mask, glyphCount: &glyphs)
        #expect(glyphs == primitives.filter { $0.kind == .glyph }.count)
        #expect(pages.allSatisfy { primitives[$0.index].kind == .glyph })
        return primitives
    }

    @Test func integralShiftReplaysGlyphsSegmentsTrianglesAndRetargetsClip() throws {
        let rt = runtime(), row = makeRow()
        _ = paint(row, in: rt)
        let first = paint(row, in: rt)
        let entry = try #require(row.cache.drawnStorage)
        #expect(first.contains { $0.kind == .glyph })
        #expect(first.contains { $0.kind == .segment })
        #expect(first.contains { $0.kind == .triangle })
        let clip = V(3, 25, 138, 44)
        let moved = paint(row, in: rt, y: 42, clip: clip)
        #expect(row.cache.drawnStorage === entry)
        #expect(moved.allSatisfy { $0.clip.y == 25 && $0.clip.w == 44 })
        #expect(moved == paint(makeRow(), in: rt, y: 42, clip: clip))
        let hidden = V(3, 20, 138, 1)
        let cropped = paint(row, in: rt, y: 20, clip: hidden)
        #expect(row.cache.drawnStorage === entry)
        #expect(cropped == paint(makeRow(), in: rt, y: 20, clip: hidden))
        #expect(paint(row, in: rt) == first)
    }

    @Test func missesWithDifferentPenPhaseFlowOrHorizontalGeometry() throws {
        let rt = runtime(), row = makeRow()
        _ = paint(row, in: rt)
        _ = paint(row, in: rt)
        let initial = try #require(row.cache.drawnStorage)
        let fractional = paint(row, in: rt, y: 20.5)
        #expect(row.cache.drawnStorage !== initial)
        #expect(fractional == paint(makeRow(), in: rt, y: 20.5))
        let previous = try #require(row.cache.drawnStorage)
        let rtl = paint(row, in: rt, y: 20.5, flow: .rtl)
        #expect(row.cache.drawnStorage !== previous)
        #expect(rtl == paint(makeRow(), in: rt, y: 20.5, flow: .rtl))
        let directed = try #require(row.cache.drawnStorage)
        let scaled = paint(row, in: rt, y: 20.5, flow: .rtl, width: 8.25)
        #expect(row.cache.drawnStorage !== directed)
        #expect(scaled == paint(makeRow(), in: rt, y: 20.5, flow: .rtl, width: 8.25))
    }

    @Test func partialFirstDrawCannotOmitRevealedInk() {
        let rt = runtime(), row = makeRow()
        _ = paint(row, in: rt, clip: V(3, 20, 138, 0.1))
        let revealed = paint(row, in: rt)
        #expect(revealed.contains { $0.kind == .glyph })
        #expect(revealed == paint(makeRow(), in: rt))
    }

    @Test func translationHandlesHalfGridAndSignBoundaries() {
        var bounds = TerminalRowYBounds()
        bounds.include(1)
        bounds.include(20)
        #expect(bounds.translation(from: 1.5, to: 9.5, radial: false) == 8)
        #expect(bounds.translation(from: -42, to: -22, radial: false) == 20)
        #expect(bounds.translation(from: -2, to: 30, radial: false) == nil)
        #expect(bounds.translation(from: -3, to: -2, radial: false) == nil)
        #expect(bounds.translation(from: 1, to: 3.5, radial: false) == nil)
        #expect(bounds.translation(from: 1.125, to: 16_384.125, radial: false) == nil)
        #expect(bounds.translation(from: 1.2, to: 2.2, radial: false) == nil)
        #expect(bounds.translation(from: 1, to: 2, radial: true) == nil)
        #expect(bounds.translation(from: 1, to: 1, radial: true) == 0)
    }

    @Test func referenceScissorAndDeviceEdgesUnderPaddedClip() throws {
        let row = makeRow()
        let rt = runtime()
        let grid = TerminalGrid(columns: 16, cellWidth: 8, cellHeight: 18, rows: [row])
        let reference = paint(row, in: rt)
        var instances: [RenderInstance] = []
        var marks: [UInt32] = []
        var masks: [GlyphUVFixup] = []
        var images: [(index: Int, texelEdges: V, imgW: Float, imgH: Float)] = []
        var lcd = false
        rt.paintTerminalGridInstances(grid, snappedRect: V(6, 20, 134, 38), exactRect: V(6, 20, 134, 38),
            clip: V(3, 4, 141, 80), fade: .zero, opacity: 1, defaultColor: .white,
            into: &instances, marks: &marks, glyphFixups: &masks, imageFixups: &images,
            lcdAvailable: { false }, usedLCD: &lcd)
        try #require(reference.count == instances.count && instances.count == marks.count)
        for (primitive, instance) in zip(reference, instances) {
            #expect(primitive.rect == instance.rect)
            #expect(instance.clip == V(3, 4, 141, 80))
        }
    }
}

extension TerminalGridReplayTests {
    @Test func scalarsWideCellsAndAccessibilityPositions() throws {
        let row = GridRow(text: "aé  z   ")
            .cell(column: 2, width: 2, text: "漢", style: TextStyle(), color: .white)
            .cell(column: 6, text: "e\u{0301}", style: TextStyle(), color: .white)
            .cell(column: 9, width: 2, text: "🚀", style: TextStyle(), color: .white)
        let (text, places) = row.readingText()
        #expect(text.utf8.elementsEqual("aé漢z e\u{0301}  🚀".utf8))
        #expect(places.map(\.column) == [0, 1, 2, 4, 5, 6, 6, 7, 8, 9])
        #expect(places.map(\.width) == [1, 1, 2, 1, 1, 1, 0, 1, 1, 2])
        let indices = [2, 3, 6, 8, 10].map { GridRow.charAt(columnPlaces: places, column: $0) }
        #expect(indices == [2, 2, 5, 8, 9])
        let element: El<Int> = grid(columns: 16, cellWidth: 8, cellHeight: 18, rows: [row]).gridCaret(10, 0)
        #expect(element.role == .terminal)
        let grid = try #require(element.terminalGridPayload)
        let result = AccessibilityTreeBuilder.projectTerminalGrid(grid, nodeId: "term",
            bounds: MotionRect.fromXYWH(0, 0, 128, 18))
        #expect(result.selection == [0, 9, 0, 9])
        let line = try #require(result.children.first)
        #expect(line.characterLengths == [1, 2, 3, 1, 1, 1, 2, 1, 1, 4])
        #expect(line.characterPositions == [0, 8, 16, 32, 40, 48, 48, 56, 64, 72])
        #expect(line.characterWidths == [8, 8, 16, 8, 8, 8, 0, 8, 8, 16])
    }

    @Test func zeroAndNegativeCellExtentsNeverEmitRowBackgrounds() {
        let cases: [(Float, Float)] = [(0, 18), (8, 0), (0, 0), (-8, 18), (8, -18)]
        for (cw, ch) in cases {
            let rt = Runtime(state: 0, viewport: Vec2(240, 40), pixelScale: 1) { _, _ in
                let row = GridRow(text: "").fill(start: 0, end: 4, color: .white)
                return col().sizeFull().child(grid(columns: 24, cellWidth: cw, cellHeight: ch,
                                                  rows: [row]).size(192, 18))
            }
            #expect(!rt.renderFrame(at: 0).instances.contains { $0.params.y == KIND_RECT })
        }
    }

    @Test func rowOwnedLayoutsInvalidateByTextEpoch() throws {
        let rt = runtime()
        let rows = (0..<10).map { makeRow("terminal row #\($0)") }
        let keys = rt.textSystem.layoutKeys()
        for row in rows { _ = paint(row, in: rt) }
        for row in rows { _ = paint(row, in: rt) }
        #expect(rt.textSystem.layoutKeys() == keys)
        let cached = try #require(rows[0].cache.drawnStorage)
        let before = rt.textSystem.textEpoch
        #expect(rt.textSystem.setLanguage("ja-JP"))
        #expect(rt.textSystem.textEpoch != before)
        let refreshed = paint(rows[0], in: rt)
        #expect(rows[0].cache.drawnStorage !== cached)
        #expect(refreshed == paint(makeRow("terminal row #0"), in: rt))
        #expect(rt.textSystem.layoutKeys().isEmpty)
    }

    @Test func byteOrderAndDefaultMatchRichLTR() {
        let style = TextStyle(size: 14, weight: 400, lineHeight: 18)
        let sample = "ab\u{202E}cd\u{202C}ef"
        func placed(gridRow: Bool, byteOrder: Bool) -> [RenderInstance] {
            let runtime = Runtime(state: (), viewport: Vec2(240, 40), pixelScale: 1) { _, _ in
                let line: El<Void>
                if gridRow {
                    let row = GridRow(text: sample, style: style).byteOrder(byteOrder)
                    line = grid(columns: 24, cellWidth: 8, cellHeight: 18, rows: [row])
                } else {
                    line = rich(sample).font(style).truncateFadeWidth(0).textByteOrder(byteOrder)
                }
                return col().sizeFull().child(line.size(192, 18))
            }
            return runtime.renderFrame(at: 0).instances.map { item in
                // The glyph atlas may assign different page and mask coordinates.
                RenderInstance(rect: item.rect, fill: item.fill, params: SIMD4(0, item.params.y, 0, 0),
                               clip: item.clip, fade: item.fade)
            }
        }
        let bidi = placed(gridRow: true, byteOrder: false)
        let bytes = placed(gridRow: true, byteOrder: true)
        #expect(bidi == placed(gridRow: false, byteOrder: false))
        #expect(bytes == placed(gridRow: false, byteOrder: true))
        #expect(bidi != bytes)
    }

    @Test func byteOrderAppliesToExistingAndFutureCells() {
        let style = TextStyle(size: 14, weight: 400, lineHeight: 18)
        let sample = "ab\u{202E}cd\u{202C}ef"
        let pinned = GridRow(text: sample, style: style)
            .cell(column: 2, text: sample, style: style, color: .white)
            .byteOrder()
            .cell(column: 4, text: sample, style: style, color: .white)
        #expect(pinned.style.isByteOrder && pinned.cells.allSatisfy { $0.style.isByteOrder })
        let normal = pinned.byteOrder(false)
        #expect(!normal.style.isByteOrder && normal.cells.allSatisfy { !$0.style.isByteOrder })

        let rt = runtime()
        let ordered = GridRow(text: sample, style: style).byteOrder()
        let plain = GridRow(text: sample, style: style)
        let row = paint(ordered, in: rt)
        let defaultRow = paint(plain, in: rt)
        #expect(!row.isEmpty && row != defaultRow)
        #expect(row == paint(ordered, in: rt, flow: .rtl))
    }
}

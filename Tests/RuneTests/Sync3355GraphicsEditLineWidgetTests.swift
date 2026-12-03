import Testing
@testable import Rune

// Text/edit-side coverage of `El::line_widget` (upstream 8f48c9eb7): gap placement below visual
// lines, nearest-line hit-testing across gaps (`cursor.rs::line_for_offset`), shape-key mixing,
// and mapping widget anchors through the display map (runtime placement tests in
// `runtime/tests/line_widget.rs` belong to S1).

@Suite("Sync3355 line_widget text/edit layer")
struct Sync3355GraphicsEditLineWidgetTests {
    private let lines = [
        LineWidgetLine(bytes: 0..<6, top: 0, bottom: 20),
        LineWidgetLine(bytes: 6..<12, top: 20, bottom: 40),
        LineWidgetLine(bytes: 12..<18, top: 40, bottom: 60),
    ]

    @Test("no widgets is zero cost: no shifts, no height")
    func emptyIsIdentity() {
        let p = LineWidgetLayout.place(lines: lines, widgets: [], scale: 2)
        #expect(p.widgets.isEmpty)
        #expect(p.extraHeight == 0)
        #expect(p.lineShift == [0, 0, 0])
    }

    @Test("an interior widget opens a gap below its line and shifts the lines after it")
    func interiorGapShiftsFollowingLines() {
        let p = LineWidgetLayout.place(lines: lines, widgets: [LineWidgetRun(at: 7, height: 10, child: 0)], scale: 2)
        #expect(p.widgets == [PlacedLineWidget(child: 0, y: 40, height: 20)])
        #expect(p.lineShift == [0, 0, 20])
        #expect(p.extraHeight == 20)
        #expect(p.shifted(lines[2], at: 2) == LineWidgetLine(bytes: 12..<18, top: 60, bottom: 80))
    }

    @Test("widgets on one line stack in call order; the end of the text sits below the last line")
    func stackingAndLastLine() {
        let p = LineWidgetLayout.place(lines: lines, widgets: [
            LineWidgetRun(at: 18, height: 5, child: 2),
            LineWidgetRun(at: 0, height: 4, child: 0),
            LineWidgetRun(at: 3, height: 6, child: 1),
        ], scale: 1)
        #expect(p.widgets == [
            PlacedLineWidget(child: 0, y: 20, height: 4),
            PlacedLineWidget(child: 1, y: 24, height: 6),
            PlacedLineWidget(child: 2, y: 70, height: 5),
        ])
        #expect(p.lineShift == [0, 10, 10])
        #expect(p.extraHeight == 15)
    }

    @Test("non-positive and non-finite heights place nothing")
    func invalidHeightsAreNoOps() {
        let p = LineWidgetLayout.place(lines: lines, widgets: [
            LineWidgetRun(at: 1, height: 0, child: 0),
            LineWidgetRun(at: 1, height: -3, child: 1),
            LineWidgetRun(at: 1, height: .infinity, child: 2),
        ], scale: 1)
        #expect(p.widgets.isEmpty)
        #expect(p.extraHeight == 0)
    }

    @Test("a hit in a widget gap goes to the nearer line, ties up (cursor.rs line_for_offset)")
    func lineForOffsetAcrossGap() {
        // Line 0: 0..20, gap 20..40, line 1: 40..60.
        let tops: [Float] = [0, 40]
        let bottoms: [Float] = [20, 60]
        #expect(LineWidgetLayout.lineForOffset(-5, tops: tops, bottoms: bottoms) == 0)
        #expect(LineWidgetLayout.lineForOffset(10, tops: tops, bottoms: bottoms) == 0)
        #expect(LineWidgetLayout.lineForOffset(25, tops: tops, bottoms: bottoms) == 0)
        #expect(LineWidgetLayout.lineForOffset(30, tops: tops, bottoms: bottoms) == 0)
        #expect(LineWidgetLayout.lineForOffset(31, tops: tops, bottoms: bottoms) == 1)
        #expect(LineWidgetLayout.lineForOffset(50, tops: tops, bottoms: bottoms) == 1)
        #expect(LineWidgetLayout.lineForOffset(61, tops: tops, bottoms: bottoms) == nil)
    }

    @Test("a shaped field opens the gap: later carets, line tops and height move down")
    func shapedTextOpensGap() {
        let ts = TextSystem()
        let text = "first\nsecond\nthird"
        let shaped = ts.shape(text: text, style: TextStyle(), maxWidth: nil, pixelScale: 2.0)
        #expect(shaped.lineCount == 3)
        let (gapped, placed) = shaped.withLineWidgetGaps([LineWidgetRun(at: 7, height: 30, child: 4)], scale: 2.0)
        #expect(placed.count == 1)
        #expect(placed.first?.child == 4)
        #expect(placed.first?.height == 60)
        #expect(abs(gapped.size.y - (shaped.size.y + 30)) < 0.01)
        #expect(abs(gapped.lineTopPt(0) - shaped.lineTopPt(0)) < 0.01)
        #expect(abs(gapped.lineTopPt(1) - shaped.lineTopPt(1)) < 0.01)
        #expect(abs(gapped.lineTopPt(2) - (shaped.lineTopPt(2) + 30)) < 0.01)
        let before = ts.caretRect(in: shaped, utf8Offset: 14, pixelScale: 2.0)
        let after = ts.caretRect(in: gapped, utf8Offset: 14, pixelScale: 2.0)
        #expect(abs(after.y - (before.y + 30)) < 0.01)
        let first = ts.caretRect(in: gapped, utf8Offset: 2, pixelScale: 2.0)
        #expect(abs(first.y - ts.caretRect(in: shaped, utf8Offset: 2, pixelScale: 2.0).y) < 0.01)
        #expect(gapped.lineIndex(atLocalY: gapped.lineTopPt(2) + 1, lineCount: 3) == 2)
        // No widgets: unchanged.
        #expect(shaped.withLineWidgetGaps([], scale: 2.0).placed.isEmpty)
    }

    @Test("shape key is unchanged without widgets and differs with them")
    func shapeKeyMix() {
        let k: UInt64 = 0xDEAD_BEEF
        #expect(LineWidgetLayout.mixShapeKey(k, []) == k)
        let a = LineWidgetLayout.mixShapeKey(k, [LineWidgetRun(at: 3, height: 10, child: 0)])
        let b = LineWidgetLayout.mixShapeKey(k, [LineWidgetRun(at: 3, height: 12, child: 0)])
        #expect(a != k)
        #expect(a != b)
    }

    @Test("widget anchors map through concealed ranges and IME preedit; secure fields drop them")
    func anchorsMapThroughDisplayMap() {
        var e = TextEdit("**bold**\nnext").withConcealed([0..<2, 6..<8])
        let runs = [LineWidgetRun(at: 8, height: 20, child: 0), LineWidgetRun(at: 9, height: 10, child: 1)]
        #expect(e.displayLineWidgets(runs).map(\.at) == [4, 5])

        e.clearConcealed()
        e.setCaret(0)
        _ = e.applyIme(.preedit("日本", cursorUTF8: 0..<6, clauses: []))
        #expect(e.displayLineWidgets(runs).map(\.at) == [14, 15])

        var sec = TextEdit("a\nb")
        sec.isSecure = true
        #expect(sec.displayLineWidgets(runs).isEmpty)
    }
}

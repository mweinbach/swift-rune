#if !RuneKitCoreOnly || RuneKitCodeEditor
import Testing
@testable import Rune
@testable import RuneKit

@MainActor
@Suite("Code editor geometry and external scrolling")
struct EditorGeometryTests {
    private let kit = Kit.neutral(dark: true)

    private struct Cells: TextMeasurer {
        let width: Float

        func layout(_ request: TextMeasureRequest) -> MeasuredText? {
            let rows = request.display.split(separator: "\n", omittingEmptySubsequences: false)
            let heights: [Float] = [22, 31, 15, 27]
            var result = [MeasuredLine]()
            var start = 0
            var y: Float = 0
            for (i, text) in rows.enumerated() {
                var x: Float = 0
                var n = start
                var stops = [CaretStop(byte: start, x: 0)]
                var clusters = [VisualCluster]()
                for scalar in text.unicodeScalars {
                    let end = n + scalar.utf8.count
                    let next = x + (scalar == "\t" ? width * 4 : width)
                    clusters.append(VisualCluster(bytes: n..<end, x: x..<next))
                    stops.append(CaretStop(byte: end, x: next))
                    n = end
                    x = next
                }
                let height = heights[i % heights.count]
                result.append(MeasuredLine(bytes: start..<n, end: i + 1 == rows.count ? .endOfText : .hardBreak,
                    top: y, height: height, baseline: y + 0.75 * height, advance: x,
                    clusters: clusters, carets: stops))
                y += height
                start = n + 1
            }
            return MeasuredText(lines: result)
        }
    }

    @Test func visualRowsFollowMeasuredLineBoundsAndKeepTheirOwnShaper() throws {
        let style = TextStyle(size: 13).mono().lh(19.6)
        let options = CodeLayoutOptions(style: style, padY: 6)
        let text = "abcdef\n\txy\nline2\nline3"
        let plain = CodeLayoutSnapshot.build(text, options: options)
        let plainX = plain.xForByte(3)
        let measured = TextMeasure.measureLineMetricsWith(text, style: style, options: .init(direction: .ltr))
        #expect(plain.visualRowCount == measured.count)
        for (row, line) in zip(plain.visualRows, measured) {
            #expect(row.y == line.blockMin && row.height == line.blockMax - line.blockMin)
        }

        let system = TextSystem()
        system.setMeasurer(Cells(width: 17.5))
        let layout = TextMeasure.withLentSystem(system) { CodeLayoutSnapshot.build(text, options: options) }
        #expect(layout.visualRows.map(\.y) == [0, 22, 53, 68])
        #expect(layout.visualRows.map(\.height) == [22, 31, 15, 27])
        #expect(layout.visibleLine(1)?.y == 22)
        #expect(layout.visibleLine(1)?.height == 31)
        #expect(layout.totalHeight == 95)
        for (height, index) in [(21.5, 0), (22, 1), (52.5, 1), (53, 2), (68, 3)] {
            #expect(layout.visualRowAtY(Float(height))?.sourceLine == index)
        }
        for y: Float in [6, 20, 28, 55, 62, 80] {
            #expect(abs(layout.scrollYForAnchor(layout.anchorAtScrollY(y)) - y) < 0.01)
        }
        #expect(layout.positionForByte(3) == Vec2(52.5, 0))
        #expect(layout.xForLineCol(1, 1) == 70)
        #expect(layout.positionForLineCol(1, 2) == Vec2(87.5, 22))

        let other = TextSystem()
        other.setMeasurer(Cells(width: 29))
        TextMeasure.withLentSystem(other) {
            #expect(layout.positionForLineCol(1, 2) == Vec2(87.5, 22))
            #expect(plain.xForByte(3).bitPattern == plainX.bitPattern)
            #expect(CodeLayoutSnapshot.build(text, options: options).xForByte(3) == 87)
        }
        let handle = CodeLayoutHandle()
        let rt = Runtime(state: text, viewport: Vec2(400, 200)) { source, _ in
            CodeView<String>(source).layoutHandle(handle).build(kit)
        }
        rt.textSystem.setMeasurer(Cells(width: 19))
        rt.frame(at: 0)
        #expect(handle.positionForByte(4) == Vec2(76, 0))
        #expect(handle.positionForLineCol(1, 2) == Vec2(95, 22))
    }

    @Test func utf8AndFoldedPositionsUseVisualRowLocalCoordinates() throws {
        let style = kit.ty.mono
        let options = CodeLayoutOptions(style: style)
        let empty = CodeLayoutSnapshot.build("", options: options)
        #expect(empty.positionForByte(.max) == .zero)
        #expect(empty.positionForLineCol(5, 5) == .zero)

        let prefix = "let prefix = \"" + String(repeating: "a", count: 60) + "\"; let "
        let source = prefix + "target = 42;\n\t\tindented\r\n你好世界\nfooter"
        let offset = prefix.utf8.count
        let snap = CodeLayoutSnapshot.build(source, options: options)
        let position = snap.positionForByte(offset)
        #expect(position.x > 300 && position.y == snap.yForByte(offset))
        #expect(snap.positionForLineCol(0, offset) == position)
        #expect(snap.xForLineCol(1, 0) == 0)
        let tab = snap.xForLineCol(1, 1)
        let tabs = snap.xForLineCol(1, 2)
        #expect(tab > 0 && abs(tabs - tab * 2) < 0.5)
        #expect(snap.xForLineCol(1, .max) > tabs)
        #expect(snap.xForLineCol(2, 1) == 0)
        #expect(snap.xForLineCol(2, 3) > 0)
        #expect(snap.xForLineCol(2, 6) > snap.xForLineCol(2, 3))

        let wrapped = CodeLayoutSnapshot.build(source, options: .init(style: style, wrapWidth: 120, wrapAnywhere: true))
        try #require(wrapped.visualRowCount > 4)
        let continuation = wrapped.visualRows[1]
        #expect(continuation.sourceLine == 0 && continuation.subRow == 1)
        #expect(wrapped.positionForByte(continuation.byteStart) == Vec2(0, continuation.y))
        #expect(wrapped.xForByte(continuation.byteStart + 4) > 0)
        let folded = CodeLayoutSnapshot.build(source, folds: [.collapsed(0, 2)], options: options)
        #expect(folded.positionForLineCol(1, 3) == .zero)
        #expect(folded.positionForLineCol(2, 6) == .zero)
        #expect(folded.positionForLineCol(3, 3).x > 0)
        let handle = CodeLayoutHandle()
        let rt = Runtime(state: source, viewport: Vec2(240, 120)) { text, _ in
            CodeView<String>(text).width(200).height(100).layoutHandle(handle).build(kit)
        }
        rt.frame(at: 0)
        let target = try #require(handle.positionForByte(offset))
        #expect(target.x > 300 && handle.xForLineCol(0, offset) == target.x)
        #expect(handle.xForByte(offset) == target.x)
    }

    private struct Model {
        var edit: TextEdit
        var internalScroll = false
        var brackets = true
        var disabled = false
    }

    @Test(arguments: [true, false], [true, false])
    func permissiveRootLetsParentOwnBothAxes(_ editable: Bool, _ plain: Bool) throws {
        let source = (0..<30).map { "\($0) " + String(repeating: "x", count: 100) }.joined(separator: "\n")
        let rt = Runtime(state: Model(edit: TextEdit(source)), viewport: Vec2(260, 180)) { state, cx in
            let outer: El<Model> = col().key("outer").size(220, 120).scrollXY()
            if editable {
                return outer.child(CodeEditor<Model>(state.edit).width(220).height(100).onEdit(\.edit)
                    .plain(plain).internalScroll(state.internalScroll).build(kit, cx: cx).key("editor"))
            }
            return outer.child(CodeView<Model>(state.edit.text).width(220).height(100)
                .plain(plain).internalScroll(state.internalScroll).build(kit).key("view"))
        }
        func clips(_ snap: FrameSnapshot) -> [RoundedBox] {
            snap.commands.compactMap { if case let .pushClip(clip) = $0 { clip } else { nil } }
        }
        let external = rt.frameSnapshot(at: 0).snapshot
        #expect(rt.element(byKey: "scroll-x") == nil && rt.element(byKey: "scroll") == nil)
        let outer = try #require(rt.element(byKey: "outer")?.rect)
        let code = try #require(rt.element(byKey: editable ? "input" : "code")?.rect)
        #expect(code[2] > outer[2] * 2 && code[3] > outer[3] * 2)
        #expect(clips(external).count == 1)
        #expect(clips(external).allSatisfy { $0.radii == .zero })
        if !plain {
            #expect(external.commands.contains { cmd in
                if case let .fill(paint) = cmd { return paint.role == "surface" }
                return false
            })
        }
        rt.update { state, _ in state.internalScroll = true }
        let inside = rt.frameSnapshot(at: 0.1).snapshot
        #expect(rt.element(byKey: "scroll-x") != nil && rt.element(byKey: "scroll") != nil)
        if !plain { #expect(clips(inside).contains { $0.radii != .zero }) }
    }

    @Test func paddingAndFirstFrameWrapWidthMatchViewGeometry() throws {
        let source = String(repeating: "m", count: 80) + "\nline two"
        let handle = CodeLayoutHandle()
        let gutter = gutterWidthForLines(100_000, style: kit.ty.mono)
        let width = 240 - gutter - 2 * CodeEditorLayout.padX
        let rt = Runtime(state: Model(edit: TextEdit(source)), viewport: Vec2(300, 260)) { state, cx in
            CodeEditor<Model>(state.edit).width(240).height(180).gutterWidth(gutter)
                .firstLine(10_001).wrapAnywhere().wrapWidth(width).onEdit(\.edit)
                .layoutHandle(handle).build(kit, cx: cx)
        }
        rt.frame(at: 0)
        let numbers = try #require(rt.element(byKey: "gutter-numbers")?.text)
        #expect(numbers.hasPrefix("10001\n\n") && numbers.hasSuffix("\n10002"))
        #expect(handle.isWrapSettled && handle.snapshot?.wrapWidth == width)
        #expect((handle.snapshot?.visibleLine(0)?.visualRowCount ?? 0) >= 3)

        let other = Runtime(state: Model(edit: TextEdit("hello\nworld")), viewport: Vec2(300, 200)) { state, cx in
            if state.internalScroll {
                return CodeEditor<Model>(state.edit).plain().width(260).rows(3).padding(16, 4)
                    .onEdit(\.edit).layoutHandle(handle).build(kit, cx: cx)
            }
            return CodeView<Model>(state.edit.text).plain().width(260).padding(16, 4)
                .layoutHandle(handle).build(kit)
        }
        other.frame(at: 0)
        let code = try #require(other.element(byKey: "code")?.rect)
        other.update { state, _ in state.internalScroll = true }
        other.frame(at: 0.1)
        let field = try #require(other.element(byKey: "input")?.rect)
        let pane = try #require(other.element(byKey: "code-pane")?.rect)
        #expect(abs(code[0] - field[0]) < 0.5 && abs(code[1] - field[1]) < 0.5)
        #expect(abs(field[0] - pane[0] - 16) < 0.5 && abs(field[1] - pane[1] - 4) < 0.5)
        #expect(handle.snapshot?.padY == 4)
    }

    @Test func searchHighlightsComposeWithOptionalBracketHighlights() {
        let search = kit.c.textBase.alpha(0.45)
        let active = kit.c.iconWeaker.alpha(0.55)
        var edit = TextEdit("fn main() {}")
        edit.setCaret(7)
        let rt = Runtime(state: Model(edit: edit), viewport: Vec2(400, 180)) { s, cx in
            CodeEditor<Model>(s.edit).width(320).highlightMatchingBrackets(s.brackets)
                .textHighlight(TextHighlight(0..<2, bg: search))
                .textHighlights([TextHighlight(3..<7, bg: active)])
                .disabled(s.disabled).onEdit(\.edit).build(kit, cx: cx)
        }
        func highlights(_ time: Double) -> [Color] {
            rt.frameSnapshot(at: time).snapshot.commands.compactMap { cmd in
                if case let .fill(f) = cmd, f.role == "highlight" { f.color } else { nil }
            }
        }
        let all = highlights(0)
        #expect(all.contains(search) && all.contains(active) && all.count == 4)
        rt.update { s, _ in s.brackets = false }
        #expect(highlights(0.1) == [search, active])
        rt.update { s, _ in s.brackets = true; s.disabled = true }
        #expect(highlights(0.2) == [search, active])
    }
}
#endif

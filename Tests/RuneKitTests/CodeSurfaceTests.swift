#if !RuneKitCoreOnly || RuneKitCodeEditor
import Testing
@testable import Rune
@testable import RuneKit

@MainActor
@Suite("Code surfaces, folds and stable row anchors")
struct CodeSurfaceTests {
    private let k = Kit.neutral(dark: true)

    private func find<S>(_ rt: Runtime<S>, _ key: String) -> ElementInfo? {
        rt.elements().first { !$0.exiting && $0.key == key }
    }
    private func label<S>(_ rt: Runtime<S>, _ key: String) throws -> String {
        try #require(find(rt, key)?.text)
    }
    private func click<S>(_ rt: Runtime<S>, _ key: String, at t: Double) throws {
        let rect = try #require(find(rt, key)?.rect)
        let p = Vec2(rect[0] + rect[2] * 0.5, rect[1] + rect[3] * 0.5)
        rt.pointerMove(to: p, at: t)
        _ = rt.frame(at: t + 0.01)
        rt.pointerDown(at: p, at: t + 0.02)
        _ = rt.frame(at: t + 0.03)
        rt.pointerUp(at: p, at: t + 0.04)
        _ = rt.frame(at: t + 0.05)
    }

    @Test func foldsNormalizeInvalidDuplicateNestedAndOverlappingRanges() {
        for lines in [0, 1] {
            let map = FoldMap(lines, [.collapsed(0, 5)])
            #expect(!map.hasFolds)
            #expect(map.visibleLineCount == lines)
            #expect(map.sourceToVisibleLine(9) == 0)
            #expect(map.visibleToSourceLine(9) == 0)
        }
        var map = FoldMap(12, [
            .collapsed(20, 25), .collapsed(11, 15), .collapsed(4, 4), .collapsed(7, 5),
            .collapsed(1, 3), .expanded(1, 8), .expanded(9, 99), .collapsed(9, 50), .collapsed(3, 6),
        ])
        #expect(map.ranges == [.expanded(1, 8), .collapsed(3, 6), .collapsed(9, 11)])
        #expect(map.hiddenIntervals == [4..<7, 10..<12])
        #expect(map.hiddenLineCount == 5)
        #expect(map.visibleSourceLines() == [0, 1, 2, 3, 7, 8, 9])
        #expect(map.isLineHidden(6))
        #expect(!map.isLineHidden(7))
        #expect(map.isCollapsed(3))
        let changed = map.toggle(1)
        let invalid = map.toggle(2)
        #expect(changed && !invalid)
        #expect(map.hiddenIntervals == [2..<9, 10..<12])
        #expect(map.visibleSourceLines() == [0, 1, 9])
        let reopened = map.setCollapsed(1, false)
        let unchanged = map.setCollapsed(1, false)
        #expect(reopened && !unchanged)
        #expect(map.hiddenIntervals == [4..<7, 10..<12])
        var overlap = FoldMap(10, [.collapsed(1, 5), .collapsed(3, 8)])
        #expect(overlap.hiddenIntervals == [2..<9])
        overlap.toggle(1)
        #expect(overlap.visibleSourceLines() == [0, 1, 2, 3, 9])
        overlap.collapseAll()
        #expect(overlap.hiddenIntervals == [2..<9])
        overlap.expandAll()
        #expect(!overlap.hasCollapsed && overlap.visibleLineCount == 10)
        #expect(FoldRange.collapsed(2, .min).hiddenLineCount == 0)
        #expect(CodeSource.lineStarts("abc", [.max, .min]) == [0, 0])
    }

    @Test func foldsPreserveTheLastVisibleLineEndingAndUTF8Boundaries() {
        let src = "line0\nline1\nline2\nline3"
        let map = FoldMap(4, [.collapsed(0, 2)])
        #expect(map.concealedByteRanges(src) == [5..<17])
        #expect(map.displayText(src) == "line0\nline3")
        #expect([0, 1, 2, 3].map(map.sourceToVisibleLine) == [0, 0, 0, 1])
        #expect([0, 1].map(map.visibleToSourceLine) == [0, 3])
        #expect(map.sourceToDisplayByte(src, byte: 8) == 5)
        #expect(map.sourceToDisplayByte(src, byte: 18) == 6)
        #expect(map.displayToSourceByte(src, displayByte: 5) == 5)
        #expect(map.displayToSourceByte(src, displayByte: 6) == 18)
        #expect(map.displayToSourceByte(src, displayByte: 11) == 23)
        #expect(FoldMap(4, [.collapsed(1, 3)]).displayText(src) == "line0\nline1")
        let adjacent = FoldMap(4, [.collapsed(0, 1), .collapsed(2, 3)])
        #expect(adjacent.concealedByteRanges(src) == [5..<11, 17..<23])
        #expect(adjacent.displayText(src) == "line0\nline2")
        let triple = FoldMap(3, [.collapsed(0, 1)])
        #expect(triple.displayText("a\r\nb\nc") == "a\nc")
        #expect(map.displayText("\nline1\nline2\nline3") == "\nline3")
        #expect(map.displayToSourceByte("\nline1\nline2\nline3", displayByte: 1) == 13)
        #expect(triple.displayText("你好\n世界\n完成") == "你好\n完成")
        #expect(triple.sourceToDisplayByte("你好\n世界\n完成", byte: 1) == 0)
        #expect(triple.sourceToDisplayByte("你好\n世界\n完成", byte: 14) == 7)
        #expect(triple.displayText("a\nb\nc\n", lineStarts: [1000, 1002, 1004]) == "a\nc\n")
        let code = "ab\r\n你好\nend"
        #expect(sourceLineStarts(code) == [0, 4, 11])
        #expect(byteToLineCol(code, byte: 5) == (1, 0))
        #expect(byteToLineCol(code, byte: 7) == (1, 3))
        #expect(byteToLineCol(code, byte: .max) == (2, 3))
        #expect(lineColToByte(code, line: 0, col: 99) == 2)
        #expect(lineColToByte(code, line: 1, col: 1) == 4)
        #expect(lineColToByte(code, line: 1, col: 3) == 7)
        #expect(lineColToByte(code, line: .max, col: .max) == code.utf8.count)
    }

    @Test func snapshotsSurviveWrapWidthLineHeightAndVisibilityChanges() throws {
        let style = k.ty.mono
        let empty = CodeLayoutSnapshot.build("", options: .init(style: style))
        #expect(empty.lineCount == 1 && empty.visualRowCount == 1)
        #expect(empty.anchorAtScrollY(0) == .atLine(0))
        #expect(empty.scrollYForAnchor(.atLine(99)) == 0)
        var lines = (0..<16).map { "line_\($0)_body" }
        lines[2] = "header " + String(repeating: "token ", count: 24)
        lines[6] = String(repeating: "你好世界测试换行", count: 3)
        let src = lines.joined(separator: "\n")
        let options = CodeLayoutOptions(style: style, firstLine: 4201, padY: 8)
        let plain = CodeLayoutSnapshot.build(src, options: options)
        #expect(plain.visualRowCount == 16)
        #expect(plain.visibleLineForSource(5)?.lineNumber == 4206)
        let lh = plain.lineHeight
        var wrap = options
        wrap.wrapWidth = 120
        wrap.wrapAnywhere = true
        let wrapped = CodeLayoutSnapshot.build(src, options: wrap)
        let long = try #require(wrapped.visibleLineForSource(2))
        #expect(long.visualRowCount >= 2)
        #expect(try #require(wrapped.visibleLineForSource(6)).visualRowCount >= 2)
        let y: Float = 8 + 10 * lh + 4
        let saved = plain.anchorAtScrollY(y)
        #expect(saved.line == 10 && abs(saved.pixelOffset + 4) < 0.01)
        let target = wrapped.scrollYForAnchor(saved)
        #expect(target > y)
        let read = wrapped.anchorAtScrollY(target)
        #expect(read.line == 10 && read.col == 0 && abs(read.pixelOffset + 4) < 0.01)
        #expect(abs(plain.scrollYForAnchor(read) - y) < 0.01)
        let subY: Float = 8 + Float(long.firstVisualRow + 1) * lh + 2
        let sub = wrapped.anchorAtScrollY(subY)
        #expect(sub.line == 2 && sub.col > 0)
        #expect(wrapped.visualRowForByte(sub.byte)?.subRow == 1)
        #expect(abs(wrapped.scrollYForAnchor(sub) - subY) < 0.01)
        var tall = options
        tall.style.lineHeight = 32
        let large = CodeLayoutSnapshot.build(src, options: tall)
        let deep = large.anchorAtScrollY(8 + 8 * 32 + 25)
        #expect(deep.line == 8 && abs(deep.pixelOffset + 25) < 0.01)
        #expect(plain.anchorAtScrollY(plain.scrollYForAnchor(deep)).line == 8)
        let folded = CodeLayoutSnapshot.build(src, folds: [.collapsed(1, 5)], options: options)
        let inside = plain.anchorAtScrollY(8 + 4 * lh + 3)
        let collapsedY = folded.scrollYForAnchor(inside)
        #expect(folded.anchorAtScrollY(collapsedY).line == 1)
        #expect(abs(plain.scrollYForAnchor(inside) - (8 + 4 * lh + 3)) < 0.01)
        for invalid in [Float.nan, Float.infinity, -50] { #expect(plain.anchorAtScrollY(invalid).line == 0) }
        #expect(plain.anchorAtScrollY(99_999).line == 15)
        #expect(plain.visualRowForByte(.max)?.sourceLine == 15)
        #expect(plain.visualRowForLineCol(0, .max)?.sourceLine == 0)
    }

    @Test func gutterRowsDistinguishWordAndAnywhereWrapAndRebaseAbsoluteStarts() {
        let src = String(repeating: "w", count: 120) + "\na\nb\n"
        let style = k.ty.mono
        func rows(_ anywhere: Bool, _ starts: [Int]? = nil) -> [Int] {
            CodeEditorGutter.visualRowsPerLogicalLine(src, 4, style, 100, wrapAnywhere: anywhere, lineStarts: starts)
        }
        let words = rows(false)
        #expect(words == [1, 1, 1, 1])
        let anywhere = rows(true)
        #expect(anywhere[0] >= 3)
        #expect(Array(anywhere.dropFirst()) == [1, 1, 1])
        #expect(rows(false) == words)
        #expect(rows(true, []) == anywhere)
        let starts = sourceLineStarts(src)
        #expect(rows(true, starts) == anywhere)
        #expect(rows(true, starts.map { 1000 + $0 }) == anywhere)
        let clamped = CodeEditorGutterPlan.build("a\nb", style, nil, nil, firstLine: 0)
        #expect(clamped.gutterText == "1\n2")
        #expect(clamped.gutterWidth == gutterWidthForLines(2, style: style))
        let chunk = CodeEditorGutterPlan.build("a\nb\nc", style, 1, nil, firstLine: 4201)
        #expect(chunk.gutterText == "4201\n4202\n4203")
        #expect(chunk.activeNumRange == 5..<9)
        #expect(chunk.gutterWidth == gutterWidthForDigits(4, style: style))
        for bad in [Float.nan, .infinity, -1, 0] {
            let fallback = CodeEditorGutterPlan.build("a\nb", style, nil, nil, explicitWidth: bad)
            #expect(fallback.gutterWidth == clamped.gutterWidth)
        }
        let saturated = CodeEditorGutterPlan.build("a\nb", style, nil, nil, firstLine: .max)
        #expect(saturated.gutterText == "\(Int.max)\n\(Int.max)")
    }

    @Test func readonlyFoldsAlignGutterButtonsAndToggleNestedLines() throws {
        struct S {
            var folds: [FoldRange] = [.expanded(0, 4), .collapsed(1, 3), .collapsed(5, 7)]
            var toggles: [Int] = []
        }
        let src = String(repeating: "w", count: 96) + "\ninner\nbody\nend\nline4\nline5\nline6\nline7"
        let layout = CodeLayoutHandle()
        let rt = Runtime(state: S(), viewport: Vec2(380, 600), pixelScale: 1) { s, _ in
            CodeView<S>(src).label("Source viewer").firstLine(10).activeLine(2)
                .wrapAnywhere().width(300).wrapWidth(200).folds(s.folds)
                .layoutHandle(layout).onFoldToggle { s, line, _ in
                    s.toggles.append(line)
                    toggleFold(&s.folds, startLine: line)
                }.build(k).key("read")
        }
        _ = rt.frame(at: 0)
        #expect(find(rt, "read")?.role == .code)
        #expect(find(rt, "read")?.label == "Source viewer")
        #expect(find(rt, "input") == nil)
        #expect(try label(rt, "code") == src)
        let nums = try label(rt, "gutter-numbers")
        #expect(nums.hasPrefix("10\n\n"))
        #expect(nums.split(separator: "\n") == ["10", "11", "14", "15"])
        let g = try #require(find(rt, "gutter")?.rect)
        #expect(g[2] == gutterWidthForLines(17, style: k.ty.mono) + foldLaneWidth)
        let f0 = try #require(find(rt, "fold-0"))
        let f1 = try #require(find(rt, "fold-1"))
        #expect(f0.role == .button && f0.label == "Collapse fold at line 10")
        #expect(f1.label == "Expand fold at line 11")
        #expect(abs(f0.rect[1] - g[1] - CodeEditorLayout.padY) < 0.5)
        let rows = try #require(layout.snapshot?.visibleLineForSource(0)?.visualRowCount)
        #expect(abs(f1.rect[1] - f0.rect[1] - Float(rows) * k.ty.mono.resolvedLineHeight) < 0.5)
        for name in ["gutter-active-line", "active-line"] {
            let active = try #require(find(rt, name))
            #expect(abs(active.rect[1] - f1.rect[1]) < 0.5)
        }
        try click(rt, "fold-0", at: 0.1)
        #expect(rt.state.toggles == [0])
        #expect(rt.state.folds[0].collapsed)
        #expect(find(rt, "fold-1") == nil)
        let after = try label(rt, "gutter-numbers")
        #expect(after.split(separator: "\n") == ["10", "15"])
        try click(rt, "fold-0", at: 0.2)
        #expect(!rt.state.folds[0].collapsed && rt.state.folds[1].collapsed)
        #expect(find(rt, "fold-1") != nil)
    }

    @Test func editorTogglesDoNotMutateOwnedTextOrConcealment() throws {
        struct S {
            var edit: TextEdit
            var folds: [FoldRange] = [.collapsed(1, 5)]
        }
        let src = (0..<24).map { "line_\($0)" }.joined(separator: "\n")
        let layout = CodeLayoutHandle()
        let rt = Runtime(state: S(edit: TextEdit(src)), viewport: Vec2(380, 280), pixelScale: 1) { s, cx in
            CodeEditor<S>(s.edit).onEdit(\.edit).width(300).height(200).folds(s.folds).layoutHandle(layout)
                .onFoldToggle { s, line, _ in toggleFold(&s.folds, startLine: line) }.build(k, cx: cx).key("editor")
        }
        _ = rt.frame(at: 0)
        #expect(try label(rt, "gutter-numbers").hasPrefix("1\n2\n7\n8\n"))
        #expect(layout.snapshot?.visibleLineCount == 20)
        #expect(rt.state.edit.text == src && rt.state.edit.concealed.isEmpty)
        try click(rt, "fold-1", at: 0.1)
        #expect(!rt.state.folds[0].collapsed)
        #expect(layout.snapshot?.visibleLineCount == 24)
        #expect(rt.state.edit.text == src && rt.state.edit.concealed.isEmpty)
        try click(rt, "fold-1", at: 0.2)
        #expect(rt.state.folds[0].collapsed)
        #expect(layout.snapshot?.visibleLineCount == 20)
        let saved = SourceAnchor.atLineCol(8, 0, pixelOffset: -4)
        rt.update { _, tx in _ = layout.scrollToAnchor(&tx, scrollKey: "scroll", anchor: saved) }
        _ = rt.frame(at: 0.3)
        #expect(layout.readAnchor()?.line == 8)
        #expect(layout.isWrapSettled)
    }

    @Test func standaloneGutterTogglesAndSharesExplicitWidths() throws {
        struct S { var folds: [FoldRange] = [.collapsed(1, 3)] }
        let rt = Runtime(state: S(), viewport: Vec2(200, 210), pixelScale: 1) { s, _ in
            row().child(LineNumberGutter<S>("a\nb\nc\nd\ne")
                .firstLine(50).width(72).activeLine(4).folds(s.folds)
                .onFoldToggle { s, line, _ in toggleFold(&s.folds, startLine: line) }.build(k))
        }
        _ = rt.frame(at: 0)
        #expect(try label(rt, "gutter-numbers") == "50\n51\n54")
        #expect(find(rt, "gutter")?.rect[2] == 72)
        try click(rt, "fold-1", at: 0.1)
        #expect(!rt.state.folds[0].collapsed)
        #expect(try label(rt, "gutter-numbers") == "50\n51\n52\n53\n54")
    }
}
#endif

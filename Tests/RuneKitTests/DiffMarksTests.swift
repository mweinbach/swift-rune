@testable import Rune
@testable import RuneKit
import Testing

@Suite("Diff search and custom highlight projection")
struct DiffMarksTests {
    @Test func projectedUTF8RangesIncludeTabsAndExcludeTrailingWrapBreaks() {
        let code = "\té.a"
        let shown = DiffViewHelpers.formattedCode(code, wrap: true)
        #expect(shown.text == "\t   é.\u{200b}a")
        func project(_ range: Range<Int>) -> TextHighlight? {
            let value = TextHighlight(range, bg: .white, fg: .black, pad: 2, radius: 3, vpad: 4, key: "word")
            return DiffRowHighlights.project([value], code: code, offsets: shown.sourceOffsets).first
        }
        #expect(project(0..<1)?.byteRange == 0..<4)
        #expect(project(1..<2)?.byteRange == 4..<6)
        #expect(project(2..<3)?.byteRange == 4..<6)
        #expect(project(3..<4)?.byteRange == 6..<7)
        #expect(project(3..<5)?.byteRange == 6..<11)
        #expect(project(4..<Int.max) == TextHighlight(10..<11, bg: .white, fg: .black, pad: 2, radius: 3, vpad: 4, key: "word"))
        #expect(project(5..<100) == nil && project(0..<0) == nil)
        #expect(DiffRowHighlights.project([TextHighlight(1..<2, bg: .white)], code: "日", offsets: nil).first?.byteRange == 0..<3)
    }

    private struct App {
        var diff: DiffState
        var active = false
        var queryOld = true
        var custom = false
    }

    @MainActor private func make(_ mode: DiffMode = .unified) -> Runtime<App> {
        let files = [
            FileDiff.fromTexts(path: "a.rs", old: "\tlet x = 1;\nold\n", new: "\tlet x = 1;\nnew\n"),
            FileDiff.between(oldPath: nil, newPath: "b.rs", old: "", new: "abc\n"),
        ]
        return Runtime(state: App(diff: DiffState(files: files, mode: mode)), viewport: Vec2(760, 430)) { state, cx in
            DiffView<App>(key: "r", kit: .neutral(dark: false), state: \.diff)
                .marks { s, _, at in
                    guard at.line == 1 else { return [] }
                    if at.side == .old { return [(1..<4, .match)] }
                    if s.queryOld { return [] }
                    return [(0..<0, .match), (0..<1, s.active ? .active : .match)]
                }
                .textHighlights { s, file, at in
                    if !s.custom || file != 0 || at.side == .old { return [] }
                    return [TextHighlight(1..<3, bg: .black, radius: 7, key: "mark-\(at.line)")]
                }
                .build(state: state, cx: cx)
        }
    }

    @MainActor private func paints(_ rt: Runtime<App>, _ key: String) throws -> [TextHighlight] {
        let node = try #require(rt.flatNodes.first(where: { $0.key == key }))
        return node.el.textHighlights ?? []
    }

    @Test @MainActor func unifiedPrefersNewFallsBackToOldAndRefreshesOnlyPaint() throws {
        let rt = make()
        let colors = Kit.neutral(dark: false).findHighlightColors()
        rt.frame(at: 0)
        #expect(try paints(rt, "r-code-0-text") == [colors.highlight(4..<7, current: false)])
        rt.update(at: 0.1) { s, _ in s.queryOld = false }
        rt.frame(at: 0.1)
        #expect(try paints(rt, "r-code-0-text") == [colors.highlight(0..<4, current: false)])
        rt.update(at: 0.2) { s, _ in s.active = true; s.custom = true }
        rt.frame(at: 0.2)
        #expect(try paints(rt, "r-code-0-text") == [
            colors.highlight(0..<4, current: true), TextHighlight(4..<6, bg: .black, radius: 7, key: "mark-1"),
        ])
        #expect(rt.state.diff.selectedRange == nil && rt.state.diff.cursor == nil)
        #expect(try paints(rt, "r-code-1-text").isEmpty)
        #expect(try paints(rt, "r-code-2-text").last?.key == "mark-2")
    }

    @Test @MainActor func splitPanesAndActiveEditorUseTheirOwnByteCoordinates() throws {
        let rt = make(.split)
        rt.frame(at: 0)
        rt.update(at: 0.1) { s, _ in s.queryOld = false; s.custom = true }
        rt.frame(at: 0.1)
        #expect(try paints(rt, "r-ccode-o-0-text").map(\.byteRange) == [4..<7])
        #expect(try paints(rt, "r-ccode-n-0-text").map(\.byteRange) == [0..<4, 4..<6])
        #expect(try paints(rt, "r-f1-acode-0-text").map(\.byteRange) == [0..<1])
        rt.update(at: 0.2) { state, _ in state.diff.startEdit(line: 1) }
        rt.frame(at: 0.2)
        #expect(try paints(rt, "r-edit-field").map(\.byteRange) == [0..<1, 1..<3])
    }
}

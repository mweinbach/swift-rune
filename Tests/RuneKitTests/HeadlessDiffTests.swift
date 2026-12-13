import Rune
@testable import RuneKit
import Testing

@Suite("Headless diff state and virtual regions")
struct HeadlessDiffTests {
    typealias State = Headless.DiffState
    typealias Ref = Headless.DiffLineRef
    typealias Row = Headless.DiffVisibleRow

    private func diff(_ count: Int = 10, changed: Set<Int> = [2, 9], context: Int = 1) -> FileDiff {
        let old = (1...count).map { "l\($0)\n" }.joined()
        let new = (1...count).map { changed.contains($0) ? "L\($0)\n" : "l\($0)\n" }.joined()
        return FileDiff.fromTextsWithContext(path: "f.rs", old: old, new: new, context: context)
    }

    @Test func sourceGapsRevealLinesAndPatchOnlyRowsNeverInventContext() {
        let file = diff(20, changed: [5, 14], context: 1)
        var state = State(files: [file])
        let initial = state.visibleRows
        #expect(initial.contains(.foldGap(file: 0, gapIndex: 0, oldRange: 1..<4, newRange: 1..<4, hiddenLines: 3)))
        #expect(initial.contains(.foldGap(file: 0, gapIndex: 1, oldRange: 7..<13, newRange: 7..<13, hiddenLines: 6)))
        #expect(initial.contains(.foldGap(file: 0, gapIndex: 2, oldRange: 16..<21, newRange: 16..<21, hiddenLines: 5)))
        let expanded = state.expandGap(file: 0, gapIndex: 1, step: 2)
        #expect(expanded)
        #expect(state.visibleRows.contains(.expandedContext(file: 0, oldLine: 7, newLine: 7, text: "l7")))
        #expect(state.visibleRows.contains(.foldGap(file: 0, gapIndex: 1, oldRange: 9..<13,
                                                    newRange: 9..<13, hiddenLines: 4)))
        state.expandAllContext(0)
        #expect(state.visibleRows.count == 1 + 2 + 20 + 2)
        #expect(Set(state.visibleRows.map { $0.elementKey("k") }).count == state.visibleRows.count)
        let redundant = state.expandGap(file: 0, gapIndex: 1, step: .max)
        #expect(!redundant)
        state.resetFolds()
        #expect(state.visibleRows == initial)
        state.setFiles(FileDiff.parse(file.patch()))
        let patchRows = state.visibleRows
        let invalid = state.expandGap(file: 0, gapIndex: 1, step: 5)
        #expect(!invalid)
        state.expandAllContext(0)
        #expect(state.visibleRows == patchRows)
        #expect(state.visibleRows.contains(.foldGap(file: 0, gapIndex: 1, oldRange: 7..<13,
                                                    newRange: 7..<13, hiddenLines: 6)))
        #expect(!state.visibleRows.contains { if case .expandedContext = $0 { return true }; return false })
    }

    @Test func keyboardHunksSelectionCopySplitAndCollapse() {
        var state = State([diff()])
        func handle(_ key: Key, _ mods: Mods = .none) -> Headless.DiffKeyAction {
            state.handleKey(KeyEvent(key: key, mods: mods), pageStep: 10)
        }
        let first = Ref(file: 0, hunk: 0, line: 0, side: .new)
        let old = Ref(file: 0, hunk: 0, line: 1, side: .old)
        let new = Ref(file: 0, hunk: 0, line: 2, side: .new)
        let selection = Headless.DiffLineRange(anchor: first, focus: old)
        #expect(handle(.command("c")) == .ignored)
        #expect(handle(.arrowDown) == .handled)
        #expect(state.cursor == first)
        #expect(handle(.arrowDown, Mods(shift: true)) == .selectionChanged(selection))
        #expect(handle(.command("c")) == .copyText("l1\nl2"))
        #expect(handle(.enter) == .comment(selection))
        #expect(handle(.escape) == .selectionChanged(nil))
        #expect(handle(.escape) == .ignored)
        #expect(handle(.text("]")) == .jumpHunk(file: 0, hunk: 1))
        #expect(handle(.text("[")) == .jumpHunk(file: 0, hunk: 0))
        state.setMode(.split)
        state.setCursor(new)
        #expect(handle(.arrowLeft) == .handled)
        #expect(state.cursor == old)
        #expect(state.selectedText() == "l2")
        #expect(handle(.arrowRight) == .handled)
        #expect(state.cursor == new)
        #expect(handle(.space) == .selectionChanged(.single(new)))
        #expect(handle(.text(" ")) == .selectionChanged(nil))
        #expect(handle(.pageDown, Mods(ctrl: true)) == .ignored)
        #expect(handle(.end) == .handled)
        #expect(state.cursor?.hunk == 1)
        #expect(handle(.pageUp) == .handled)
        #expect(state.cursor == first)
        let mark = Headless.DiffHighlight(file: 0, side: .new, lineNumber: 2, range: 0..<2, key: "hit", active: true)
        state.setHighlights([mark])
        #expect(state.highlightsFor(file: 0, side: .new, lineNumber: 2) == [mark])
        #expect(state.highlightsFor(file: 0, side: .old, lineNumber: 2).isEmpty)
        state.clearHighlights()
        #expect(state.highlightsFor(file: 0, side: .new, lineNumber: 2).isEmpty)
        let collapsed = state.toggleFileCollapsed(0)
        #expect(collapsed)
        #expect(state.visibleRows == [.fileHeader(file: 0, collapsed: true)])
        #expect(state.cursor == nil)
        state.setCursor(first)
        #expect(state.cursor == nil)
        state.expandAll()
        state.setCursor(first)
        #expect(state.cursor == first)
        state.collapseAll()
        #expect(state.cursor == nil)
    }

    @Test func splitAndUnifiedSelectionsAcrossFilesAndUnpairedRows() {
        let a = FileDiff.fromTexts(path: "a", old: "first\nold\nlast\n", new: "first\nnew\nlast\n")
        let b = FileDiff.fromTexts(path: "b", old: "removed\n", new: "")
        let c = FileDiff.fromTexts(path: "c", old: "", new: "added\n")
        var state = State([a, b, c])
        state.setMode(.split)
        #expect(state.visibleRows.map { $0.elementKey("p") } == [
            "p-f0-hdr", "p-f0-h0", "p-f0-h0-s0_0", "p-f0-h0-s1_2", "p-f0-h0-s3_3",
            "p-f1-hdr", "p-f1-h0", "p-f1-h0-so0", "p-f2-hdr", "p-f2-h0", "p-f2-h0-sn0"
        ])
        let start = Ref(file: 0, hunk: 0, line: 0, side: .new)
        let end = Ref(file: 2, hunk: 0, line: 0, side: .new)
        state.setSelection(.init(anchor: end, focus: start))
        #expect(state.selectedText() == "first\nnew\nlast\nadded")
        state.setMode(.unified)
        #expect(state.selectedText() == "first\nold\nnew\nlast\nremoved\nadded")
        state.clearSelection()
        state.stepLine(-1)
        #expect(state.cursor == end)
        state.stepLine(.min)
        #expect(state.cursor == start)
        state.stepLine(.max)
        #expect(state.cursor == end)
        let previous = state.prevHunk()
        #expect(previous?.file == 1 && previous?.hunk == 0)
        state.setFiles([])
        #expect(state.selectedText() == nil && state.cursor == nil && state.selection == nil)
        #expect(state.visibleRows.isEmpty)
    }

    final class Builds { var rows: Set<Int> = [] }
    struct App {
        var diff: State
        var actions: [Headless.DiffKeyAction] = []
        let built = Builds()
    }

    static func row(_ app: App, _ index: Int, _ value: Row) -> El<App> {
        app.built.rows.insert(index)
        let base: El<App> = el().size(300, 20)
        switch value {
        case .fileHeader(let file, let collapsed):
            return ariaDiffFile(base, path: app.diff.files[file].path, collapsed: collapsed)
        case .unifiedLine(let file, let hunk, let line):
            let source = app.diff.files[file].hunks[hunk].lines[line]
            return ariaDiffLine(base.child(text(source.text)), kind: source.kind, oldNum: source.oldLine,
                                newNum: source.newLine, selected: app.diff.cursorRowIndex == index,
                                posInSet: index + 1, setSize: app.diff.visibleRows.count)
        default: return base
        }
    }

    @Test func typedAndErasedBuildersMountLazilyAndExposeActiveDescendant() throws {
        let old = "old\n" + (1...1000).map { "line \($0)\n" }.joined()
        let file = FileDiff.fromTextsWithContext(path: "source", old: old, new: "new\n" + old.dropFirst(4), context: 1001)
        for erased in [false, true] {
            let rt = Runtime(state: App(diff: State([file])), viewport: Vec2(340, 160)) { model, _ in
                var view = HeadlessDiff<App>("review").label("Pull request diff")
                    .container(col().size(320, 140)).estimatedRowHeight(.nan).pageStep(3).version(7)
                if erased {
                    view = view.stateLens({ $0.downcast(App.self).diff }, Headless.Lens(\App.diff))
                        .renderRowErased { state, index, row in Self.row(state.downcast(App.self), index, row) }
                        .onActionHandler(.fromErased { state, action, _ in
                            state.downcast(App.self) { $0.actions.append(action) }
                        })
                } else {
                    view = view.state(\.diff).renderRow(Self.row).onAction { state, action, _ in state.actions.append(action) }
                }
                return view.build(model.diff)
            }
            rt.setFullKeyboardAccess(true)
            var time: Double = 0
            rt.frame(at: time)
            func key(_ key: Key) {
                _ = rt.keyDown(KeyEvent(key: key), at: time)
                time += 0.016
                rt.frame(at: time)
            }
            #expect(rt.state.built.rows.count < 40)
            #expect(rt.element(byKey: "review")?.role == .region)
            #expect(rt.element(byKey: "review-f0-hdr")?.role == .button)
            #expect(rt.accessibilityJSON().contains("Diff file source"))
            #expect(rt.accessibilityJSON().contains("Removed, old 1"))
            key(.tab)
            #expect(rt.focusedKey == "review")
            key(.arrowDown)
            #expect(rt.state.diff.cursorRowIndex == 2)
            #expect(rt.accessibilityJSON().contains(#""activeDescendant":"review-f0-h0-l0""#))
            key(.command("c"))
            #expect(rt.state.actions == [.handled, .copyText("old")])
            key(.pageDown)
            #expect(rt.state.diff.cursorRowIndex == 5)
        }
    }
}

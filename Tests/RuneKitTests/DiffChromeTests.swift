import Rune
import Testing
@testable import RuneKit

@Suite("Diff file chrome and whole-document composition")
struct DiffChromeTests {
    private struct App: Sendable {
        var state: DiffState
        var toggled: [(Int, Bool)] = []
    }

    private func fixture(_ count: Int) -> App {
        let old = (1...count).map { "line \($0)\n" }.joined()
        let changed = FileDiff.fromTextsWithContext(path: "a.rs", old: old, new: "new\n" + old, context: count)
        let unchanged = FileDiff.fromTexts(path: "b.rs", old: "one\n", new: "one\n")
        return App(state: DiffState(files: [changed, unchanged]))
    }

    @Test func wholeDiffContainsAllRowsWithoutNestedScrollAndDecoratesFileNotes() throws {
        let rt = Runtime(state: fixture(30), viewport: Vec2(600, 110)) { app, cx in
            DiffView<App>(key: "whole", kit: .neutral(dark: true), state: \.state)
                .whole().headerHeight(28)
                .fileNote { _, file in text("Other changes").key("note-\(file)").h(20) }
                .decorateRow { _, meta, row in col().key("decorate-\(meta.index)").child(row) }
                .build(state: app, cx: cx)
        }
        rt.frame(at: 0)
        #expect(rt.element(byKey: "whole-body") == nil)
        let rows = try #require(rt.element(byKey: "whole-rows"))
        #expect(rows.rect[3] > 500)
        #expect(rt.element(byKey: "whole-header")?.rect[3] == 28)
        #expect(rt.element(byKey: "decorate-0") != nil)
        #expect(rt.element(byKey: "decorate-30") != nil)
        #expect(rt.element(byKey: "note-1") != nil)
        #expect(rt.state.state.stickyFile == nil)
    }

    @Test func nonStickyHeadersAndToggleCallbackPreserveViewportOwnership() throws {
        let rt = Runtime(state: fixture(80), viewport: Vec2(600, 320)) { app, cx in
            DiffView<App>(key: "review", kit: .neutral(dark: false), state: \.state)
                .stickyHeaders(false)
                .headerHeight(32)
                .onFileToggle { app, index, expanded, _ in app.toggled.append((index, expanded)) }
                .build(state: app, cx: cx)
        }
        rt.frame(at: 0)
        #expect(rt.element(byKey: "review-header")?.rect[3] == 32)
        func toggle(_ time: Double) throws {
            let button = try #require(rt.element(byKey: "review-fold"))
            let point = Vec2(button.rect[0] + button.rect[2] / 2, button.rect[1] + button.rect[3] / 2)
            rt.pointerDown(at: point, at: time)
            rt.pointerUp(at: point, at: time + 0.01)
            rt.frame(at: time + 0.02)
        }
        try toggle(0.1)
        #expect(rt.state.toggled.count == 1 && rt.state.toggled.first?.1 == false)
        #expect(rt.state.state.collapsed(file: 0))
        try toggle(0.35)
        #expect(rt.state.toggled.count == 2 && rt.state.toggled.last?.1 == true)
        rt.update(at: 0.5) { _, tx in tx.scrollTo("review-body", offset: Vec2(0, 300), animated: false) }
        for index in 0..<6 { rt.frame(at: 0.5 + Double(index) * 0.02) }
        #expect(rt.state.state.visibleRows.lowerBound > 0)
        #expect(rt.state.state.stickyFile == nil)
    }
}

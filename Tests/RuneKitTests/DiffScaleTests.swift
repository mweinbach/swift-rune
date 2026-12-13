@testable import Rune
@testable import RuneKit
import Testing

@Suite("Scaled diff layout and selectable code")
@MainActor
struct DiffScaleTests {
    private struct Model {
        var diff: DiffState
        var spaces = false
    }

    @Test func headerGapNoteAndCommentScaleTogether() throws {
        let old = (1...14).map { "line \($0)" }
        var new = old
        new[8] = "edited"
        let changed = FileDiff.fromTexts(path: "a.md", old: old.joined(separator: "\n"), new: new.joined(separator: "\n"))
        let clean = FileDiff.fromTexts(path: "b.md", old: "a", new: "a")
        let kit = Kit.neutral(dark: false).withTextScale(1.5)
        let runtime = Runtime(state: Model(diff: DiffState(files: [changed, clean])), viewport: Vec2(840, 900)) { app, cx in
            DiffView<Model>(key: "r", kit: kit, state: \.diff)
                .foldRow(.lineInfo)
                .onComment { _, _, _ in }
                .build(state: app, cx: cx)
        }
        runtime.frame(at: 0)
        #expect(runtime.state.diff.currentLineHeight == 30)
        #expect(runtime.element(byKey: "r-header")?.rect[3] == 66)
        #expect(runtime.element(byKey: "r-gap-0")?.rect[3] == 48)
        #expect(runtime.element(byKey: "r-gap-0-count") != nil)
        #expect(runtime.element(byKey: "r-gap-0-underlined") != nil)
        #expect(runtime.element(byKey: "r-f1-empty")?.rect[3] == 60)
        let button = try #require(runtime.elements().first { $0.key?.hasSuffix("-plus") == true })
        #expect(button.rect[2] == 24 && button.rect[3] == 24)
        let second = try #require(runtime.element(byKey: "r-f1-header"))
        let root = try #require(runtime.element(byKey: "r-header"))
        let offset = second.rect[1] - root.rect[1]
        #expect(runtime.state.diff.fileAtY(offset - 2) == 0)
        #expect(runtime.state.diff.fileAtY(offset + 2) == 1)
    }

    @Test func keyboardShowsCommentAndTrailingSpacePolicyChangesOnMountedLine() throws {
        let file = FileDiff.fromTexts(path: "a.swift", old: "old line", new: "new line")
        let runtime = Runtime(state: Model(diff: DiffState(diff: file)), viewport: Vec2(740, 280)) { app, cx in
            DiffView<Model>(key: "d", kit: .neutral(dark: false), state: \.diff)
                .focusable().onComment { _, _, _ in }.trailingSpaceOnDoubleClick(app.spaces)
                .build(state: app, cx: cx)
        }
        runtime.frame(at: 0)
        func element(_ key: String) throws -> El<Model> {
            try #require(runtime.flatNodes.first(where: { $0.key == key })?.el)
        }
        #expect(try element("d-n-1-plus").groupOpacity != nil)
        #expect(try element("d-code-1-text")._cold?.trailingSpaceOnDoubleClick == false)
        runtime.update(at: 0.1) { model, _ in
            model.spaces = true
            model.diff.setCursor(DiffCursor(side: .new, line: 1))
        }
        runtime.frame(at: 0.1)
        #expect(try element("d-n-1-plus").groupOpacity == nil)
        #expect(try element("d-code-1-text")._cold?.trailingSpaceOnDoubleClick == true)
    }
}

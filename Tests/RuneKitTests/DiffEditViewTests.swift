import Rune
import Testing
@testable import RuneKit

@Suite("Diff editor focus and callback routing")
@MainActor
struct DiffEditViewTests {
    private struct Change: Equatable {
        let file: Int
        let event: DiffEdit
        let text: String?
    }
    private struct App {
        var diff: DiffState
        var events: [Change] = []
        var cancel = false
        var stopOnChange = false
    }

    @MainActor private final class Fixture {
        let runtime: Runtime<App>
        private var time: Double = 0

        init(mode: DiffMode = .unified, callback: Bool = true) {
            let files = [
                FileDiff.fromTexts(path: "a.rs", old: "old\nkeep\n", new: "new\nkeep\n"),
                FileDiff.between(oldPath: nil, newPath: "b.rs", old: "", new: "two\n"),
            ]
            runtime = Runtime(state: App(diff: DiffState(files: files, mode: mode)), viewport: Vec2(840, 480)) { state, cx in
                var view = DiffView<App>(key: "review", kit: .neutral(dark: false), state: \.diff).focusable()
                if callback {
                    view = view.onEdit { app, file, event, _ in
                        app.events.append(Change(file: file, event: event, text: app.diff.editText))
                        if event == .escape && app.cancel { app.diff.cancelEdit() }
                        if event == .changed && app.stopOnChange { app.diff.stopEdit() }
                    }
                }
                return view.build(state: state, cx: cx)
            }
            settle()
        }

        func settle() {
            for _ in 0..<3 { time += 0.016; runtime.frame(at: time) }
        }

        func start(_ file: Int = 0, line: UInt32 = 1) {
            runtime.update(at: time) { state, _ in state.diff.startEdit(file, line: line) }
            settle()
        }

        func key(_ key: Key, settleAfter: Bool = true) {
            _ = runtime.keyDown(KeyEvent(key: key), at: time)
            if settleAfter { settle() }
        }

        func click(_ key: String) throws {
            let rect = try #require(runtime.element(byKey: key)).visible
            let p = Vec2(rect[0] + 2, rect[1] + 6)
            runtime.pointerDown(at: p, at: time)
            runtime.pointerUp(at: p, at: time + 0.001)
            settle()
        }
    }

    @Test func unifiedEditorChangesFilesAndRespectsEscapeOwner() throws {
        let app = Fixture()
        let rt = app.runtime
        #expect(rt.element(byKey: "review-edit-field") == nil)
        app.start()
        #expect(rt.element(byKey: "review-df0.edit") != nil)
        #expect(rt.element(byKey: "review-edit-field")?.role == .textInput)
        try app.click("review-code-0")
        #expect(rt.state.diff.editing == 0 && rt.state.diff.editField?.text == "new")
        try app.click("review-edit-field")
        app.key(.text("Z"))
        #expect(rt.state.diff.editText == "Znew\nkeep\n")
        #expect(rt.state.events == [Change(file: 0, event: .changed, text: "Znew\nkeep\n")])
        try app.click("review-f1-code-0")
        #expect(rt.state.diff.editing == 1 && rt.focusedKey == "review-edit-field")
        #expect(rt.state.events.suffix(2) == [
            Change(file: 0, event: .left, text: "Znew\nkeep\n"),
            Change(file: 1, event: .started, text: "two\n"),
        ])
        app.key(.escape)
        #expect(rt.state.events.last?.event == .escape && rt.state.diff.editing == 1)
        app.key(.text("X"))
        #expect(rt.state.diff.editText == "Xtwo\n")
        rt.update(at: 2) { state, _ in state.cancel = true }
        app.key(.escape)
        #expect(rt.state.diff.editing == nil)
        #expect(rt.state.diff.files[1].text(.new) == "two\n")
        #expect(rt.element(byKey: "review-edit-field") == nil)
    }

    @Test func splitModeKeepsOldSideReadOnlyAndRetainsFocusAcrossRows() throws {
        let app = Fixture(mode: .split)
        let rt = app.runtime
        app.start()
        let field = try #require(rt.element(byKey: "review-edit-field"))
        let old = try #require(rt.element(byKey: "review-scode-o-0"))
        #expect(field.rect[0] > old.rect[0] && old.role != .textInput)
        try app.click("review-ccode-o-1")
        #expect(rt.state.diff.editLine?.line == 1)
        try app.click("review-ccode-n-1")
        #expect(rt.state.diff.editLine?.line == 2 && rt.focusedKey == "review-edit-field")
        app.key(.text("X"))
        #expect(rt.state.diff.editText == "new\nXkeep\n")
        app.key(.arrowUp)
        app.key(.enter)
        #expect(rt.state.diff.editLine?.line == 2 && rt.focusedKey == "review-edit-field")
        rt.paste("\ta\nb")
        app.settle()
        #expect(rt.state.diff.editText == "n\n\ta\nbew\nXkeep\n")
        #expect(rt.state.diff.editLine?.line == 3 && rt.state.events.last?.event == .changed)
        app.start(1)
        #expect(rt.element(byKey: "review-df1.edit") != nil)
        #expect(rt.state.diff.singleColumn(file: 1) == .new)
    }

    @Test func escapeCommitsByDefaultAndAClosedOptionalFieldRejectsLateInput() {
        let app = Fixture(callback: false)
        app.start()
        let rt = app.runtime
        #expect(rt.focusedKey == "review-edit-field")
        app.key(.text("!"))
        app.key(.escape)
        #expect(rt.state.diff.editing == nil)
        #expect(rt.state.diff.files[0].text(.new) == "!new\nkeep\n")
        let immediate = Fixture()
        immediate.start()
        immediate.runtime.update(at: 0.12) { state, _ in state.stopOnChange = true }
        immediate.key(.text("A"), settleAfter: false)
        immediate.key(.text("B"))
        #expect(immediate.runtime.state.diff.editing == nil)
        #expect(immediate.runtime.state.diff.files[0].text(.new) == "Anew\nkeep\n")
        #expect(immediate.runtime.state.events.count == 1)
    }
}

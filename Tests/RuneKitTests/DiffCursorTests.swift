import Rune
import Testing
@testable import RuneKit

@Suite("Diff cursor and focused key actions")
struct DiffCursorTests {
    private func makeState() -> DiffState {
        let first = FileDiff.fromTexts(path: "a.rs", old: "one\nold\nthree\n", new: "one\nnew\nthree\n")
        let second = FileDiff.fromTexts(path: "b.rs", old: "", new: "a\nb\n")
        return DiffState(files: [first, second])
    }

    @Test func cursorSkipsHeadersAndNotesAndExtendsAcrossSidesAndFiles() {
        var state = makeState()
        state.annotations = [DiffAnnotation(id: "n", file: 0, side: .new, line: 1, body: "note")]
        func action(_ key: Key, _ mods: Mods = .none) -> DiffAction {
            var tx = Tx()
            return state.handleKey(KeyEvent(key: key, mods: mods), tx: &tx)
        }
        #expect(action(.enter) == .ignored)
        #expect(action(.arrowDown) == .handled)
        let first = DiffCursor(side: .new, line: 1)
        #expect(state.cursor == first)
        #expect(action(.arrowUp) == .handled && state.cursor == first)
        let old = DiffCursor(side: .old, line: 2)
        let middle = DiffLineRange(start: first.at, end: old.at)
        #expect(action(.arrowDown, Mods(shift: true)) == .select(middle))
        #expect(state.cursor == old)
        #expect(action(.enter) == .comment(middle))
        #expect(state.selectedText() == "one")
        #expect(action(.arrowDown, Mods(shift: true)) == .select(.init(start: first.at, end: .init(side: .new, line: 2))))
        #expect(state.selectedText() == "one\nnew")
        #expect(action(.arrowUp, Mods(shift: true)) == .select(middle))
        #expect(action(.escape) == .select(nil))
        #expect(action(.text(" ")) == .select(.line(old.at)))
        #expect(action(.text(" ")) == .select(nil))
        #expect(action(.end, Mods(shift: true)) == .select(.line(.init(side: .new, line: 2), file: 1)))
        #expect(action(.pageUp) == .handled && state.cursor == first)
        #expect(action(.pageDown) == .handled && state.cursor?.file == 1)
        state.setCollapsed(file: 1, true)
        #expect(state.cursor == nil)
        #expect(action(.end) == .handled && state.cursor == DiffCursor(side: .new, line: 3))
        #expect(action(.home) == .handled && state.cursor == first)
        #expect(action(.arrowLeft) == .ignored)
    }

    @Test func splitSidePreferenceAndNavigationJumps() {
        var state = makeState()
        state.mode = .split
        func action(_ key: Key) -> DiffAction {
            var tx = Tx()
            return state.handleKey(KeyEvent(key: key), tx: &tx)
        }
        #expect(action(.home) == .handled)
        #expect(action(.arrowLeft) == .handled)
        #expect(state.cursor == .init(side: .old, line: 1))
        #expect(action(.arrowDown) == .handled)
        #expect(state.cursor == .init(side: .old, line: 2))
        #expect(state.cursorKey() == "diff-so-1-pane")
        #expect(action(.arrowRight) == .handled)
        #expect(state.cursor == .init(side: .new, line: 2))
        #expect(action(.text("]")) == .handled)
        #expect(state.cursor == .init(file: 1, side: .new, line: 1))
        #expect(action(.arrowLeft) == .ignored)
        #expect(action(.text("[")) == .handled)
        #expect(state.cursor == .init(side: .new, line: 1))
        state.setCursor(.init(side: .old, line: 99))
        #expect(state.cursor == nil)
    }

    private struct App: Sendable {
        var diff: DiffState
        var phases: [DiffSelectPhase] = []
        var selected: [DiffLineRange?] = []
        var comments: [DiffLineRange] = []
    }

    @Test @MainActor
    func mountedCursorPublishesActiveDescendantAndEmitsOneSelectionLifecycle() throws {
        let rt = Runtime(state: App(diff: makeState()), viewport: Vec2(540, 330)) { s, cx in
            DiffView<App>(key: "review", kit: .neutral(dark: true), state: \.diff)
                .focusable()
                .onSelect { s, range, _ in s.selected.append(range) }
                .onSelectEvent { s, event, _ in s.phases.append(event.phase) }
                .onComment { s, range, _ in s.comments.append(range) }
                .commentFilter { _, line in line.side == .old }
                .build(state: s, cx: cx)
        }
        rt.setFullKeyboardAccess(true)
        var time = 0.0
        func frame() {
            time += 0.016
            rt.frame(at: time)
        }
        func key(_ key: Key, _ mods: Mods = .none) {
            _ = rt.keyDown(KeyEvent(key: key, mods: mods), at: time)
            frame()
        }
        frame()
        rt.update(at: time) { _, tx in tx.focus("review") }
        frame()
        key(.home)
        #expect(rt.focusedKey == "review")
        let target = try #require(rt.state.diff.cursorKey(keyPrefix: "review"))
        #expect(rt.element(byKey: target)?.role == .listItem)
        #expect(rt.accessibilityJSON().contains("\"activeDescendant\":\"\(target)\""))
        key(.enter)
        #expect(rt.state.comments == [.line(.init(side: .old, line: 1))])
        key(.arrowDown, Mods(shift: true))
        let range = try #require(rt.state.diff.selectedRange)
        #expect(rt.state.phases == [.active(range), .ended(range)])
        #expect(rt.state.selected == [range])
        key(.escape)
        #expect(rt.state.phases.suffix(2) == [.active(nil), .ended(nil)])
        #expect(rt.state.selected == [range, nil])
        rt.update(at: time) { s, _ in s.diff.setMode(.split) }
        frame()
        key(.arrowRight)
        let pane = try #require(rt.state.diff.cursorKey(keyPrefix: "review"))
        #expect(rt.element(byKey: pane)?.role == .listItem)
        #expect(rt.accessibilityJSON().contains("\"activeDescendant\":\"\(pane)\""))
    }
}

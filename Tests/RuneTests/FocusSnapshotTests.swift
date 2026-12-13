import Testing
@testable import Rune

@Suite @MainActor
struct FocusSnapshotTests {
    private struct Event: Equatable {
        var focused: String?
        var path: String?
        var inRow: Bool
        var inLink: Bool

        init(_ tx: borrowing Tx) {
            focused = tx.focused()
            path = tx.focusedPath()
            inRow = tx.focusWithin("list/row/0/edit")
            inLink = tx.focusWithin("article/body/docs-link")
        }
    }

    private struct Model {
        var transitions: [Event] = []
        var keys: [Event] = []
    }

    @Test(arguments: [false, true])
    func authoredPathStaysConsistentAcrossFocusKeyAndLinkEvents(native: Bool) throws {
        let rt = Runtime(state: Model(), viewport: Vec2(320, 240)) { _, _ in
            col().key("page").sizeFull()
                .child(col().key("list").child(col().key("row/0")
                    .child(col().child(el().key("edit").size(120, 32).focusable(true)
                        .onFocusChange { state, _, tx in state.transitions.append(Event(tx)) }
                        .onKeyUp { state, _, tx in state.keys.append(Event(tx)); return true }))))
                .child(col().key("article").child(text("Read docs").key("body").size(180, 32)
                    .link(TextLink(0..<9, id: "docs-link"))
                    .onFocusChange { state, _, tx in state.transitions.append(Event(tx)) }
                    .onLink { _, _, _ in }))
        }
        func paint(_ time: Double) {
            if native { _ = rt.renderFrame(at: time) } else { _ = rt.frame(at: time) }
        }
        paint(0)
        let empty = rt.makeTx(at: 0)
        #expect(empty.focused() == nil && empty.focusedPath() == nil)
        #expect(!empty.focusWithin("page"))
        rt.update(at: 0.01) { _, tx in tx.focus("edit") }
        paint(0.02)
        let edit = rt.makeTx(at: 0.02)
        let editPath = try #require(rt.element(byKey: "edit")?.path)
        #expect(edit.focusedPath() == editPath)
        #expect(edit.focused() == "edit")
        #expect(edit.focusWithin("page/list/row/0/edit"))
        #expect(edit.focusWithin("row/0"))
        #expect(edit.focusWithin("list/row/0"))
        #expect(!edit.focusWithin("0/edit"))
        #expect(!edit.focusWithin("row"))
        #expect(!edit.focusWithin(""))
        #expect(rt.state.transitions == [Event(edit)])
        _ = rt.keyUp(KeyEvent(key: .f(6)), at: 0.03)
        #expect(rt.state.keys == [Event(edit)])
        rt.update(at: 0.04) { _, tx in tx.focus("docs-link", ring: true) }
        paint(0.05)
        let link = rt.makeTx(at: 0.05)
        #expect(link.focused() == "docs-link")
        #expect(link.focusedPath() == rt.element(byKey: "body")?.path)
        #expect(link.focusWithin("article/body/docs-link"))
        #expect(link.focusWithin("article/body"))
        #expect(link.focusWithin("docs-link"))
        #expect(!link.focusWithin("list"))
        #expect(rt.state.transitions == [Event(edit), Event(link), Event(link)])
        rt.update(at: 0.06) { _, tx in tx.blur() }
        paint(0.07)
        #expect(rt.makeTx(at: 0.07).focusedPath() == nil)
        #expect(rt.state.transitions.last == Event(empty))
        #expect(edit.focusedPath() == editPath)
        #expect(link.focused() == "docs-link")
    }

    @Test
    func unkeyedTargetUsesSiblingIndexInsteadOfTraversalOrder() throws {
        let rt = Runtime(state: (), viewport: Vec2(320, 180)) { _, _ in
            col().key("group").sizeFull()
                .child(col().child(el().size(30, 15)))
                .child(el().size(100, 32).focusable(true).autofocus(true))
        }
        _ = rt.frame(at: 0)
        let target = try #require(rt.elements().first { $0.focused })
        let tx = rt.makeTx(at: 0)
        #expect(tx.focused() == "#1")
        #expect(tx.focusedPath() == target.path)
        #expect(tx.focusWithin("group"))
    }

    @Test
    func focusedOffscreenEditorPreservesAuthoredAncestryPrivacyAndWriteGuards() throws {
        struct Rows {
            var fields = (0..<100).map { _ in TextEdit("text") }
            var readOnly = false
        }
        let rt = Runtime(state: Rows(), viewport: Vec2(200, 200)) { state, _ in
            col().key("viewport").size(200, 200).scrollY(stickBottom: false).readOnly(state.readOnly)
                .child(col().key("rows").wFull()
                    .virtualRows(count: 100, estimatedRowHeight: 40, key: { _, i in "row/\(i)" }) { _, i in
                        col().size(200, 40).secure()
                            .child(textInput(key: "edit", \Rows.fields[i]).size(200, 40))
                    })
        }
        _ = rt.frame(at: 0)
        rt.pointerDown(at: Vec2(10, 16), at: 0.01)
        rt.pointerUp(at: Vec2(10, 16), at: 0.015)
        _ = rt.frame(at: 0.018)
        let initial = try #require(rt.makeTx(at: 0.018).focusedPath())
        rt.wheelXY(100, 100, dx: 0, dy: -2000, at: 0.02)
        _ = rt.frame(at: 0.04)
        #expect(rt.element(byKey: "row/0") == nil)
        let tx = rt.makeTx(at: 0.04)
        #expect(tx.focused() == "edit")
        #expect(tx.focusedPath() == initial)
        #expect(tx.focusWithin("viewport/rows/row/0/edit"))
        #expect(!tx.focusWithin("row/1"))
        #expect(rt.hasSecureFocus)
        #expect(rt.focusedImeSnapshot() == nil)
        rt.update(at: 0.05) { state, _ in state.readOnly = true }
        _ = rt.frame(at: 0.06)
        #expect(!rt.makeTx(at: 0.06).textFocused())
        rt.paste("bad")
        _ = rt.frame(at: 0.07)
        #expect(rt.state.fields[0].text == "text")
    }
}

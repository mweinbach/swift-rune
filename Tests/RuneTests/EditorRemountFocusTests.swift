import Testing
@testable import Rune

@Suite("Editor focus across unmounts")
@MainActor
struct EditorRemountFocusTests {
    private struct Form {
        var first = TextEdit("same content")
        var second = TextEdit("same content")
        var showFirst = true
        var firstKey = "first"
    }

    private func make() -> Runtime<Form> {
        let rt = Runtime(state: Form(), viewport: Vec2(300, 180)) { model, cx in
            cx.noFocusRescue()
            var root: El<Form> = col().sizeFull()
            if model.showFirst {
                root = root.child(textInput(key: model.firstKey, \Form.first).size(180, 32))
            }
            return root.child(textInput(key: "second", \Form.second).size(180, 32))
        }
        _ = rt.frame(at: 0)
        commit(rt) { _, tx in tx.focus("first", ring: true) }
        #expect(rt.state.first.focused)
        return rt
    }

    private func commit(_ rt: Runtime<Form>, _ update: (inout Form, inout Tx) -> Void) {
        let now = rt.currentTime + 0.01
        rt.update(at: now) { form, tx in
            tx.instant()
            update(&form, &tx)
        }
        _ = rt.frame(at: now)
    }

    @Test(arguments: ["first", "moved"])
    func staleEditorReturningUnderEitherKeyDoesNotStealFocus(key: String) {
        let rt = make()
        commit(rt) { form, tx in
            form.showFirst = false
            tx.focusWhenShown("second", ring: true)
        }
        #expect(rt.focusedKey == "second")
        // The first binding no longer exists. Only the model can retain its
        // old flag until that binding is safely mounted again.
        #expect(rt.state.first.focused)
        #expect(rt.state.second.focused)
        commit(rt) { form, _ in
            form.firstKey = key
            form.showFirst = true
        }
        #expect(rt.focusedKey == "second")
        #expect(rt.state.second.focused)
        #expect(!rt.state.first.focused)
        #expect(!rt.editorFocusMemory.hasDetached)
        commit(rt) { form, _ in form.first.focused = true }
        #expect(rt.focusedKey == key)
        #expect(!rt.state.second.focused)
    }

    @Test(arguments: ["token", "replacement", "transaction"])
    func newRequestsOnRemountStillWin(kind: String) {
        let rt = make()
        commit(rt) { form, _ in form.showFirst = false }
        commit(rt) { _, tx in tx.focus("second") }
        #expect(rt.state.first.focused && rt.focusedKey == "second")
        commit(rt) { form, tx in
            form.showFirst = true
            switch kind {
            case "token":
                form.first.focused = false
                form.first.focused = true
            case "replacement":
                form.first = TextEdit("same content")
                form.first.focused = true
            default:
                tx.focus("first")
            }
        }
        #expect(rt.focusedKey == "first")
        #expect(rt.state.first.focused)
        #expect(!rt.state.second.focused)
    }

    @Test func aReturningEditorCanResumeWhenNothingElseIsFocused() {
        let rt = make()
        commit(rt) { form, _ in form.showFirst = false }
        #expect(rt.focusedPath == nil)
        commit(rt) { form, _ in form.showFirst = true }
        #expect(rt.focusedKey == "first")
        #expect(rt.state.first.focused)
    }

    @Test func stampsFollowCopiesAndDoNotParticipateInEqualityOrRetainEditors() {
        var original = TextEdit("same content")
        var equal = original
        original.focused = true
        equal.focused = true
        #expect(original == equal)
        #expect(original.focusIdentity !== equal.focusIdentity)
        var copy = original
        copy.replaceText("replacement")
        #expect(copy.focusIdentity === original.focusIdentity)
        var memory = EditorFocusMemory()
        memory.active = original.focusIdentity
        memory.recordUnmount()
        original.focused = false
        #expect(copy.focused)
        copy.focused = false
        #expect(memory.active == nil)
        memory.finish()
        #expect(!memory.hasDetached)
    }

    @Test func aMountedFieldKeepsFocusWhenAnOffscreenBindingReturns() {
        struct Page {
            var row = TextEdit("row")
            var title = TextEdit("title")
            var showList = true
        }
        let rt = Runtime(state: Page(), viewport: Vec2(200, 200)) { page, _ in
            var root: El<Page> = col().sizeFull()
                .child(textInput(key: "title", \Page.title).size(160, 32))
            if page.showList {
                var rows: [El<Page>] = (0..<60).map { i in el().key("item-\(i)").size(160, 40) }
                rows.append(textInput(key: "tail", \Page.row).size(160, 40))
                root = root.child(col().key("viewport").size(180, 120).scroll(ScrollSpec(stickBottom: false))
                    .child(col().key("rows").wFull().virtualize(40).children(rows)))
            }
            return root
        }
        _ = rt.frame(at: 0)
        rt.update { state, tx in state.row.focused = true; tx.instant() }
        _ = rt.frame(at: 0.01)
        #expect(rt.focusedKey == "tail")
        rt.update { state, tx in
            state.showList = false
            tx.focusWhenShown("title", ring: true)
            tx.instant()
        }
        _ = rt.frame(at: 0.02)
        #expect(rt.focusedKey == "title")
        #expect(rt.state.row.focused)
        rt.update { state, tx in state.showList = true; tx.instant() }
        _ = rt.frame(at: 0.03)
        #expect(rt.element(byKey: "tail") == nil)
        #expect(rt.focusedKey == "title")
        #expect(!rt.state.row.focused)
    }
}

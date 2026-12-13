import Testing
@testable import Rune

@Suite("Select all group routing")
@MainActor
struct SelectAllRoutingTests {
    private struct Model {
        var two: Bool
        var field = TextEdit("editor")
        var appTakes = false
        var appSaw = 0
    }

    private func make(two: Bool) -> Runtime<Model> {
        let rt = Runtime(state: Model(two: two), viewport: Vec2(300, 300), pixelScale: 1) { state, _ in
            func label(_ content: String, _ key: String) -> El<Model> {
                text(content).key(key).font(TextStyle(size: 14, weight: 400).lh(20)).w(200).selectable(true)
            }
            var root: El<Model> = col().key("root").size(300, 300).p(10).focusable(true)
                .onKey { model, event, _ in
                    guard model.appTakes, event.key == .command("a") else { return false }
                    model.appSaw += 1
                    return true
                }
                .child(col().key("one").selectionGroup().child(label("alpha one", "a0")).child(label("alpha two", "a1")))
            if state.two {
                root = root.child(col().key("two").selectionGroup().mt(10)
                    .child(label("beta one", "b0")).child(label("beta two", "b1")))
            }
            return root.child(textInput(key: "field", \Model.field).size(200, 24).mt(10))
                .child(el().key("blank").size(200, 60))
        }
        _ = rt.frame(at: 0)
        return rt
    }

    private func click(_ key: String, _ runtime: Runtime<Model>) throws {
        let rect = try #require(runtime.element(byKey: key)?.rect)
        let center = Vec2(rect[0] + rect[2] / 2, rect[1] + rect[3] / 2)
        runtime.pointerDown(at: center, at: 0)
        runtime.pointerUp(at: center, at: 0)
        _ = runtime.frame(at: 0)
    }

    private func selectAll(_ rt: Runtime<Model>) {
        _ = rt.keyDown(KeyEvent(key: .command("a"), mods: Mods(cmd: true)), at: 0)
        _ = rt.frame(at: 0)
    }

    @Test func onlyGroupWinsUnlessThereIsAnAmbiguity() {
        let sole = make(two: false)
        selectAll(sole)
        #expect(sole.selectedText() == "alpha one\nalpha two")
        let ambiguous = make(two: true)
        selectAll(ambiguous)
        #expect(ambiguous.selectedText() == nil)
    }

    @Test func remembersLastHitThroughBlankClicksAndFallsBackAfterUnmount() throws {
        for unmount in [false, true] {
            let rt = make(two: true)
            try click(unmount ? "b0" : "b1", rt)
            try click("blank", rt)
            #expect(rt.selectedText() == nil)
            if unmount {
                rt.update { s, _ in s.two = false }
                _ = rt.frame(at: 0)
            }
            selectAll(rt)
            #expect(rt.selectedText() == (unmount ? "alpha one\nalpha two" : "beta one\nbeta two"))
        }
    }

    @Test func fieldAndHandledAppCommandsPrecedeDocumentFallback() throws {
        let field = make(two: false)
        try click("field", field)
        selectAll(field)
        #expect(field.selectedText() == nil)
        #expect(field.state.field.hasSelection)
        let app = make(two: false)
        app.update { state, tx in
            state.appTakes = true
            tx.focus("root")
        }
        _ = app.frame(at: 0)
        selectAll(app)
        #expect(app.state.appSaw == 1)
        #expect(app.selectedText() == nil)
    }
}

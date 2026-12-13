import Testing
@testable import Rune

@Suite
@MainActor
struct TextboxInputTests {
    private struct Model {
        var primary = TextEdit("abc")
        var second = TextEdit("xyz")
        var enabled = false
        var intercepted = 0
    }

    private func runtime(native: Bool) -> Runtime<Model> {
        let rt = Runtime(state: Model(), viewport: Vec2(240, 120), pixelScale: 2) { model, _ in
            col().size(240, 120)
                .child(el().key("box").role(.textInput).size(220, 60)
                    .child(textInput(key: "editor", \Model.primary).size(90, 32)
                        .absolute(x: 28, y: 10)
                        .onInputPress { state, _, _ in state.intercepted += 1; return true })
                    .child(textInput(key: "second", \Model.second).size(64, 32)
                        .absolute(x: 124, y: 10).disabled(!model.enabled)))
                .child(el().key("empty").role(.textInput).size(220, 60))
        }
        if native { _ = rt.renderFrame(at: 0) } else { _ = rt.frame(at: 0) }
        return rt
    }

    @Test(arguments: [false, true])
    func wrapperFindsTheSingleFocusableEditor(native: Bool) throws {
        let rt = runtime(native: native)
        let box = try #require(rt.flatNodes.first { $0.key == "box" }?.index)
        let first = try #require(rt.flatNodes.first { $0.key == "editor" }?.index)
        let second = try #require(rt.flatNodes.first { $0.key == "second" }?.index)
        let empty = try #require(rt.flatNodes.first { $0.key == "empty" }?.index)
        #expect(rt.layoutObservers.editors == [first, second])
        #expect(rt.textboxInput(box) == first)
        #expect(rt.textboxInput(first) == first)
        #expect(rt.textboxInput(second) == nil)
        #expect(rt.textboxInput(empty) == nil)
        #expect(rt.textboxInput(0) == nil)
        #expect(rt.secondaryTarget(at: Vec2(6, 20))?.path == rt.flatNodes[first].path)
        for i in rt.flatNodes.indices {
            #expect(rt.textboxInput(i) == rt.textboxInput(i, indexed: false))
        }
        rt.state.enabled = true
        rt.invalidate()
        if native { _ = rt.renderFrame(at: 1) } else { _ = rt.frame(at: 1) }
        #expect(rt.textboxInput(box) == nil)
        #expect(rt.textboxInput(second) == second)
        #expect(rt.secondaryTarget(at: Vec2(6, 20)) == nil)
        rt.pointerDown(at: Vec2(6, 20), at: 2)
        rt.pointerUp(at: Vec2(6, 20), at: 2.1)
        #expect(rt.focusedKey == nil)
        #expect(rt.state.intercepted == 0)
    }

    @Test(arguments: [false, true])
    func paddingSetsCaretWithoutInvokingEditorContentHandler(native: Bool) {
        let rt = runtime(native: native)
        rt.pointerDown(at: Vec2(4, 24), at: 0.1)
        rt.pointerUp(at: Vec2(4, 24), at: 0.2)
        #expect(rt.focusedKey == "editor")
        #expect(rt.state.primary.cursor == 0)
        #expect(rt.state.intercepted == 0)
        rt.pointerDown(at: Vec2(60, 24), at: 1.1)
        rt.pointerUp(at: Vec2(60, 24), at: 1.2)
        #expect(rt.state.primary.cursor == 0)
        #expect(rt.state.intercepted == 1)
        rt.touchDown(id: 7, at: Vec2(210, 24), time: 2.1)
        #expect(rt.state.primary.cursor == 0)
        rt.touchUp(id: 7, at: Vec2(210, 24), time: 2.2)
        #expect(rt.state.primary.cursor == 3)
        #expect(rt.state.intercepted == 1)
    }

    @Test func primarySelectionPastableAtWrapper() {
        let rt = runtime(native: false)
        #expect(rt.primaryPasteDown(at: Vec2(6, 20), now: 0.2))
        #expect(rt.focusedKey == "editor")
        #expect(rt.state.primary.cursor == 0)
        #expect(rt.state.intercepted == 0)
    }
}

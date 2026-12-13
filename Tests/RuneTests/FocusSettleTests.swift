import Testing
@testable import Rune
@testable import RuneMotion

@Suite @MainActor
struct FocusSettleTests {
    @Test
    func focusMovesLightKeyboardGroupsImmediatelyUntilUnmounted() throws {
        let rt = Runtime(state: true, viewport: Vec2(250, 200)) { show, _ in
            var content: El<Bool> = col().sizeFull()
            if show {
                content = content.child(col().key("group").size(120, 40)
                    .hoverGroup().hoverMotion(.instant, .instant)
                    .child(el().key("inside").size(90, 30).focusable(true)))
            }
            return content
                .child(el().key("first").size(100, 40).focusable(true))
                .child(el().key("second").size(100, 40).focusable(true))
        }
        _ = rt.frame(at: 0)
        #expect(rt.layoutObservers.hasKeyboardHoverGroup)
        let group = try #require(rt.flatNodes.first { $0.key == "group" }?.nodeId)
        let inside = try #require(rt.element(byKey: "inside")?.path)
        let first = try #require(rt.element(byKey: "first")?.path)
        let second = try #require(rt.element(byKey: "second")?.path)
        let passes = rt.interactionFrame.passes
        let commits = rt.commitCount
        rt.setFocus(path: inside, keyboard: true, at: 0.01)
        #expect(rt.interactionFrame.passes == passes + 1)
        #expect(rt.hoverTarget(group) == 1)
        rt.setFocus(path: inside, keyboard: true, at: 0.02)
        #expect(rt.interactionFrame.passes == passes + 1)
        rt.setFocus(path: first, keyboard: true, at: 0.03)
        #expect(rt.interactionFrame.passes == passes + 2)
        #expect(rt.hoverTarget(group) == 0)
        #expect(rt.commitCount == commits)
        rt.update(at: 0.04) { show, tx in show = false; tx.instant() }
        _ = rt.frame(at: 0.05)
        #expect(!rt.layoutObservers.hasKeyboardHoverGroup)
        let after = rt.interactionFrame.passes
        rt.setFocus(path: second, keyboard: true, at: 0.06)
        #expect(rt.focusedKey == "second")
        rt.setFocus(path: first, keyboard: true, at: 0.07)
        #expect(rt.interactionFrame.passes == after)
    }

    @Test
    func modelFocusedInputRespectsDisabledAncestorsAndOptOut() {
        struct Editor {
            var field = TextEdit("hello")
            var disabled = false
            var optOut = false
            var tick = 0
        }
        let rt = Runtime(state: Editor(), viewport: Vec2(300, 400)) { model, _ in
            var field = textInput(key: "field", \Editor.field).size(140, 40)
            if model.optOut { field = field.focusable(false) }
            var tree: El<Editor> = col().child(text("tick \(model.tick)"))
            for level in 0..<20 { tree = col().key("level \(level)").child(tree) }
            return col().sizeFull()
                .child(col().key("pane").disabled(model.disabled).child(field))
                .child(tree)
        }
        _ = rt.frame(at: 0)
        #expect(rt.layoutObservers.editors.count == 1)
        #expect(rt.layoutObservers.modelFocusRequests.isEmpty)
        rt.update { state, _ in state.field.focused = true }
        _ = rt.frame(at: 0.01)
        #expect(rt.focusedKey == "field")
        rt.update { state, _ in state.tick += 1 }
        _ = rt.frame(at: 0.02)
        #expect(rt.layoutObservers.modelFocusRequests.count == 1)
        #expect(rt.focusedKey == "field")
        rt.update { state, _ in state.disabled = true }
        _ = rt.frame(at: 0.03)
        #expect(rt.focusedPath == nil && !rt.state.field.focused)
        rt.update { state, _ in
            state.disabled = false
            state.optOut = true
            state.field.focused = true
        }
        _ = rt.frame(at: 0.04)
        #expect(rt.focusedPath == nil && !rt.state.field.focused)
    }

    @Test
    func settlingWithNoEditorsSkipsInteractionAcrossMemoCommits() throws {
        struct Page { var tick = 0 }
        let rt = Runtime(state: Page(), viewport: Vec2(320, 800)) { page, _ in
            col().sizeFull()
                .child(memo("inert-content", 0) {
                    col().children((0..<304).map { n in el().key("item \(n)").size(15, 1) })
                })
                .child(text("tick \(page.tick)"))
                .child(el().key("first").size(80, 20).focusable(true))
                .child(el().key("last").size(80, 20).focusable(true))
        }
        _ = rt.frame(at: 0)
        #expect(rt.flatNodes.count >= 304)
        #expect(rt.layoutObservers.editors.isEmpty)
        let first = try #require(rt.element(byKey: "first")?.path)
        let last = try #require(rt.element(byKey: "last")?.path)
        let passes = rt.interactionFrame.passes
        rt.setFocus(path: first, keyboard: true, at: 0.01)
        rt.setFocus(path: last, keyboard: true, at: 0.02)
        rt.setFocus(path: nil, keyboard: false, at: 0.03)
        #expect(rt.interactionFrame.passes == passes)
        rt.setFocus(path: first, keyboard: true, at: 0.04)
        rt.update { page, _ in page.tick += 1 }
        _ = rt.frame(at: 0.05)
        #expect(rt.layoutObservers.editors.isEmpty)
        #expect(rt.layoutObservers.modelFocusRequests.isEmpty)
        #expect(rt.focusedKey == "first")
    }
}

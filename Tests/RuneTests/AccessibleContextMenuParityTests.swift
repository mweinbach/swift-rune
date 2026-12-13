import Testing
@testable import Rune

@Suite("Directed accessibility context menus")
struct AccessibleContextMenuParityTests {
    struct State {
        var id = ""
        var press: PointerPress?
        var linkRect: [Float]?
    }

    private func node(_ root: AccessibilityNode, _ id: String) -> AccessibilityNode? {
        if root.id == id { return root }
        for child in root.children {
            if let found = node(child, id) { return found }
        }
        return nil
    }

    @Test("A directed secondary action uses the target’s bottom left corner without moving focus")
    func target() throws {
        let rt = Runtime<State>(state: State(), viewport: Vec2(240, 140)) { state, _ in
            col().size(240, 140).children([
                el().key("photo").role(.button).label("Photo").absolute(x: 20, y: 30)
                    .size(80, 40).bg(.black).onSecondaryClick { state, press, _ in
                        state.id = "photo"
                        state.press = press
                    },
                text(state.id).key("result").absolute(x: 120, y: 0).size(100, 30)
            ])
        }
        _ = rt.renderFrame(at: 0)
        let target = try #require(node(rt.accessibilitySnapshot(), "photo"))
        #expect(target.actions.contains(.showContextMenu))
        #expect(rt.accessibilityAction("photo", .showContextMenu, at: 0.1))
        let press = try #require(rt.state.press)
        #expect(press.button == .secondary)
        #expect(press.window == Vec2(20, 70))
        #expect(press.local == Vec2(0, 40))
        #expect(press.elementSize == Vec2(80, 40))
        #expect(rt.focusedPath == nil)
        _ = rt.renderFrame(at: 0.2)
        #expect(rt.element(byKey: "result")?.text == "photo")
    }

    @Test("Unsupported targets bubble, disabled and inert subtrees block direct and delegated actions")
    func delegate() throws {
        let rt = Runtime<String>(state: "", viewport: Vec2(260, 160)) { _, _ in
            col().size(260, 160).onA11yAction { state, id, action, _ in
                guard action == .showContextMenu else { return false }
                state = id
                return true
            }.children([
                el().key("item").role(.button).size(120, 40),
                el().key("disabled").role(.button).size(120, 40).disabled()
                    .onSecondaryClick { state, _, _ in state = "bad" },
                el().key("inert").role(.button).size(120, 40).inert()
                    .onSecondaryClick { state, _, _ in state = "bad" }
            ])
        }
        _ = rt.frame(at: 0)
        #expect(rt.accessibilityAction("item", .showContextMenu, at: 0.1))
        #expect(!rt.accessibilityAction("disabled", .showContextMenu, at: 0.2))
        #expect(!rt.accessibilityAction("inert", .showContextMenu, at: 0.3))
        #expect(!rt.accessibilityAction("missing", .showContextMenu, at: 0.4))
        #expect(rt.state == "item")
    }

    @Test("Inline links deliver the correct range and a local anchor to their secondary handler")
    func inlineLink() throws {
        let rt = Runtime<State>(state: State(), viewport: Vec2(240, 120)) { _, _ in
            text("Docs About").key("content").size(180, 60).focusable(true)
                .link(TextLink(0..<4, id: "docs")).link(TextLink(5..<10, id: "about"))
                .onLink { state, _ in state.id = "followed" }
                .onLinkSecondary { state, id, press, tx in
                    state.id = id
                    state.press = press
                    state.linkRect = tx.linkRect()
                }
        }
        _ = rt.renderFrame(at: 0)
        let about = try #require(node(rt.accessibilitySnapshot(), "about"))
        #expect(about.actions.contains(.showContextMenu))
        #expect(rt.accessibilityAction("about", .showContextMenu, at: 0.1))
        #expect(rt.state.id == "about")
        let press = try #require(rt.state.press)
        let box = try #require(rt.state.linkRect)
        #expect(box[0] > 0)
        #expect(press.button == .secondary)
        #expect(press.window == Vec2(box[0], box[1] + box[3]))
        #expect(rt.focusedPath == nil)
    }

    @Test("Explicit invalid addresses and disabled link menus cannot fall back to a safe-looking identifier")
    func linkSafety() throws {
        let safe = "https://example.org"
        for mode in 0...2 {
            let rt = Runtime<Void>(state: (), viewport: Vec2(240, 100)) { _, _ in
                text("Page").key("label").size(180, 40)
                    .link(TextLink(0..<4, id: safe, href: mode == 1 ? "javascript:bad()" : nil))
                    .onLink { _, _ in }.linkMenu(mode != 2)
            }
            _ = rt.frame(at: 0)
            let link = try #require(node(rt.accessibilitySnapshot(), safe))
            #expect(link.actions.contains(.showContextMenu) == (mode == 0))
            #expect(rt.accessibilityAction(safe, .showContextMenu, at: 0.1) == (mode == 0))
        }
    }
}

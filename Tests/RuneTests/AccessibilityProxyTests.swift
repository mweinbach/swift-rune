import Foundation
import Testing
@testable import Rune

@Suite("Native accessibility for custom-drawn content")
@MainActor
struct AccessibilityProxyTests {
    private let viewport = Vec2(300, 240)

    private func find(_ id: String, in node: AccessibilityNode) -> AccessibilityNode? {
        if node.id == id { return node }
        for child in node.children {
            if let result = find(id, in: child) { return result }
        }
        return nil
    }

    private func focus(_ node: AccessibilityNode) -> [String] {
        (node.isFocused ? [node.id] : []) + node.children.flatMap { focus($0) }
    }

    private func layout<S>(_ view: El<S>) -> LayoutInputNode {
        LayoutInputNode(style: view.layout, children: view.children.map(layout))
    }

    @Test func passiveRangesAreExactAndOnlyAllocateOnDemand() throws {
        let plain = El<Int>()
        #expect(plain._cold == nil)
        let invalid = plain.a11yScrollY(.nan, min: 0, max: 1)
        #expect(invalid._cold == nil)
        let scroll = plain.a11yScrollY(2, min: 1, max: 3)
        let copied = scroll.a11yClip().a11ySelected(false)
        #expect(scroll._cold?.a11yProxy?.clip == false)
        #expect(copied._cold?.a11yProxy?.selected == false)
        #expect(plain._cold == nil)
        #expect(scroll.a11yScrollY(1, min: 4, max: 0)._cold?.a11yProxy == nil)
        #expect(copied.a11yScrollY(1, min: 1, max: .infinity)._cold?.a11yProxy?.clip == true)
        let initial = 12.75.nextUp
        let rt = Runtime(state: initial, viewport: viewport) { offset, _ in
            col().key("win").children([
                el().key("agents").a11yScrollY(offset, min: -1.25, max: 100.5)
                    .child(el().key("agent").role(.button).label("Agent")),
                el().key("nan").a11yScrollY(.nan, min: 0, max: 1),
                el().key("infinite").a11yScrollY(0, min: 0, max: .infinity),
                el().key("cleared").a11yScrollY(0, min: 1, max: 2).a11yScrollY(1, min: 3, max: 0),
                col().key("native").size(120, 40).scrollY().a11yScrollY(99, min: -1, max: 999)
                    .child(el().size(100, 100).shrink(0)),
                el().a11yScrollY(2, min: 0, max: 10).child(text("inner").key("inner"))
            ])
        }
        rt.frame(at: 0)
        let root = rt.accessibilitySnapshot()
        let agents = try #require(find("agents", in: root))
        #expect(agents.verticalScroll == .init(offset: initial, min: -1.25, max: 100.5))
        #expect(agents.scrollYMin == -1.25)
        #expect(!agents.clipsChildren)
        #expect(agents.extraActions.isEmpty)
        #expect(find("agent", in: root)?.actions.contains(.scrollIntoView) == false)
        for id in ["nan", "infinite", "cleared"] {
            let invalid = try #require(find(id, in: root))
            #expect(invalid.verticalScroll == nil)
        }
        let native = try #require(find("native", in: root))
        #expect(native.verticalScroll == .init(offset: 0, min: 0, max: 60))
        #expect(native.clipsChildren)
        #expect(native.extraActions.contains("set-scroll-offset"))
        #expect(root.children.last?.verticalScroll?.offset == 2)
        #expect(root.children.last?.children.first?.id == "inner")
        let changes = AccessibilityTreeState()
        _ = changes.diff(root: root, windowTitle: "Window")
        rt.update(at: 0.1) { value, _ in value = initial.nextUp }
        rt.frame(at: 0.1)
        let updated = try #require(changes.diff(root: rt.accessibilitySnapshot(), windowTitle: "Window"))
        #expect(updated.updatedNodes.contains { $0.id == "agents" && $0.verticalScroll?.offset == initial.nextUp })
    }

    @Test func clippingRetainsOffscreenIdentityAndOmissionIsLocal() throws {
        let view: El<Int> = el().key("outer").size(300, 240)
            .child(el().absolute(x: 40, y: 20).size(100, 80).a11yClip().children([
                el().key("left").role(.button).focusable(true).onClick { $0 += 1 }
                    .absolute(x: -10, y: 15).size(30, 20),
                el().key("touch").role(.button).focusable(true).onClick { $0 += 1 }
                    .absolute(x: 100, y: 15).size(40, 20),
                el().key("rule").absolute(x: 20, y: 10).size(10, 0),
                el().key("visible").absolute(x: 60, y: 0).size(20, 30).a11yClip()
                    .child(el().key("nested").absolute(x: -20, y: -10).size(60, 60)),
                el().key("disjoint").absolute(x: 120, y: 0).size(30, 30).a11yClip()
                    .child(el().key("zero").absolute(x: -80, y: 5).size(0, 0)),
                el().key("wrap").absolute(x: 5, y: 10).size(20, 30).a11yOmitBounds()
                    .child(el().key("child").absolute(x: 0, y: 0).size(10, 10))
            ]))
        let rt = Runtime(state: 0, viewport: viewport) { _, _ in view }
        rt.frame(at: 0)
        let computed = LayoutEngine.compute(root: layout(view), viewport: viewport)
        let projected = try #require(AccessibilityTreeBuilder.project(element: view, layout: computed, state: 0))
        let inspected = AccessibilityTreeBuilder.project(elements: rt.elements(), focusedPath: nil, viewport: viewport)
        for root in [rt.accessibilitySnapshot(), projected, inspected] {
            #expect(root.children.first?.clipsChildren == true)
            #expect(find("left", in: root)?.bounds == .fromXYWH(40, 35, 20, 20))
            #expect(find("nested", in: root)?.bounds == .fromXYWH(100, 20, 20, 30))
            #expect(find("rule", in: root)?.bounds == .fromXYWH(60, 30, 10, 0))
            #expect(find("child", in: root)?.bounds == .fromXYWH(45, 30, 10, 10))
            for id in ["wrap", "touch", "zero", "disjoint"] {
                let item = try #require(find(id, in: root))
                #expect(item.bounds == nil)
                #expect(AccessibilityDump.dictionary(from: item)["bounds"] == nil)
            }
            let touch = try #require(find("touch", in: root))
            #expect(touch.actions.contains(.press))
            #expect(touch.actions.contains(.focus))
            #expect(!touch.actions.contains(.scrollIntoView))
        }
        #expect(rt.accessibilityAction("touch", .press))
        #expect(rt.state == 1)
        #expect(rt.elements().first { $0.key == "left" }?.target.first == 30)
    }

    @Test func selectedOverridesGroupStateWithoutChangingItsModel() throws {
        let rt = Runtime(state: false, viewport: viewport) { on, _ in
            col().focusGroup().children([
                el().key("tab").role(.tab).focusSelected(true).a11ySelected(on),
                el().key("btn").role(.button).selected("draft").a11ySelected(!on),
                el().key("row").role(.row).a11ySelected(true),
                el().key("tree").role(.treeItem).checked(false).a11ySelected(true),
                el().key("check").role(.option).checked(false).a11ySelected(true),
                el().key("heading").role(.heading).a11ySelected(true)
            ])
        }
        rt.frame(at: 0)
        let root = rt.accessibilitySnapshot()
        #expect(find("tab", in: root)?.selectedState == false)
        #expect(find("btn", in: root)?.selectedState == true)
        #expect(find("btn", in: root)?.value == "draft")
        #expect(find("row", in: root)?.selectedState == true)
        #expect(find("tree", in: root)?.selectedState == true)
        #expect(find("tree", in: root)?.toggled == .falseState)
        #expect(find("check", in: root)?.selectedState == false)
        #expect(find("heading", in: root)?.selectedState == nil)
        #expect(rt.flatNodes.first { $0.key == "tab" }?.el.isFocusSelected == true)
        let state = AccessibilityTreeState()
        _ = state.diff(root: root, windowTitle: "Window")
        rt.update(at: 0.1) { on, _ in on = true }
        rt.frame(at: 0.1)
        let delta = try #require(state.diff(root: rt.accessibilitySnapshot(), windowTitle: "Window"))
        #expect(delta.updatedNodes.contains { $0.id == "tab" && $0.selectedState == true })
        #expect(delta.updatedNodes.contains { $0.id == "btn" && $0.selectedState == false })
    }

    @Test func firstReachableFocusWinsAndModalIsPassive() throws {
        let rt = Runtime(state: 0, viewport: viewport) { phase, _ in
            let first: El<Int> = el().key("first").role(.button).size(30, 20)
            let second: El<Int> = el().key("second").role(.button).size(30, 20)
            var root: El<Int> = col().key("window").children([
                el().key("native").role(.button).focusable().size(30, 20),
                el().key("inert").inert().a11yFocused(),
                el().key("hidden").a11yHidden().a11yFocused(),
                el().key("empty").hidden(true).a11yFocused(),
                col().key("dialog").a11yModal().a11yOmitBounds().children([
                    phase == 0 ? first.a11yFocused() : first.a11yOmitBounds(),
                    phase < 2 ? second.a11yFocused() : second
                ])
            ])
            if phase == 3 {
                root = root.child(col().key("trap").role(.dialog).modalTrap()
                    .child(el().key("actual").role(.button).focusable().a11yFocused()))
            }
            return root
        }
        rt.frame(at: 0)
        #expect(rt.accessibilityAction("native", .focus))
        rt.frame(at: 0.1)
        let root = rt.nativeAccessibilitySnapshot()
        #expect(focus(root) == ["first"])
        #expect(rt.focusedKey == "native")
        #expect(find("dialog", in: root)?.isModal == true)
        #expect(find("dialog", in: root)?.bounds == nil)
        #expect(find("first", in: root)?.bounds != nil)
        #expect(find("empty", in: root) == nil)
        let diff = AccessibilityTreeState()
        _ = diff.diff(root: root, windowTitle: "Window")
        #expect(diff.diff(root: rt.nativeAccessibilitySnapshot(), windowTitle: "Window") == nil)
        for phase in 1...3 {
            rt.update(at: Double(phase)) { state, _ in state = phase }
            rt.frame(at: Double(phase))
            let next = rt.nativeAccessibilitySnapshot()
            let delta = try #require(diff.diff(root: next, windowTitle: "Window"))
            #expect(!delta.isFullTree)
            #expect(focus(next) == [[String](), ["second"], ["native"], ["actual"]][phase])
            if phase == 1 {
                #expect(delta.changes.moved)
                #expect(find("first", in: next)?.bounds == nil)
                #expect(rt.focusedKey == "native")
            }
            if phase == 3 { #expect(find("first", in: next) == nil) }
        }
    }

    @Test func explicitDelegationReplacesEvenLocalActionsAndExpires() throws {
        struct State {
            var requests: [String] = []
            var pressed = 0
            var pinned = 0
            var phase = 0
        }
        let rt = Runtime(state: State(), viewport: viewport) { state, _ in
            let actions: [AccessibilityAction] = state.phase == 1 ? [.focus] : [.focus, .expand, .click, .increment, .click]
            let control: El<State> = el().key("proxy").role(.button).focusable().size(100, 24)
                .onClick { $0.pressed += 1 }.a11yActions(actions)
                .a11yAction("pin", label: "Pin") { s, _ in s.pinned += 1 }
            let delegate: El<State> = col().key("delegate").disabled(state.phase == 2)
                .onA11yAction { s, key, action, _ in
                    s.requests.append(key + "-" + action.rawValue)
                    return true
                }
                .children([
                    control,
                    el().key("silent").role(.button).focusable().onClick { $0.pressed += 1 }.a11yActions([]),
                    el().key("ghost").role(.tab).a11yHidden().a11yActions([.click]),
                    el().key("virtual").role(.link).a11yActions([.click, .focus])
                ])
            return col().children([delegate, el().key("orphan").role(.button).a11yActions([.click, .focus])])
        }
        rt.frame(at: 0)
        let tree = rt.accessibilitySnapshot()
        let proxy = try #require(find("proxy", in: tree))
        #expect(proxy.actions == [.press, .focus])
        #expect(proxy.customActions.map(\.description) == ["Pin"])
        #expect(find("virtual", in: tree)?.isFocusable == false)
        for id in ["orphan", "silent", "ghost"] {
            #expect(find(id, in: tree)?.actions.isEmpty != false)
            #expect(!rt.accessibilityAction(id, .press))
            #expect(!rt.accessibilityAction(id, .focus))
        }
        for action in [AccessibilityAction.expand, .increment, .scrollIntoView, .showContextMenu, .setValue] {
            #expect(!rt.accessibilityAction("proxy", action))
        }
        #expect(!rt.accessibilityAction("proxy", .setValue, value: .text("no")))
        #expect(rt.accessibilityAction("proxy", .focus))
        #expect(rt.accessibilityAction("proxy", .click))
        #expect(rt.accessibilityAction("virtual", .focus))
        #expect(rt.accessibilityCustomAction("proxy", name: "pin"))
        #expect(rt.state.requests == ["proxy-focus", "proxy-press", "virtual-focus"])
        #expect(rt.state.pinned == 1)
        #expect(rt.state.pressed == 0)
        #expect(rt.focusedKey == nil)
        rt.update(at: 0.1) { s, _ in s.phase = 1 }
        rt.frame(at: 0.1)
        #expect(find("proxy", in: rt.accessibilitySnapshot())?.actions == [.focus])
        #expect(!rt.accessibilityAction("proxy", .click))
        #expect(rt.accessibilityAction("proxy", .focus))
        rt.update(at: 0.2) { s, _ in s.phase = 2 }
        rt.frame(at: 0.2)
        #expect(find("proxy", in: rt.accessibilitySnapshot())?.actions == [])
        #expect(!rt.accessibilityAction("proxy", .focus))
        #expect(!rt.accessibilityCustomAction("proxy", name: "pin"))

        let link = AccessibilityLink()
        link.activate()
        _ = link.service(rootNode: tree, windowTitle: "Window")
        link.enqueueAction(nodeID: "proxy", action: .click)
        link.deactivate()
        link.activate()
        var dispatched = 0
        _ = link.service(rootNode: tree, windowTitle: "Window") { _, _, _ in
            dispatched += 1
            return true
        }
        #expect(dispatched == 0)
    }
}

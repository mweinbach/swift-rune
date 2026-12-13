import Rune
import RuneKit
import Testing

@Suite("Dock rendering and typed drag integration", .serialized)
@MainActor
struct DockTests {
    private typealias Layout = DockLayout<Int>
    private typealias Target = DockDropTarget<Int>

    private struct Model {
        var layout = Layout.single(1)
        var hovers: [Target?] = []
        var drops: [Target] = []
        var resets: [DockPath] = []
        var changes: [DockPath] = []
        var allow = true
    }

    private static func layout() -> Layout {
        var layout = Layout.single(1)
        layout.dockAtLeaf(2, target: 1, edge: .right)
        return layout
    }

    private func mount() -> Runtime<Model> {
        let k = Kit.neutral(dark: true)
        let rt = Runtime(state: Model(layout: Self.layout()), viewport: Vec2(401, 200)) { model, _ in
            Dock<Model, Int>(model.layout) { id in
                el().key("p\(id)").dragPayload(id)
            }
            .key("d")
            .tabStop().dividerWidth(1).handleSize(8).step(0.05, 0.1)
            .onRatioChange { state, path, next in
                state.changes.append(path)
                state.layout.setRatio(path, next)
            }
            .onDividerDoublePress { state, path in
                state.resets.append(path)
                state.layout.resetRatio(path)
            }
            .onHover { state, target, _ in state.hovers.append(target) }
            .onPaneDrop { state, id, target, _ in
                state.drops.append(target)
                state.layout.applyDrop(id, target: target, incomingRatio: 0.5)
            }.build(k)
        }
        _ = rt.frame(at: 0)
        rt.settleAll()
        _ = rt.frame(at: 0.01)
        return rt
    }

    @Test func axisAndPreviewGeometry() throws {
        #expect(SplitAxis(DockAxis.horizontal) == .horizontal)
        #expect(SplitAxis(DockAxis.vertical) == .vertical)
        #expect(DockAxis(SplitAxis.horizontal) == .horizontal)
        #expect(DockAxis(SplitAxis.vertical) == .vertical)
        let kit = Kit.neutral(dark: false)
        for edge: DockEdge in [.left, .right, .top, .bottom, .center] {
            let rt = Runtime(state: edge, viewport: Vec2(400, 200)) { edge, _ in
                el().key("host").size(400, 200)
                    .child(DockDropPreview(edge).key("pv").fraction(0.25).inset(4).build(kit))
            }
            _ = rt.frame(at: 0)
            let bounds = try #require(rt.presented("pv")?.rect)
            let fill = try #require(rt.presented("pv-fill")?.rect)
            let ideal = previewRect([0, 0, 400, 200], edge: edge, fraction: 0.25)
            for lane in 0..<4 {
                #expect(abs(bounds[lane] - ideal[lane]) < 0.5)
                #expect(abs(fill[lane] - ideal[lane] - (lane < 2 ? 4 : -8)) < 0.5)
            }
        }
    }

    @Test func renderMaximizeRestoreAndDispose() throws {
        let rt = mount()
        #expect(try #require(rt.presented("p1")?.rect)[2] == 200)
        #expect(try #require(rt.presented("p2")?.rect)[0] == 201)
        #expect(rt.presented("d-split-root-handle") != nil)
        #expect(rt.presented("d-leaf-0") != nil)
        rt.update(at: 0.02) { state, tx in state.layout.maximize(2); tx.instant() }
        _ = rt.frame(at: 0.03)
        #expect(try #require(rt.presented("p2")?.rect)[2] == 401)
        #expect(rt.element(byKey: "p1") == nil)
        #expect(rt.element(byKey: "d-split-root") == nil)
        #expect(rt.presented("d-leaf-1") != nil)
        rt.update(at: 0.04) { state, tx in
            state.layout.restore()
            state.layout.dockAtLeaf(3, target: 2, edge: .bottom)
            tx.instant()
        }
        _ = rt.frame(at: 0.05)
        #expect(rt.presented("d-leaf-1-0") != nil && rt.presented("d-leaf-1-1") != nil)
        #expect(rt.accessibilityAction("d-split-1-handle", .increment, at: 0.06))
        _ = rt.frame(at: 0.07)
        #expect(rt.state.changes == [[.second]])
        #expect(rt.state.layout.splitRatio([.second]) == 0.55)
        rt.update(at: 0.08) { state, tx in state.layout.clear(); tx.instant() }
        _ = rt.frame(at: 0.09)
        #expect(rt.presented("d-empty") != nil)
        #expect(rt.element(byKey: "p2") == nil)
    }

    @Test func dragAndResetDivider() throws {
        let rt = mount()
        let start = try #require(rt.find("d-split-root-handle"))
        let end = Vec2(start.x - 60, start.y)
        rt.pointerDown(at: start, at: 0.02)
        rt.pointerMove(to: end, at: 0.03)
        _ = rt.frame(at: 0.04)
        rt.pointerUp(at: end, at: 0.05)
        _ = rt.frame(at: 0.06)
        #expect(rt.state.changes == [.root])
        let ratio = try #require(rt.state.layout.splitRatio(.root))
        #expect(abs(ratio - 0.35) < 0.001)
        let handle = try #require(rt.find("d-split-root-handle"))
        for t in [1.0, 1.1] {
            rt.pointerDown(at: handle, at: t)
            rt.pointerUp(at: handle, at: t + 0.02)
            _ = rt.frame(at: t + 0.03)
        }
        #expect(rt.state.resets == [.root])
        #expect(rt.state.layout.splitRatio(.root) == 0.5)
    }

    @Test func hoverRepeatsStayLiveAndSelfDropIsSuppressed() {
        let rt = mount()
        rt.pointerDown(at: Vec2(50, 50), at: 0.02)
        rt.pointerMove(to: Vec2(90, 50), at: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.isAppDragging())
        #expect(rt.state.hovers.isEmpty)
        #expect(rt.presented("d-preview") == nil)
        rt.pointerMove(to: Vec2(300, 180), at: 0.05)
        _ = rt.frame(at: 0.06)
        let target = Target.leaf(pane: 2, edge: .bottom)
        #expect(rt.state.hovers == [target])
        #expect(rt.presented("d-preview") != nil)
        let builds = rt.viewCallCount
        rt.pointerMove(to: Vec2(305, 185), at: 0.07)
        _ = rt.frame(at: 0.08)
        #expect(rt.state.hovers == [target])
        #expect(rt.viewCallCount == builds)
        rt.pointerUp(at: Vec2(305, 185), at: 0.09)
        _ = rt.frame(at: 0.10)
        #expect(rt.state.drops == [target])
        #expect(rt.state.hovers == [target, nil])
        #expect(rt.state.layout.panes == [2, 1])
        #expect(rt.element(byKey: "d-preview") == nil)
        rt.settleAll()
        _ = rt.frame(at: 0.12)
        rt.pointerDown(at: Vec2(50, 50), at: 0.14)
        rt.pointerMove(to: Vec2(140, 60), at: 0.16)
        _ = rt.frame(at: 0.18)
        #expect(rt.isAppDragging())
        rt.pointerUp(at: Vec2(140, 60), at: 0.20)
        _ = rt.frame(at: 0.22)
        #expect(rt.state.drops == [target])
    }

    @Test func typedSourceAndPredicateBothGateOuterDrops() {
        let kit = Kit.neutral(dark: false)
        let rt = Runtime(state: Model(layout: Self.layout()), viewport: Vec2(400, 240)) { s, _ in
            let dock = Dock<Model, Int>(s.layout) { id in el().key("page-\(id)") }
                .paneKey { "wrap-\($0)" }.outerEdgeBand(16)
                .outerEdgeFraction(0.25).acceptsPayload { state, _ in state.allow }
                .onPaneDrop { state, pane, target, _ in
                    state.drops.append(target)
                    state.layout.applyDrop(pane, target: target, incomingRatio: 0.25)
                }
            return col().size(400, 240)
                .child(row().size(400, 40)
                    .child(el().size(80, 40).dragPayload("wrong type"))
                    .child(el().size(80, 40).dragPayload(9)))
                .child(dock.build(kit).size(400, 200))
        }
        _ = rt.frame(at: 0)
        func attempt(_ x: Float, at t: Double) {
            rt.pointerDown(at: Vec2(x, 20), at: t)
            rt.pointerMove(to: Vec2(300, 235), at: t + 0.01)
            _ = rt.frame(at: t + 0.02)
            rt.pointerUp(at: Vec2(300, 235), at: t + 0.03)
            _ = rt.frame(at: t + 0.04)
        }
        attempt(30, at: 0.1)
        #expect(rt.state.drops.isEmpty)
        rt.update(at: 0.15) { s, _ in s.allow = false }
        _ = rt.frame(at: 0.16)
        attempt(120, at: 0.2)
        #expect(rt.state.drops.isEmpty)
        rt.update(at: 0.25) { s, _ in s.allow = true }
        _ = rt.frame(at: 0.26)
        attempt(120, at: 0.3)
        #expect(rt.state.drops == [.outer(.bottom)])
        #expect(rt.state.layout.panes == [1, 2, 9])
        #expect(rt.state.layout.splitRatio(.root) == 0.75)
        #expect(rt.element(byKey: "wrap-9") != nil)
    }

    @Test func hoverInSharedWindowStaysLocalAndDropMovesTheLastPane() throws {
        struct Workspace {
            var main = Layout.single(7)
            var secondary = Layout()
        }
        let kit = Kit.neutral(dark: true)
        func view(_ state: Workspace, _ cx: inout Cx<Workspace>) -> El<Workspace> {
            let other = cx.windowKey == "b"
            return Dock<Workspace, Int>(other ? state.secondary : state.main) { pane in
                el().key("page-\(pane)").dragPayload(pane)
            }.key(other ? "b" : "main")
                .onPaneDrop { state, id, target, _ in
                    if other {
                        state.main.remove(id)
                        state.secondary.applyDrop(id, target: target, incomingRatio: 0.5)
                    } else {
                        state.secondary.remove(id)
                        state.main.applyDrop(id, target: target, incomingRatio: 0.5)
                    }
                }.build(kit)
        }
        var app = App(title: "Workspace", size: Vec2(300, 200), state: Workspace(), view: view)
        app.sharedWindow(SharedWindowSpec("b", title: "Second", size: Vec2(300, 200), view: view))
        let rt = app.headlessRuntime()
        _ = rt.frame(at: 0)
        _ = rt.withWindow("b") { _ = $0.frame(at: 0) }
        rt.pointerDown(at: Vec2(40, 30), at: 0.01)
        rt.pointerMove(to: Vec2(100, 50), at: 0.02)
        _ = rt.frame(at: 0.03)
        #expect(rt.isAppDragging())
        let calls = rt.viewCallCount
        let hovered = rt.withWindow("b") { peer in
            peer.pointerMove(to: Vec2(150, 100), at: 0.04)
            _ = peer.frame(at: 0.05)
            return peer.presented("b-preview") != nil
        }
        #expect(hovered == true)
        _ = rt.frame(at: 0.05)
        #expect(rt.viewCallCount == calls)
        let dropped = rt.withWindow("b") { peer in
            peer.pointerUp(at: Vec2(150, 100), at: 0.06)
            _ = peer.frame(at: 0.07)
            return peer.presented("page-7") != nil && peer.element(byKey: "b-preview") == nil
        }
        #expect(dropped == true)
        _ = rt.frame(at: 0.07)
        #expect(rt.state.main.isEmpty && rt.state.secondary.panes == [7])
        #expect(rt.viewCallCount > calls)
        #expect(rt.element(byKey: "page-7") == nil)
    }
}

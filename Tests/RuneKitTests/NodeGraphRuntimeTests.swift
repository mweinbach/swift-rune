#if !RuneKitCoreOnly || RuneKitNodeGraph
import Foundation
import Rune
@testable import RuneKit
import Testing

@MainActor
@Suite("Node graph editing")
struct NodeGraphRuntimeTests {
    private struct App {
        var graph = NodeGraphState()
        var changes: [NodeGraphChange] = []
        var custom = false
        var readOnly = false
        var allow = true
        var notify = true

        init() {
            func node(_ id: GraphNodeId, _ title: String, _ x: Float) -> GraphNode {
                GraphNode(id, title, Vec2(x, -40)).size(160, 80)
                    .port(.input("in", "In").dataType("f32"))
                    .port(.output("out", "Out").dataType("f32"))
            }
            graph.addNode(node("src", "Source", -180).subtitle("Generator"))
            graph.addNode(node("dst", "Target", 80))
        }
    }

    private final class Driver {
        let rt: Runtime<App>
        var time: Double = 0

        init(_ app: App = App()) {
            rt = Runtime(state: app, viewport: Vec2(800, 600), pixelScale: 1, systemDark: true) { app, _ in
                var builder = NodeGraph(\App.graph).key("wf").label("Pipeline graph")
                    .grid(.lines(spacing: 32)).readOnly(app.readOnly)
                    .connectionValidator { state, _ in state.allow }
                if app.notify {
                    builder = builder.onChange { state, event, _ in state.changes.append(event) }
                }
                if app.custom {
                    builder = builder.nodeView { node, context, k in
                        el().bg(context.selected ? k.c.layer03 : k.c.layer01).rounded(k.radius.sm)
                            .child(text(node.title).key("custom-\(node.id)").font(k.ty.small).color(k.c.textBase))
                    }
                }
                let graph = builder.build(app.graph, viewport: Vec2(800, 600), .neutral(dark: true))
                return col().size(800, 600).child(graph)
            }
            rt.frame(at: 0)
        }

        func step() {
            time += 1.0 / 60
            rt.frame(at: time)
        }

        func point(_ endpoint: PortEndpoint) throws -> Vec2 {
            let p = try #require(rt.state.graph.portWorldPosition(endpoint))
            return rt.state.graph.worldToScreen(p)
        }

        func drag(_ from: Vec2, _ to: Vec2, mods: Mods = .none) {
            rt.pointerDown(at: from, mods: mods, at: time)
            step()
            rt.pointerMove(to: to, mods: mods, at: time)
            step()
            rt.pointerUp(at: to, mods: mods, at: time)
            step()
        }

        func key(_ key: Key, mods: Mods = .none) {
            _ = rt.keyDown(.init(key: key, mods: mods), at: time)
            step()
        }

        func focus(_ key: String) {
            #expect(rt.accessibilityAction(key, .focus, at: time))
            step()
        }

        var focused: String? { rt.elements().first { $0.focused && !$0.exiting }?.key }

        func tree(_ key: String) throws -> [String: Any] {
            let data = Data(rt.accessibilityJSON(pretty: false).utf8)
            let raw = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            func find(_ node: [String: Any]) -> [String: Any]? {
                if node["key"] as? String == key { return node }
                for child in node["children"] as? [[String: Any]] ?? [] {
                    if let match = find(child) { return match }
                }
                return nil
            }
            return try #require(find(raw), "missing \(key)")
        }
    }

    @Test func dragWireNudgeZoomCustomNodeAndDelete() throws {
        let d = Driver()
        let rt = d.rt
        let root = try d.tree("wf")
        #expect(root["role"] as? String == "group")
        #expect(root["name"] as? String == "Pipeline graph")
        let src = try d.tree(nodeElKey("wf", "src"))
        #expect(src["name"] as? String == "Source")
        let port = try d.tree(portElKey("wf", "src", "out"))
        #expect(port["role"] as? String == "button")
        let center = rt.state.graph.worldToScreen(Vec2(-100, 0))
        d.drag(center, Vec2(center.x + 40, center.y + 20))
        #expect(rt.state.graph.node("src")?.position == Vec2(-140, -20))
        #expect(rt.state.graph.isNodeSelected("src"))
        #expect(d.focused == nodeElKey("wf", "src"))
        d.key(.arrowRight)
        #expect(rt.state.graph.node("src")?.position == Vec2(-140 + NodeGraphDefaults.nudgeStep, -20))
        let from = try d.point(.init("src", "out"))
        let to = try d.point(.init("dst", "in"))
        d.drag(from, to)
        #expect(rt.state.graph.edges.count == 1)
        #expect(!rt.state.graph.edgesShape.get().isEmpty)
        rt.wheel(WheelEvent(dy: 20, mods: Mods(ctrl: true)), at: Vec2(400, 300), now: d.time)
        d.step()
        #expect(rt.state.graph.scale > 1)
        rt.update { app, _ in app.custom = true }
        d.step()
        #expect(rt.elements().contains { $0.key == "custom-src" })
        rt.update { app, _ in app.graph.selectNode("src") }
        d.key(.delete)
        #expect(rt.state.graph.nodes.count == 1)
        #expect(rt.state.graph.edges.isEmpty)
        #expect(d.focused == "wf")
        #expect(rt.state.changes.contains { if case .connect = $0 { return true }; return false })
    }

    @Test func keyboardPortsValidateAndCancel() {
        var app = App()
        app.allow = false
        let d = Driver(app)
        let rt = d.rt
        d.focus(portElKey("wf", "src", "out"))
        d.key(.enter)
        #expect(rt.state.graph.phase.connectingFrom == .init("src", "out"))
        d.focus(portElKey("wf", "dst", "in"))
        d.key(.text(" "))
        #expect(rt.state.graph.edges.isEmpty)
        #expect(rt.state.graph.phase.connectingFrom != nil)
        rt.update { state, _ in state.allow = true }
        d.step()
        d.key(.enter)
        #expect(rt.state.graph.edges.count == 1)
        #expect(rt.state.graph.phase == .idle)
        d.key(.enter)
        #expect(rt.state.graph.phase.connectingFrom == .init("dst", "in"))
        d.key(.escape)
        #expect(rt.state.graph.phase == .idle)
        d.key(.text("["))
        #expect(d.focused == nodeElKey("wf", "src"))
        d.key(.text("]"))
        #expect(d.focused == nodeElKey("wf", "dst"))
        d.key(.command("a"), mods: .init(cmd: true))
        #expect(rt.state.graph.selectedNodes.count == 2)
        #expect(rt.state.graph.selectedEdges.count == 1)
        d.key(.escape)
        #expect(rt.state.graph.selectedNodes.isEmpty && rt.state.graph.selectedEdges.isEmpty)
    }

    @Test func liveDragReusesViewAndCancelsWithoutStoredMovement() {
        var app = App()
        app.notify = false
        let d = Driver(app)
        let rt = d.rt
        let start = rt.state.graph.worldToScreen(Vec2(-100, 0))
        rt.pointerDown(at: start, at: d.time)
        d.step()
        rt.pointerMove(to: Vec2(start.x + 20, start.y + 10), at: d.time)
        d.step()
        let live = rt.liveOnlyEvents
        rt.pointerMove(to: Vec2(start.x + 70, start.y + 40), at: d.time)
        d.step()
        #expect(rt.liveOnlyEvents > live)
        #expect(rt.state.graph.effectiveWorldPosition("src") == Vec2(-110, 0))
        #expect(rt.state.graph.worldPosition("src") == Vec2(-180, -40))
        d.key(.escape)
        #expect(rt.state.graph.phase == .idle)
        #expect(rt.state.graph.effectiveWorldPosition("src") == Vec2(-180, -40))
        rt.pointerUp(at: start, at: d.time)
        d.step()
    }

    @Test func readOnlyAllowsSelectionAndPanButNoEdits() throws {
        var app = App()
        app.readOnly = true
        let d = Driver(app)
        let rt = d.rt
        let p = rt.state.graph.worldToScreen(Vec2(-100, 0))
        d.drag(p, Vec2(p.x + 60, p.y + 20))
        #expect(rt.state.graph.isNodeSelected("src"))
        d.key(.delete)
        d.key(.arrowRight)
        #expect(rt.state.graph.node("src")?.position == Vec2(-180, -40))
        d.drag(try d.point(.init("src", "out")), try d.point(.init("dst", "in")))
        #expect(rt.state.graph.edges.isEmpty)
        d.drag(Vec2(25, 25), Vec2(75, 70))
        #expect(rt.state.graph.camera.resolved().pan == Vec2(50, 45))
        d.drag(Vec2(100, 100), Vec2(760, 520), mods: .init(shift: true))
        #expect(rt.state.graph.selectedNodes == ["src", "dst"])
    }

    @Test func scaledDragUsesWorldUnitsAndValidationRepeatsAtDrop() throws {
        let d = Driver()
        let rt = d.rt
        rt.update { state, tx in
            state.graph.camera.zoomAt(1.5, at: Vec2(400, 300), tx: &tx)
            state.graph.syncLiveShapes()
        }
        d.step()
        let start = rt.state.graph.worldToScreen(Vec2(-100, 0))
        d.drag(start, Vec2(start.x + 60, start.y + 30))
        #expect(rt.state.graph.node("src")?.position == Vec2(-140, -20))
        let out = try d.point(.init("src", "out"))
        let input = try d.point(.init("dst", "in"))
        rt.pointerDown(at: out, at: d.time)
        d.step()
        rt.pointerMove(to: input, at: d.time)
        d.step()
        guard case .connecting(_, _, let target, let valid) = rt.state.graph.phase else {
            Issue.record("The scaled port did not begin wiring")
            return
        }
        #expect(target == .init("dst", "in") && valid)
        rt.update { state, _ in state.allow = false }
        d.step()
        rt.pointerUp(at: input, at: d.time)
        d.step()
        #expect(rt.state.graph.edges.isEmpty)
        #expect(rt.state.graph.phase == .idle)
        rt.update { state, _ in state.allow = true }
        d.step()
        d.drag(input, out)
        #expect(rt.state.graph.edges.first?.from == .init("src", "out"))
        #expect(rt.state.graph.edges.first?.to == .init("dst", "in"))
    }

    @Test func selectionCanKeepACulledNodeMountedAndLabelsRespectZoom() throws {
        var app = App()
        app.graph.addNode(GraphNode("far", "Far", Vec2(3000, 2000)))
        let wire = try app.graph.connect(.init("src", "out"), .init("dst", "in")).get()
        app.graph.addEdge(wire.label("Result"))
        let d = Driver(app)
        let rt = d.rt
        func mounted(_ key: String) -> Bool {
            rt.elements().contains { $0.key == key && !$0.exiting }
        }
        #expect(!mounted(nodeElKey("wf", "far")))
        #expect(mounted("wf:edge-label:e-1"))
        rt.update { state, tx in
            state.graph.selectNode("far")
            state.graph.camera.zoomAt(0.4, at: Vec2(400, 300), tx: &tx)
        }
        d.step()
        #expect(mounted(nodeElKey("wf", "far")))
        #expect(!mounted("wf:edge-label:e-1"))
        rt.update { state, tx in state.graph.fitSelection(tx: &tx) }
        d.step()
        let rect = try #require(rt.elements().first { $0.key == nodeElKey("wf", "far") && !$0.exiting }?.rect)
        #expect(abs(rect[0] + rect[2] * 0.5 - 400) < 0.5)
        #expect(abs(rect[1] + rect[3] * 0.5 - 300) < 0.5)
    }
}
#endif

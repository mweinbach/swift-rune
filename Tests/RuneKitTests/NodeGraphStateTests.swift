#if !RuneKitCoreOnly || RuneKitNodeGraph
@testable import Rune
@testable import RuneKit
import Testing

@Suite("Node graph model and live layers")
struct NodeGraphStateTests {
    private func sample(_ id: GraphNodeId, _ at: Vec2) -> GraphNode {
        GraphNode(id, id.rawValue, at).size(160, 80)
            .port(.input("in", "In").dataType("f32"))
            .port(.output("out", "Out").dataType("f32"))
    }

    @Test func upsertAndPromoteChildrenOnRemove() throws {
        var g = NodeGraphState()
        g.addNode(GraphNode("group", "Group", Vec2(100, 50)).size(300, 200))
        g.addNode(sample("child", Vec2(25, 40)).parent("group"))
        g.addNode(sample("sink", Vec2(420, 90)))
        #expect(g.worldPosition("child") == Vec2(125, 90))
        var renamed = sample("sink", Vec2(440, 90))
        renamed.title = "Sink Renamed"
        g.addNode(renamed)
        #expect(g.nodes.count == 3)
        #expect(g.node("sink")?.title == "Sink Renamed")
        let edge = try g.connect(.init("child", "out"), .init("sink", "in")).get()
        #expect(g.edges.count == 1)
        let group = g.removeNode("group")
        #expect(group?.removedEdges == [])
        let child = try #require(g.node("child"))
        #expect(child.parent == nil)
        #expect(child.position == Vec2(125, 90))
        let removed = g.removeNode("child")
        #expect(removed?.removedEdges == [edge.id])
        #expect(g.edges.isEmpty)
        #expect(g.node("sink")?.position == renamed.position)
        let updated = g.updateNode("sink") { node in node.title = "Output" }
        #expect(updated && g.node("sink")?.title == "Output")
    }

    @Test func malformedParentCyclesTerminate() throws {
        var g = NodeGraphState()
        g.addNode(GraphNode("a", "A", Vec2(10, 20)).parent("b"))
        g.addNode(GraphNode("b", "B", Vec2(30, 40)).parent("a"))
        let pos = try #require(g.worldPosition("a"))
        #expect(pos.x.isFinite && pos.y.isFinite)
        g.selectAll()
        #expect(g.dragOrigins(for: "b").isEmpty)
        g.removeNode("a")
        #expect(g.worldPosition("b") != nil)
    }

    @Test func viewportRoundTripFitAndOverscan() throws {
        var g = NodeGraphState()
        g.addNode(sample("a", Vec2(-200, -100)))
        g.addNode(sample("b", Vec2(600, 300)))
        let viewport = Vec2(800, 600)
        g.measureViewport(viewport, padding: 20)
        var tx = Tx()
        let initial = g.viewportSnapshot
        let moved = g.camera.panBy(Vec2(2400, -1800), tx: &tx)
        #expect(moved)
        let at = Vec2(310, 220)
        let before = g.screenToWorld(at)
        g.camera.zoomAt(2.25, at: at, tx: &tx)
        let after = g.screenToWorld(at)
        #expect(abs(before.x - after.x) < 0.01 && abs(before.y - after.y) < 0.01)
        let back = g.worldToScreen(after)
        #expect(abs(back.x - at.x) < 0.01 && abs(back.y - at.y) < 0.01)
        g.fitGraph(tx: &tx)
        let bounds = try #require(g.graphBounds())
        #expect(bounds == [-200, -100, 960, 480])
        let center = g.worldToScreen(Vec2(bounds[0] + bounds[2] / 2, bounds[1] + bounds[3] / 2))
        #expect(abs(center.x - 400) < 0.01 && abs(center.y - 300) < 0.01)
        g.restoreViewport(initial, tx: &tx)
        #expect(g.viewportSnapshot == initial)
        g.removeNodes(["a", "b"])
        g.addNode(sample("near", Vec2(-50, -20)))
        g.addNode(sample("edge", Vec2(430, 0)))
        g.addNode(sample("far", Vec2(2000, 2000)))
        #expect(g.visibleNodeIds(viewport, overscan: 0) == ["near"])
        #expect(g.visibleNodeIds(viewport, overscan: 80) == ["near", "edge"])
    }

    @Test func dragGridCommitCancelAndNestedDeduplication() throws {
        var g = NodeGraphState().withSnapGrid(16)
        g.addNode(GraphNode("parent", "Parent", Vec2(16, 32)).size(240, 160))
        g.addNode(sample("child", Vec2(10, 20)).parent("parent"))
        g.addNode(sample("peer", Vec2(320, 32)))
        g.selectAll()
        let origins = g.dragOrigins(for: "parent")
        #expect(origins.map(\.id) == ["parent", "peer"])
        var tx = Tx()
        func step(_ event: NodeGraphEvent, live: Bool = true) -> [NodeGraphChange] {
            g.stepInteraction(event, tx: &tx, allowLiveOnlyMove: live)
        }
        let down = NodeGraphEvent.nodeDown(anchor: "parent", origins: origins)
        #expect(step(down).isEmpty)
        #expect(step(.nodeMove(travelPx: Vec2(1, 1), worldDelta: .zero)).isEmpty)
        let delta = g.computeDragDelta(origins, Vec2(14, 30))
        #expect(delta == Vec2(16, 32))
        let begin = step(.nodeMove(travelPx: Vec2(14, 30), worldDelta: delta))
        guard case .moveNodes(.begin, _) = begin.first else { Issue.record("missing begin"); return }
        #expect(g.effectiveWorldPosition("child") == Vec2(42, 84))
        let cancel = step(.nodeCancel)
        guard case .moveNodes(.cancel, _) = cancel.first else { Issue.record("missing cancel"); return }
        #expect(g.node("parent")?.position == Vec2(16, 32))
        #expect(g.phase == .idle)
        _ = step(down)
        _ = step(.nodeMove(travelPx: Vec2(16, 0), worldDelta: Vec2(16, 0)))
        tx = Tx()
        let updated = step(.nodeMove(travelPx: Vec2(32, 16), worldDelta: Vec2(32, 16)))
        guard case .moveNodes(.update, _) = updated.first else { Issue.record("missing update"); return }
        #expect(tx.liveOnlyRequested)
        let commit = step(.nodeUp)
        #expect(commit == [.moveNodes(phase: .commit, moves: [
            NodeMove(id: "parent", from: Vec2(16, 32), to: Vec2(48, 48)),
            NodeMove(id: "peer", from: Vec2(320, 32), to: Vec2(352, 48)),
        ])])
        #expect(g.worldPosition("child") == Vec2(58, 68))
        #expect(g.node("child")?.position == Vec2(10, 20))
        #expect(g.dragLiveOffset.get() == .zero)
    }

    @Test func marqueePickingDeletionAndReplay() throws {
        var g = NodeGraphState()
        g.addNode(sample("a", .zero))
        g.addNode(sample("b", Vec2(300, 0)))
        g.addNode(sample("c", Vec2(600, 0)))
        let ab = try g.connect(.init("b", "in"), .init("a", "out")).get()
        let bc = try g.connect(.init("b", "out"), .init("c", "in")).get()
        #expect(ab.from == PortEndpoint("a", "out"))
        #expect(bc.id == "e-2")
        let p = try #require(g.portWorldPosition(ab.from))
        let q = try #require(g.portWorldPosition(ab.to))
        #expect(g.hitTestEdge(edgeMidpoint(.bezier, p, .right, q, .left)) == ab.id)
        #expect(g.wouldCreateCycle(from: "c", to: "a"))
        let rejection = g.connect(.init("c", "out"), .init("a", "in"))
        #expect(rejection == .failure(.wouldCreateCycle))
        g.setAllowCycles(true)
        let ca = try g.connect(.init("c", "out"), .init("a", "in")).get()
        #expect(g.hasCycle())
        g.removeEdge(ca.id)
        #expect(!g.hasCycle())
        g.selectInRect([-10, -10, 340, 100])
        #expect(g.selectedNodes == ["a", "b"])
        g.selectInRect([590, -10, 50, 50], additive: true)
        #expect(g.selectedNodes.count == 3)
        g.selectNode("b")
        g.selectEdge(ab.id, additive: true)
        let changes = g.deleteSelection()
        #expect(g.nodes.count == 2 && g.edges.isEmpty)
        #expect(changes == [.removeNodes(ids: ["b"], removedEdges: [ab.id, bc.id]),
                            .selectionChanged(nodes: [], edges: [])])
        let replay = GraphEdge("re", from: .init("a", "out"), to: .init("c", "in"))
        g.applyChange(.connect(edge: replay))
        #expect(g.edges == [replay])
        let moves = [NodeMove(id: "a", from: .zero, to: Vec2(80, 40))]
        g.applyChange(.moveNodes(phase: .commit, moves: moves))
        #expect(g.node("a")?.position == Vec2(80, 40))
        g.applyChange(.moveNodes(phase: .cancel, moves: moves))
        #expect(g.node("a")?.position == .zero)
    }

    @Test func liveWireHoverSelectionAndMarqueeRefreshOnlyTheirLayers() throws {
        var g = NodeGraphState()
        g.addNode(sample("a", Vec2(-220, -40)))
        g.addNode(sample("b", Vec2(90, -40)))
        let a = PortEndpoint("a", "out"), b = PortEndpoint("b", "in")
        g.measureViewport(Vec2(800, 600))
        let kit = Kit.neutral(dark: true)
        g.prepareBuild(kit, grid: .lines(spacing: 20), overscan: 60)
        let gridRevision = g.gridShape.rev
        #expect(!g.gridShape.get().isEmpty)
        let p = try #require(g.portWorldPosition(a))
        let q = try #require(g.portWorldPosition(b))
        let invalid = try #require(g.nearestPortTarget(from: a, at: q) { _ in false })
        #expect(invalid.endpoint == b && !invalid.valid)
        var tx = Tx()
        g.stepInteraction(.portDragDown(from: a, world: p), tx: &tx)
        g.stepInteraction(.portDragMove(world: q, target: b, valid: true), tx: &tx)
        #expect(g.overlayShape.get().ops.count == 4)
        let result = g.stepInteraction(.portDragUp, tx: &tx)
        #expect(result.count == 1)
        #expect(g.overlayShape.get().isEmpty)
        #expect(g.edgesShape.get().ops.count == 1)
        let edgeRevision = g.edgesShape.rev
        let mid = edgeMidpoint(.bezier, p, .right, q, .left)
        let hover = g.updateHover(at: g.worldToScreen(mid))
        #expect(hover && g.edgesShape.rev > edgeRevision)
        g.selectEdge("e-1")
        #expect(g.edgesShape.get().ops.count == 2)
        #expect(g.gridShape.rev == gridRevision)
        g.stepInteraction(.bgDown(view: .fit, world: .zero, marquee: true, additive: false), tx: &tx)
        g.stepInteraction(.bgMove(travel: .zero, world: Vec2(42, 76)), tx: &tx)
        #expect(g.overlayShape.get().ops.count == 2)
        g.cancelInteraction(tx: &tx)
        #expect(g.overlayShape.get().isEmpty)
        g.prepareBuild(kit, grid: .dots(spacing: 24), overscan: 60)
        #expect(g.gridShape.get().ops.count > 500)
        g.prepareBuild(kit, grid: .none, overscan: 60)
        #expect(g.gridShape.get().isEmpty)
    }
}
#endif

#if !RuneKitCoreOnly || RuneKitNodeGraph
import Rune
@testable import RuneKit
import Testing

@Suite("Node graph geometry, connections and reducer")
struct NodeGraphGeometryTests {
    @Test func anchorsAccountForTitleAndExplicitOffsets() throws {
        let node = GraphNode("n", "N", .zero).size(200, 100)
            .port(.input("i1", "I1")).port(.input("i2", "I2"))
            .port(.output("top", "Top").side(.top).offset(0.25))
        let a = try #require(portLocalAnchor(node, "i1"))
        let b = try #require(portLocalAnchor(node, "i2"))
        #expect(a.x == 0 && b.x == 0 && a.y < b.y)
        #expect(a.y > 36 && b.y < 90)
        #expect(portLocalAnchor(node, "top") == Vec2(50, 0))
        let changed = node.port(.input("i1", "Renamed").offset(1.25))
        #expect(changed.ports.count == 3)
        #expect(changed.ports[0].label == "Renamed")
        #expect(portLocalAnchor(changed, "i1") == Vec2(0, 100))
        #expect(portLocalAnchor(changed, "i2") == Vec2(0, 63))
        #expect(portLocalAnchor(changed, "absent") == nil)
    }

    @Test func routedEdgesAndHitsAgree() {
        let from = Vec2.zero, to = Vec2(240, 120)
        let (a, b) = cubicBezierControls(from, .right, to, .left)
        #expect(a.x > from.x && b.x < to.x)
        #expect(evalCubic(from, a, b, to, 0) == from)
        #expect(evalCubic(from, a, b, to, 1) == to)
        let mid = edgeMidpoint(.bezier, from, .right, to, .left)
        #expect(distanceToEdge(mid, .bezier, from, .right, to, .left) < 1)
        #expect(distanceToEdge(Vec2(120, -200), .bezier, from, .right, to, .left) > 100)
        let curve = edgePath(.bezier, from, .right, to, .left)
        #expect(!Shape().strokePath(curve, width: 2, cap: .round, color: .white).isEmpty)
        #expect(stepEdgePoints(.zero, .right, Vec2(200, 80), .left).count == 4)
        #expect(stepEdgePoints(Vec2(200, 0), .right, Vec2(0, 80), .left).count == 6)
        #expect(distanceToEdge(Vec2(100, 40), .step, .zero, .right, Vec2(200, 80), .left) < 1)
        for side in [PortSide.left, .right, .top, .bottom] {
            for end in [PortSide.left, .right, .top, .bottom] {
                let pts = stepEdgePoints(from, side, to, end)
                #expect(pts.first == from && pts.last == to)
                for (p, q) in zip(pts, pts.dropFirst()) {
                    #expect(p.x == q.x || p.y == q.y)
                }
                for style in [EdgeStyle.straight, .step, .bezier] {
                    let point = edgeMidpoint(style, from, side, to, end)
                    let r = edgeBounds(style, from, side, to, end, pad: 1)
                    #expect(rectsIntersect([point.x, point.y, 0, 0], r))
                    #expect(distanceToEdge(point, style, from, side, to, end) < 0.01)
                }
            }
        }
        #expect(distanceToSegment(Vec2(3, 4), .zero, .zero) == 5)
        #expect(snapPoint(Vec2(13, -11), spacing: 16) == Vec2(16, -16))
        #expect(snapPoint(Vec2(13, -11), spacing: nil) == Vec2(13, -11))
    }

    @Test func connectionOrientationTypesCapacityAndCycles() {
        let nodes = [
            GraphNode("a", "A", .zero)
                .port(.input("in", "In").dataType("number"))
                .port(.output("out", "Out").dataType("number").maxConnections(2))
                .port(.output("str", "Text").dataType("string")),
            GraphNode("b", "B", Vec2(200, 0))
                .port(.input("in", "In").dataType("number").maxConnections(1))
                .port(.output("out", "Out").dataType("number")),
            GraphNode("c", "C", Vec2(400, 0))
                .port(.input("in", "In").dataType("number"))
                .port(.input("any", "Any"))
                .port(.output("out", "Out").dataType("number")),
        ]
        var edges: [GraphEdge] = []
        func check(_ a: PortEndpoint, _ b: PortEndpoint, _ rules: ConnectionRules = .init())
            -> Result<ConnectionRequest, ConnectionError> {
            validateConnection(nodes: nodes, edges: edges, a, b, rules: rules)
        }
        let a = PortEndpoint("a", "out"), b = PortEndpoint("b", "in")
        let out = PortEndpoint("b", "out"), c = PortEndpoint("c", "in")
        let input = PortEndpoint("a", "in")
        #expect(check(.init("missing", "out"), b) == .failure(.missingNode("missing")))
        #expect(check(.init("a", "missing"), b) == .failure(.missingPort(.init("a", "missing"))))
        #expect(check(a, input) == .failure(.selfLoop))
        #expect(check(a, out) == .failure(.sameDirection(.output)))
        #expect(check(input, b) == .failure(.sameDirection(.input)))
        let string = PortEndpoint("a", "str"), any = PortEndpoint("c", "any")
        #expect(check(string, b) == .failure(.typeMismatch(from: "string", to: "number")))
        #expect(check(string, any) == .success(.init(from: string, to: any)))
        #expect(check(b, a) == .success(.init(from: a, to: b)))
        edges.append(GraphEdge("ab", from: a, to: b))
        #expect(check(a, b) == .failure(.duplicateEdge))
        #expect(check(a, b, .init(allowParallelEdges: true)) == .failure(.portFull(endpoint: b, limit: 1)))
        edges.append(GraphEdge("ac", from: a, to: c))
        #expect(check(a, any) == .failure(.portFull(endpoint: a, limit: 2)))
        edges.append(GraphEdge("bc", from: out, to: c))
        #expect(!hasCycle(nodes, edges))
        let source = PortEndpoint("c", "out")
        #expect(check(source, input) == .failure(.wouldCreateCycle))
        #expect(check(source, input, .init(allowCycles: true)) == .success(.init(from: source, to: input)))
        edges.append(GraphEdge("ca", from: source, to: input))
        #expect(hasCycle(nodes, edges))
        #expect(hasCycle([], edges))
        #expect(!wouldCreateCycle(edges, from: "unrelated", to: "b"))
    }

    @Test func panningMarqueeAndConnectReducer() {
        var phase = NodeGraphPhase.idle
        func step(_ event: NodeGraphEvent) -> [NodeGraphEffect] { stepPhase(&phase, event) }
        let down = NodeGraphEvent.bgDown(view: .fit, world: .zero, marquee: false, additive: false)
        #expect(step(down).isEmpty)
        #expect(step(.bgMove(travel: Vec2(1, 1), world: .zero)).isEmpty)
        #expect(step(.bgMove(travel: Vec2(4, 0), world: .zero)) == [.pan(delta: Vec2(4, 0), liveOnly: false)])
        #expect(step(.bgMove(travel: Vec2(6, 0), world: .zero)) == [.pan(delta: Vec2(2, 0), liveOnly: true)])
        #expect(phase.isPanning)
        #expect(step(.bgCancel) == [.restoreView(.fit)])
        #expect(step(down).isEmpty)
        #expect(step(.bgUp(clicks: 2)) == [.fitGraph])
        #expect(step(.bgDown(view: .fit, world: Vec2(3, 5), marquee: true, additive: true)) == [.syncOverlay])
        #expect(step(.bgMove(travel: .zero, world: Vec2(-2, 20))) == [.syncOverlay])
        #expect(step(.bgUp(clicks: 1)) == [.marqueeCommit(worldRect: [-2, 5, 5, 15], additive: true), .syncOverlay])
        let a = PortEndpoint("a", "out"), b = PortEndpoint("b", "in")
        #expect(step(.portDragDown(from: a, world: .zero)) == [.syncOverlay])
        #expect(step(.portDragMove(world: .zero, target: b, valid: true)) == [.syncOverlay])
        #expect(step(.portDragUp) == [.connect(from: a, to: b), .syncOverlay])
        #expect(step(.startKeyboardConnect(from: a)) == [.syncOverlay])
        #expect(phase.connectingFrom == a)
        #expect(step(.cancelInteraction) == [.syncOverlay])
        #expect(phase == .idle)
    }

    @Test func keyboardActionsHonorNavigationAndCommandModifiers() {
        func key(_ key: Key, _ mods: Mods = .none) -> NodeGraphKeyAction? {
            decodeNodeGraphKey(KeyEvent(key: key, mods: mods))
        }
        #expect(key(.text("+")) == .zoom(.zoomIn))
        #expect(key(.text("0")) == .zoom(.fit))
        #expect(key(.delete) == .deleteSelection)
        #expect(key(.backspace) == .deleteSelection)
        #expect(key(.command("a"), .init(cmd: true)) == .selectAll)
        #expect(key(.text("A"), .init(ctrl: true)) == .selectAll)
        #expect(key(.escape) == .escape)
        #expect(key(.arrowLeft) == .nudge(dx: -1, dy: 0, coarse: false))
        #expect(key(.arrowDown, .init(shift: true)) == .nudge(dx: 0, dy: 1, coarse: true))
        #expect(key(.text("]")) == .cycleNode(forward: true))
        #expect(key(.text("[")) == .cycleNode(forward: false))
        #expect(key(.text("]"), .init(ctrl: true)) == nil)
        #expect(key(.arrowRight, .init(alt: true)) == nil)
    }
}
#endif

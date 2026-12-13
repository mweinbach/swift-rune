import Foundation
import Rune
import RuneKit
import Testing

@Suite("Dock binary layouts, payload targets and saved state")
struct HeadlessDockTests {
    private typealias Layout = DockLayout<String>
    private typealias Target = DockDropTarget<String>
    private let frame: SIMD4<Float> = [10, 20, 400, 200]

    @Test func emptyRootAndBranches() {
        var dock = Layout()
        #expect(dock.root == nil && dock.isEmpty && dock.paneCount == 0)
        #expect(dock.maximize("missing") == false)
        #expect(dock.remove("missing") == false)
        #expect(dock.setRatio(.root, 0.7) == false)
        #expect(dock.findPane("tab") == nil)
        #expect(dock.dockAtRoot("tab", edge: .center) == .inserted)
        #expect(dock.contains("tab"))
        #expect(dock.findPane("tab") == .root)
        #expect(dock.panes == ["tab"] && dock.paneCount == 1)
        #expect(dock.node(at: .root) == .leaf("tab"))
        #expect(dock.node(at: [.second]) == nil)
        #expect(dock.applyDrop("next", target: .empty, incomingRatio: 0.5).isNoop)
        #expect(dock.dockAtRoot("tab", edge: .left).isNoop)
        #expect(dock.dockAtRoot("two", edge: .center) == .replaced(previous: "tab"))
        dock.clear()
        #expect(dock.isEmpty)
        dock.setRoot("a")
        #expect(dock == .single("a"))
        var path = DockPath.root
        #expect(path.isRoot && path.keySuffix == "root")
        path.push(.second)
        #expect(path.with(.first).keySuffix == "1-0")
        #expect(path.depth == 1)
    }

    @Test(arguments: [DockEdge.left, .right, .top, .bottom])
    func splitAtEveryEdge(_ edge: DockEdge) throws {
        var dock = Layout.single("a")
        #expect(dock.dockAtLeaf("b", target: "a", edge: edge, incomingRatio: 0.3) == .inserted)
        #expect(dock.panes == (edge.isFirst ? ["b", "a"] : ["a", "b"]))
        let ratio = try #require(dock.splitRatio([]))
        #expect(abs(ratio - (edge.isFirst ? 0.3 : 0.7)) < 0.001)
        #expect(dock.findPane("b") == [edge.isFirst ? .first : .second])
        let item = try #require(dock.leafRects(frame).first { $0.0 == "b" })
        let preview = previewRect(frame, edge: edge, fraction: 0.3)
        for i in 0..<4 { #expect(abs(item.1[i] - preview[i]) < 0.01) }
        #expect(dock.resetRatio(.root) && dock.splitRatio(.root) == 0.5)
        #expect(dock.setRatio([.first], 0.25) == false)
    }

    @Test func swapReplaceAndRejectedMovesRetainTheLayout() {
        var dock = Layout.single("a")
        dock.dockAtLeaf("b", target: "a", edge: .right, incomingRatio: 0.25)
        dock.maximize("a")
        let before = dock
        #expect(dock.dockAtLeaf("a", target: "a", edge: .top).isNoop)
        #expect(dock.dockAtLeaf("a", target: "missing", edge: .right) == .targetNotFound("a"))
        #expect(dock.dockAtRoot("z", edge: .center).isNoop)
        #expect(dock == before)
        #expect(dock.wouldDropBeNoop("a", target: .leaf(pane: "a", edge: .bottom)))
        #expect(dock.wouldDropBeNoop("b", target: .outer(.center)))
        #expect(!dock.wouldDropBeNoop("b", target: .outer(.left)))
        #expect(dock.dockAtLeaf("a", target: "b", edge: .center) == .swapped)
        #expect(dock.panes == ["b", "a"] && dock.isMaximized("a"))
        #expect(dock.replace("b", with: "a") == nil)
        #expect(dock.dockAtLeaf("external", target: "a", edge: .center) == .replaced(previous: "a"))
        #expect(dock.panes == ["b", "external"] && dock.maximized == nil)
        #expect(before.panes == ["a", "b"] && before.maximized == "a")
    }

    @Test func movesPromoteTheRemainingBranch() {
        var dock = Layout.single("a")
        dock.dockAtRoot("b", edge: .left)
        dock.dockAtRoot("c", edge: .bottom)
        #expect(dock.findPane("a") == [.first, .second])
        #expect(dock.dockAtLeaf("b", target: "c", edge: .right) == .moved)
        #expect(dock.panes == ["a", "c", "b"])
        #expect(dock.findPane("a") == [.first])
        #expect(dock.findPane("b") == [.second, .second])
        #expect(dock.setRatio([.second], 0.65) == true)
        #expect(dock.splitRatio([.second]) == 0.65)
        #expect(dock.applyDrop("a", target: .outer(.top), incomingRatio: 0.2) == .moved)
        #expect(dock.splitRatio(.root) == 0.2)
        #expect(dock.maximize("b") == true)
        #expect(dock.retain { $0 != "c" } == 1)
        #expect(dock.panes == ["a", "b"] && dock.maximized == "b")
        #expect(dock.remove("b") && dock.maximized == nil)
        #expect(dock.root == .leaf("a"))
        #expect(dock.retain { _ in false } == 1)
        #expect(dock.isEmpty)
    }

    @Test func maximizationPreservesIdealRectsAndSignedSizes() {
        var dock = Layout.single("a")
        dock.dockAtRoot("b", edge: .left, incomingRatio: 0.25)
        let before = dock
        #expect(dock.toggleMaximize("a") == true)
        let shown = dock.leafRects(frame)
        #expect(shown.count == 1 && shown.first?.0 == "a" && shown.first?.1 == frame)
        let all = dock.allLeafRects(frame)
        #expect(all.count == 2 && all[1].1 == SIMD4(110, 20, 300, 200))
        #expect(dock.leafRects([2, 3, -10, .nan]).first?.1 == SIMD4(2, 3, 0, 0))
        #expect(dock.restore() == "a")
        #expect(dock == before)
        #expect(dock.toggleMaximize("a") == true)
        #expect(dock.toggleMaximize("a") == false)
    }

    @Test func clampsAndDiscardedDuplicates() {
        var dock = Layout.fromRoot(.split(axis: .horizontal, ratio: .nan, first: .leaf("a"), second:
            .split(axis: .vertical, ratio: 1, first: .leaf("b"), second: .leaf("a"))))
        #expect(dock.splitRatio(.root) == 0.5)
        #expect(dock.splitRatio([.second]) == 0.95)
        dock.sanitize(min: 0.1, max: 0.3)
        #expect(dock.panes == ["a", "b"] && dock.splitRatio(.root) == 0.3)
        #expect(clampDockRatio(0, min: 0.8, max: 0.2) == 0.8)
        #expect(clampDockRatio(.infinity, min: .nan, max: .infinity) == 0.5)
        let composed = "é", decomposed = "e\u{301}"
        dock.setRoot(composed)
        #expect(dock.dockAtRoot(decomposed, edge: .top) == .inserted)
        dock.sanitize()
        #expect(dock.paneCount == 2)
        #expect(dock.findPane(composed) == [.second] && dock.findPane(decomposed) == [.first])
    }

    @Test func normalizedEdgesAndInvalidInputs() {
        func edge(_ x: Float, _ y: Float, _ fraction: Float = 0.25) -> DockEdge? {
            hitTestLeaf(x: x, y: y, w: 200, h: 100, edgeFraction: fraction)
        }
        #expect(edge(0, 0) == .left)
        #expect(edge(200, 0) == .right)
        #expect(edge(100, 20) == .top)
        #expect(edge(100, 80) == .bottom)
        #expect(edge(50, 25) == .center)
        #expect(edge(100, 50, 0.5) == .left)
        #expect(edge(0, 0, -1) == .center)
        #expect(edge(.infinity, 30) == nil && edge(-1, 25) == nil)
        #expect(hitTestLeaf(x: 2, y: 2, w: 100, h: 0, edgeFraction: 0.1) == nil)
        #expect(hitTestOuterEdge(x: 20, y: 50, w: 200, h: 100, band: 20) == nil)
        #expect(hitTestOuterEdge(x: 100, y: 50, w: 200, h: 100, band: 200) == nil)
        #expect(hitTestOuterEdge(x: 10, y: 10, w: 200, h: 100, band: 12) == .left)
    }

    @Test func outerZoneWinsBeforeMaximizedAndInnerTargets() {
        var dock = Layout.empty()
        let zones = DockZoneConfig().outerEdgeBand(10).outerEdgeFraction(0.2).leafSplitRatio(0.6)
        func resolve(_ x: Float, _ y: Float) -> Target? {
            resolveDropTarget(dock, rootRect: frame, point: Vec2(x, y), config: zones)
        }
        #expect(resolve(11, 40) == .empty)
        #expect(resolve(9, 30) == nil && resolve(.nan, 0) == nil)
        dock.setRoot("a")
        dock.dockAtLeaf("b", target: "a", edge: .right)
        #expect(resolve(11, 40) == .outer(.left))
        #expect(resolve(210, 120) == .leaf(pane: "a", edge: .right))
        #expect(resolve(310, 120) == .leaf(pane: "b", edge: .center))
        dock.maximize("a")
        #expect(resolve(310, 120) == .leaf(pane: "a", edge: .center))
        #expect(zones.splitRatio(for: Target.outer(.top)) == 0.2)
        #expect(zones.splitRatio(for: Target.empty) == 0.6)
        #expect(zones.allowCenter(false).effectiveEdgeFraction == 0.5)
        #expect(previewRect(frame, edge: .center, fraction: 0.1) == frame)
    }

    @Test func storedLayoutsRoundTripRustSerdeTagsAndSanitizeStaleFields() throws {
        let data = Data(#"{"root":{"Split":{"axis":"Horizontal","ratio":5.0,"first":{"Leaf":1},"second":{"Leaf":2}}},"maximized":99}"#.utf8)
        var dock = try JSONDecoder().decode(DockLayout<UInt64>.self, from: data)
        dock.sanitize()
        #expect(dock.splitRatio(.root) == DEFAULT_MAX_RATIO)
        #expect(dock.maximized == nil)
        dock.maximize(2)
        let encoded = try JSONEncoder().encode(dock)
        #expect(try JSONDecoder().decode(DockLayout<UInt64>.self, from: encoded) == dock)
        let empty = try JSONDecoder().decode(DockLayout<UInt64>.self, from: Data("{}".utf8))
        #expect(empty.isEmpty && empty.maximized == nil)
        #expect(try JSONEncoder().encode(empty) == Data("{}".utf8))
        for value: Target in [.outer(.top), .empty, .leaf(pane: "a", edge: .right)] {
            let data = try JSONEncoder().encode(value)
            #expect(try JSONDecoder().decode(Target.self, from: data) == value)
        }
    }
}

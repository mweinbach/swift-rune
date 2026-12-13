import Testing
@testable import Rune

/// crates/rune/src/runtime/tests/live_pointer_hover.rs
@Suite("Live-only pointer movement")
struct LivePointerHoverTests {
    private final class Counter { var count = 0 }
    private struct Model {
        var views = Counter()
        var rect = Live(MotionRect.fromXYWH(0, 0, 400, 28))
        var opacity = Live<Float>(0)
        var moves = 0
        var enters = 0
        var leaves = 0
        var cold = Set<String>()
        var picked: String?
        var commitOnPick = false
        var hoveredLabel = false
    }

    private static func paint(_ rt: Runtime<Model>, native: Bool, dt: Double = 1.0 / 60) {
        if native { _ = rt.renderFrame(at: rt.currentTime + dt) }
        else { rt.frame(at: rt.currentTime + dt) }
    }

    private static func highlight(_ model: Model, width: Float, height: Float) -> El<Model> {
        el().key("highlight").absolute(x: 0, y: 0).size(width, height).bg(.white)
            .liveRect(model.rect).liveOpacity(model.opacity).hoverPassesBelow()
    }

    @Test(arguments: [false, true])
    func virtualRowsUpdateHighlightWithNoRebuildOrAuxiliaryActions(native: Bool) throws {
        let rt = Runtime(state: Model(), viewport: Vec2(400, 420)) { state, _ in
            state.views.count += 1
            let rows: El<Model> = col().key("rows").wFull().growth(.default).virtualRows(
                2_000, 28, key: { _, i in "row-\(i)" }
            ) { _, i in
                el().key("row-\(i)").wFull().h(28)
                    .onPointerMoveLocal { state, _, tx in
                        state.cold.formUnion(tx.runtimeActions.keys)
                        tx.liveOnly()
                        state.moves += 1
                        state.rect.set(.fromXYWH(0, Float(i) * 28, 400, 28))
                        state.opacity.set(1)
                    }
                    .onHoverChange { state, inside, tx in
                        state.cold.formUnion(tx.runtimeActions.keys)
                        tx.liveOnly()
                        if inside { state.enters += 1 } else { state.leaves += 1 }
                    }
                    .child(text("Row \(i)"))
            }
            return col().key("root").size(400, 420)
                .child(col().key("scroll").size(400, 420).scroll(ScrollSpec(stickBottom: false))
                    .child(rows).child(Self.highlight(state, width: 400, height: 28)))
        }
        Self.paint(rt, native: native, dt: 0)
        for _ in 0..<16 {
            Self.paint(rt, native: native)
            if !rt.isAnimating { break }
        }
        let views = rt.state.views.count, commits = rt.commitCount
        for i in 0..<10 {
            rt.pointerMove(to: Vec2(120, Float(i * 28 + 14)), at: rt.currentTime)
            Self.paint(rt, native: native)
            #expect(rt.state.views.count == views && rt.commitCount == commits)
            #expect(rt.state.cold.isEmpty)
            #expect(rt.state.moves == i + 1 && rt.state.enters == i + 1 && rt.state.leaves == i)
            let hl = try #require(rt.elements().first { $0.key == "highlight" })
            #expect(abs(hl.rect[1] - Float(i * 28)) < 0.001 && abs(hl.opacity - 1) < 0.001)
        }
        rt.pointerLeave(at: rt.currentTime)
        Self.paint(rt, native: native)
        #expect(rt.state.views.count == views && rt.commitCount == commits)
        #expect(rt.state.leaves == 10)
        #expect(rt.state.cold.isEmpty)
    }

    @Test(arguments: [false, true])
    func unchangedHitsCarryTheSpatialGridAcrossHighlights(native: Bool) throws {
        let model = Model(rect: Live(.fromXYWH(0, 0, 200, 8)))
        let rt = Runtime(state: model, viewport: Vec2(200, 640)) { state, _ in
            state.views.count += 1
            let rows: [El<Model>] = (0..<80).map { i in
                el().key("r\(i)").wFull().h(8)
                    .onPointerMoveLocal { state, _, tx in
                        tx.liveOnly()
                        state.moves += 1
                        state.rect.set(.fromXYWH(0, Float(i) * 8, 200, 8))
                        state.opacity.set(0.75)
                    }
            }
            return col().key("root").size(200, 640).children(rows)
                .child(Self.highlight(state, width: 200, height: 8))
        }
        Self.paint(rt, native: native, dt: 0)
        try #require(rt.paintOrderCount >= SpatialHitGrid.threshold)
        let views = rt.state.views.count
        for i in 0..<8 {
            let p = Vec2(50, Float(i * 8 + 4))
            rt.pointerMove(to: p, at: rt.currentTime)
            Self.paint(rt, native: native)
            #expect(rt.state.views.count == views && rt.state.moves == i + 1)
            let hl = try #require(rt.elements().first { $0.key == "highlight" })
            #expect(abs(hl.rect[1] - Float(i * 8)) < 0.001 && abs(hl.opacity - 0.75) < 0.001)
            #expect(rt.paintCandidates(at: p).contains(hl.path))
            #expect(!rt.paintCandidates(at: Vec2(50, p.y + 8)).contains(hl.path))
        }
        #expect(rt.pickCandidates.rebuilds == 1)
    }

    @Test(arguments: [false, true])
    func livePickReadsAndRebuildingHoverHandlers(native: Bool) {
        let rt = Runtime(state: Model(opacity: Live(1)), viewport: Vec2(240, 120)) { state, _ in
            state.views.count += 1
            let pick: El<Model> = el().key("pick-row").size(240, 40).bg(.black).hoverGroup()
                .onPointerMoveLocal { state, press, tx in
                    tx.liveOnly()
                    let commit = state.commitOnPick
                    tx.elementAt(press.window.x, press.window.y) { (state: inout Model, hit, tx) in
                        state.picked = hit?.path
                        state.opacity.set(0.5)
                        if !commit { tx.liveOnly() }
                    }
                }
                .child(el().key("dot").size(10, 10).bg(.white).liveOpacity(state.opacity))
            var rebuild: El<Model> = el().key("rebuild-row").size(240, 40).bg(.black).hoverGroup()
                .onHoverChange { state, inside, _ in state.hoveredLabel = inside }
                .child(el().key("light").size(16, 16).bg(.white).groupOpacity(0, 1))
            if state.hoveredLabel { rebuild = rebuild.child(text("hovered").key("badge")) }
            return col().key("root").size(240, 120).child(pick).child(rebuild)
        }
        Self.paint(rt, native: native, dt: 0)
        let views = rt.state.views.count
        rt.pointerMove(to: Vec2(40, 20), at: rt.currentTime)
        Self.paint(rt, native: native)
        #expect(rt.state.views.count == views)
        #expect(rt.state.picked?.contains("pick-row") == true)
        #expect(rt.elements().first { $0.key == "dot" }?.opacity == 0.5)
        rt.state.commitOnPick = true
        rt.pointerMove(to: Vec2(60, 20), at: rt.currentTime)
        Self.paint(rt, native: native)
        #expect(rt.state.views.count == views + 1)
        rt.pointerMove(to: Vec2(40, 60), at: rt.currentTime)
        Self.paint(rt, native: native)
        #expect(rt.state.hoveredLabel && rt.state.views.count == views + 2)
        #expect((rt.elements().first { $0.key == "light" }?.opacity ?? 0) > 0)
    }

    private static func tree() -> Runtime<Int> {
        let rt = Runtime(state: 0, viewport: Vec2(160, 100)) { _, _ in
            col().key("root").size(160, 100)
                .child(col().key("branch").size(120, 60).onPointerMoveLocal { _, _, _ in }
                    .child(el().key("leaf").size(80, 40).onPointerMoveLocal { _, _, _ in }))
                .child(el().key("sibling").size(120, 30))
        }
        rt.frame(at: 0)
        return rt
    }

    @Test func staleAndCyclicParentsPreserveMoveOrderWithoutDuplicates() throws {
        let rt = Self.tree(), p = Vec2(20, 20)
        let leaf = try #require(rt.flatNodes.firstIndex { $0.key == "leaf" })
        let branch = try #require(rt.flatNodes[leaf].parentIndex)
        let outside = rt.flatNodes.count + 10
        #expect(rt.pointerMoveTargets(at: p, top: outside).isEmpty)
        rt.flatNodes[leaf].parentIndex = outside
        #expect(rt.pointerMoveTargets(at: p, top: leaf).compactMap(\.node.key) == ["leaf"])
        rt.flatNodes[leaf].parentIndex = branch
        rt.flatNodes[branch].parentIndex = leaf
        #expect(rt.pointerMoveTargets(at: p, top: leaf).compactMap(\.node.key) == ["branch", "leaf"])
    }

    @Test(arguments: [false, true])
    func keyedDescendantsCanBeNoncontiguousOrBeforeTheirParent(breadthFirst: Bool) throws {
        let rt = Self.tree()
        let root = try #require(rt.flatNodes.firstIndex { $0.key == "root" })
        let leaf = try #require(rt.flatNodes.firstIndex { $0.key == "leaf" })
        let branch = try #require(rt.flatNodes.firstIndex { $0.key == "branch" })
        let sibling = try #require(rt.flatNodes.firstIndex { $0.key == "sibling" })
        let leafPath = rt.flatNodes[leaf].path
        let next = breadthFirst ? sibling : branch
        let parent = breadthFirst ? branch : leaf
        rt.flatNodes.swapAt(next, leaf)
        for i in [next, leaf] {
            rt.flatNodes[i].index = i
            rt.nodeByPath[rt.flatNodes[i].path] = i
        }
        rt.flatNodes[next].parentIndex = parent
        rt.flatNodes[parent].parentIndex = root
        var paths: [String] = []
        rt.collectKeyedDescendants(of: breadthFirst ? parent : root, at: Vec2(20, 20), into: &paths)
        #expect(paths == [leafPath])
        rt.flatNodes[parent].key = nil
        paths.removeAll(keepingCapacity: true)
        rt.collectKeyedDescendants(of: root, at: Vec2(20, 20), into: &paths)
        #expect(paths == [leafPath])
    }
}

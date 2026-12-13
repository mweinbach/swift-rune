import Testing
@testable import RuneMotion

@Suite("Sparse scene storage")
struct SceneSlabTests {
    private let cell = NodeSpec(.fromXYWH(0, 0, 80, 20))

    @Test func preciseXSurvivesADeeplyOffsetAncestor() {
        var scene = Scene()
        let parent = NodeId(1), child = NodeId(2)
        scene.insert(parent, NodeSpec(.fromXYWH(33_554_432, 0, 400, 400)), .initial)
        scene.insert(child, NodeSpec(.fromXYWH(0.25, 1, 20, 20)).parent(parent), .initial)
        #expect(scene.exactXF64(child) == nil)
        _ = scene.frameAt(0)
        #expect(scene.exactXF64(child) == 33_554_432.25)
        #expect(scene.exactRect(child)?.left == 33_554_432)
        #expect(scene.exactXF64(NodeId(3)) == nil)
    }

    @Test func ordinaryRowsNeedNoVisualHotOrSparseAllocations() {
        #expect(MemoryLayout<Scene.Node>.stride <= 128)
        var scene = Scene()
        for index in 0..<200 { scene.insert(NodeId(UInt64(index)), cell, .initial) }
        #expect(scene.visuals.estimatedBytes == 0)
        #expect(scene.hotTracks.estimatedBytes == 0)
        #expect(scene.sparse.estimatedBytes == 0)
        for index in 200..<400 {
            let painted = index.isMultiple(of: 2) ? cell.radius(2) : cell.radius(3)
            scene.insert(NodeId(UInt64(index)), painted, .initial)
        }
        #expect(scene.visuals.count == 3)
        let transparentRed = MotionColor(r: 1, g: 0, b: 0, a: 0)
        scene.insert(NodeId(400), cell.fill(transparentRed), .initial)
        #expect(scene.visuals.count == 4)
        _ = scene.frameAt(0)
        #expect(scene.presented(NodeId(400))?.fill == transparentRed)
        for index in 200...400 { scene.unmount(NodeId(UInt64(index))) }
        scene.shrinkToLive()
        #expect(scene.visuals.estimatedBytes == 0)
        #expect(scene.get(NodeId(17), Props.OPACITY) == 1)
    }

    @Test func visualSlotsKeepExactBitsAcrossOverflowAndReassignment() {
        var table = Scene.VisualTable()
        let color = MotionColor(r: 1, g: 0, b: 0, a: 0)
        for i in 1...65_536 {
            let node = NodeId(UInt64(i))
            let corners = Corners(Float(i), 0, 0, 0)
            let slot = table.intern(node, corners, color)
            if i >= 65_534 {
                #expect(slot == UInt16(clamping: i))
                #expect(table.get(slot, node).radius == corners)
            }
        }
        #expect(table.overflowCount == 2)
        let owner = NodeId(65_535)
        let existing = table.intern(owner, Corners(3, 0, 0, 0), color)
        #expect(existing == 3)
        #expect(table.overflowCount == 1)
        table.release(.max, NodeId(65_536))
        #expect(table.overflowCount == 0)
        table = .init()
        let a = table.intern(owner, Corners(-0.0, 0, 0, 0), .zeroValue)
        let b = table.intern(owner, Corners(0.0, 0, 0, 0), .zeroValue)
        #expect(a != b)
        let nan = Float(bitPattern: 0x7fc00055)
        let c = table.intern(owner, Corners(nan, 1, 1, 1), color)
        #expect(table.intern(NodeId(2), Corners(nan, 1, 1, 1), color) == c)
    }

    @Test func staleHotSlotPrunedAfterDirectStoreRemovalWhileAnimating() throws {
        var scene = Scene()
        let victim = NodeId(2), runner = NodeId(3), reused = NodeId(4)
        for index in 0..<200 {
            let id = NodeId(7000 + UInt64(index))
            scene.insert(id, cell, .initial)
            scene.set(id, Props.OPACITY, 0.8)
        }
        for id in [victim, runner, reused] { scene.insert(id, cell, .initial) }
        scene.set(victim, Props.OPACITY, 0.5)
        scene.animate(runner, Props.OPACITY, to: 0.25, spring: Spring(duration: 0.6))
        _ = scene.frameAt(0.05)
        for index in 0..<200 { scene.unmount(NodeId(7000 + UInt64(index))) }
        let held = try #require(scene.store.trackId(runner, Props.OPACITY))
        #expect(scene.hotTracks.count == 2)
        scene.store.remove(victim, Props.OPACITY)
        scene.store.set(reused, Props.UNIFORM_SCALE, 1.25)
        scene.shrinkToLive()
        let slot = try #require(scene.slot(victim))
        #expect(scene.nodes[slot].hotSlot == Scene.noneIdx)
        #expect(scene.hotTracks.count == 1)
        #expect(scene.hotTracks.capacity <= 16)
        #expect(scene.store.trackId(runner, Props.OPACITY) == held)
        #expect(scene.get(reused, Props.UNIFORM_SCALE) == 1.25)
        let done = scene.frameAt(4)
        #expect(!done.animating)
        #expect(scene.presented(runner)?.opacity == 0.25)
        scene.unmount(runner)
        scene.shrinkToLive()
        #expect(scene.get(reused, Props.UNIFORM_SCALE) == 1.25)
        scene.unmount(reused)
        scene.shrinkToLive()
        #expect(scene.hotTracks.capacity == 0)
    }

    @Test func sparseValuesFollowMovedSlotsAndMatchUncompactedFrames() throws {
        var scene = Scene()
        let parent = NodeId(1), wipe = NodeId(2), pivot = NodeId(3), middle = NodeId(4), bottom = NodeId(5)
        let anchor = Vec2(0.2, 0.8)
        for index in 0..<500 { scene.insert(NodeId(UInt64(index + 8_000)), cell, .initial) }
        scene.insert(parent, NodeSpec(.fromXYWH(10, 20, 300, 200)), .initial)
        let child = cell.parent(parent)
        scene.insert(wipe, child.transition(.reveal(edge: .top)), .animated)
        scene.insert(pivot, child.transition(.scale(0.96, anchor: anchor)), .animated)
        scene.insert(middle, child, .initial)
        scene.insert(bottom, child, .initial)
        scene.setRideVertical(middle, 0.5)
        scene.setRideVertical(bottom, 1)
        let prior = try #require(scene.slot(wipe))
        for index in 0..<500 { scene.unmount(NodeId(UInt64(index + 8_000))) }
        let spring = Spring(duration: 0.5)
        scene.setFrame(parent, .fromXYWH(10, 20, 420, 320), LayoutAnim(spring))
        scene.animate(pivot, Props.UNIFORM_SCALE, to: 1.15, spring: spring)
        _ = scene.frameAt(0.05)
        var baseline = scene
        scene.shrinkToLive()
        let moved = try #require(scene.slot(wipe))
        #expect(moved < prior)
        #expect(scene.sparse.reveals.count == 1)
        #expect(scene.sparse.anchors.count == 1)
        #expect(scene.sparse.verticalRides.count == 2)
        #expect(scene.nodeAnchor(try #require(scene.slot(pivot))) == anchor)
        #expect(scene.nodeRideVertical(try #require(scene.slot(middle))) == 0.5)
        #expect(scene.nodeRideVertical(try #require(scene.slot(bottom))) == 1)
        for step in 1...600 {
            let t = 0.05 + Double(step) / 120
            let a = scene.frameAt(t), b = baseline.frameAt(t)
            #expect(a.animating == b.animating)
            for id in [parent, wipe, pivot, middle, bottom] {
                #expect(scene.presented(id) == baseline.presented(id))
            }
            if !a.animating { break }
        }
        scene.setRideVertical(middle, 0)
        for id in [wipe, pivot, bottom] { scene.unmount(id) }
        scene.shrinkToLive()
        #expect(scene.sparse.estimatedBytes == 0)
    }

    @Test func stillAnimatingTrimsSpentOutputWithoutDroppingUnreadChanges() {
        var scene = Scene()
        for row in 0..<1_500 {
            scene.insert(NodeId(UInt64(row + 1)), cell, .initial)
        }
        _ = scene.frameAt(0)
        let first = scene.changed
        #expect(first.count == 1_500)
        scene.shrinkToLive()
        #expect(scene.changed == first)
        scene.animate(NodeId(1), Props.OPACITY, to: 0.25, spring: Spring(duration: 0.6))
        let next = scene.frameAt(0.05)
        #expect(next.animating)
        let changed = scene.changed, paintChanged = scene.paintChanged
        #expect(changed.count == 1)
        scene.shrinkToLive()
        #expect(scene.changed == changed)
        #expect(scene.paintChanged == paintChanged)
        #expect(scene.out.capacity <= 256)
        #expect(scene.paintChanged.capacity <= 256)
        #expect(scene.frameAt(0.1).animating)
    }

    @Test func moderatelySparseNodeTablesRecoverStorage() {
        var scene = Scene()
        for row in 0..<1_024 { scene.insert(NodeId(UInt64(1 + row)), cell, .initial) }
        _ = scene.frameAt(0)
        for row in 0..<400 { scene.unmount(NodeId(UInt64(1 + row))) }
        let oldCapacity = scene.nodes.capacity
        scene.shrinkToLive()
        #expect(scene.nodes.count == 624)
        #expect(scene.nodes.capacity < oldCapacity)
        #expect(scene.nodes.capacity < 624 * 3 / 2)
        #expect(scene.presented(NodeId(401))?.opacity == 1)
    }
}

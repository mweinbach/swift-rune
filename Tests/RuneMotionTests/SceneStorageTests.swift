import Testing
@testable import RuneMotion

@Suite("Packed scene storage and live compaction")
struct SceneStorageTests {
    private let box = MotionRect.fromXYWH(0, 0, 80, 20)
    private let fast = Anim<Float>(curve: .linear(0.05))

    @Test func inlineTrackRanksPreserveAllSwiftProperties() {
        #expect(MemoryLayout<Scene.Node>.stride <= 208)
        var tracks = Scene.NodeTracks()
        let properties = [107, 112, 23, 14, 0, 10, 7, 9, 4, 3, 20, 6, 1, 5, 15, 2, 12, 18, 11, 17, 8, 16, 13, 19]
        for (index, prop) in properties.enumerated() {
            tracks[prop] = TrackId(index: UInt32(prop), generation: UInt32(prop + 1))
            #expect(tracks[prop]?.index == UInt32(prop))
            #expect(tracks.entries.count == index)
        }
        var copy = tracks
        for prop in properties.reversed() {
            #expect(tracks[prop]?.index == UInt32(prop))
            #expect(tracks[prop]?.generation == UInt32(prop + 1))
            tracks[prop] = nil
            #expect(tracks[prop] == nil)
        }
        #expect(tracks.isEmpty)
        #expect(tracks.entries.capacity == 0)
        var remap = (0...112).map { UInt32(112 - $0) }
        remap[2] = .max
        copy.remap(remap)
        var order: [Int] = []
        copy.forEach { prop, handle in
            order.append(Int(prop.rawValue))
            #expect(handle.index == 112 - UInt32(prop.rawValue))
            #expect(handle.generation == UInt32(prop.rawValue) + 1)
        }
        #expect(order == properties.filter { $0 != 2 }.sorted())
    }

    @Test func xTiltPreservesTheLastPresentedValueUntilTheNextFrame() {
        var scene = Scene()
        let id = NodeId(42)
        scene.insert(id, NodeSpec(box), .initial)
        _ = scene.frameAt(0)
        #expect(scene.presentedExtras.isEmpty)
        scene.set(id, Props.ROTATE_X, 0.4)
        #expect(scene.presented(id)?.rotateX == 0)
        _ = scene.frameAt(0.1)
        #expect(scene.presented(id)?.rotateX == 0.4)
        scene.set(id, Props.ROTATE_X, 0)
        #expect(scene.presented(id)?.rotateX == 0.4)
        _ = scene.frameAt(0.2)
        #expect(scene.presented(id)?.rotateX == 0)
        #expect(scene.presentedExtras.isEmpty)
    }

    @Test func activeCompactionPreservesChoreographyTrackIdsAndPresentationOrder() throws {
        var scene = Scene()
        for j in 0..<500 {
            let id = NodeId(5_000 + UInt64(j))
            scene.insert(id, NodeSpec(box), .initial)
            scene.set(id, Props.OPACITY, 0.5)
            scene.set(id, Props.UNIFORM_SCALE, 1.1)
            scene.setFrame(id, box.translated(Vec2(4, 0)), LayoutAnim.instant)
        }
        _ = scene.frameAt(0)
        let peak = scene.store.lTarget.capacity
        for j in 0..<500 { scene.unmount(NodeId(5_000 + UInt64(j))) }

        let a = NodeId(1), b = NodeId(2)
        scene.insert(a, NodeSpec(box), .initial)
        scene.insert(b, NodeSpec(box.translated(Vec2(0, 30))), .initial)
        scene.store.set(a, Props.OPACITY, 1)
        scene.store.set(b, Props.UNIFORM_SCALE, 1)
        _ = scene.frameAt(0)
        var choreography = Choreography()
        let first = choreography.step(.now()) {
            $0.animate(a, Props.OPACITY, to: 0.2, anim: .spring(Spring(duration: 0.4)))
        }
        let next = choreography.step(.settled(first)) {
            $0.animate(b, Props.UNIFORM_SCALE, to: 1.5, anim: .spring(Spring(duration: 0.2)))
        }
        choreography.tick(store: &scene.store)
        let held = try #require(scene.store.trackId(a, Props.OPACITY))
        #expect(choreography.startTime(of: next) == nil)
        scene.shrinkToLive()
        #expect(scene.store.contains(held))
        #expect(scene.store.trackId(a, Props.OPACITY) == held)
        #expect(scene.store.lTarget.capacity < peak / 4)
        #expect(scene.nodes.capacity <= 64)
        #expect(scene.samplingError().samples == 8)
        scene.setTime(0.06)
        choreography.tick(store: &scene.store)
        #expect(choreography.startTime(of: next) == nil)
        _ = scene.frameAt(1.5)
        scene.setTime(2.5)
        choreography.tick(store: &scene.store)
        _ = scene.frame()
        #expect(choreography.startTime(of: next) != nil)
        #expect(scene.store.has(b, Props.UNIFORM_SCALE))
        _ = scene.frameAt(2.55)
        let middle = try #require(scene.presented(b))
        #expect(middle.scale.x > 1 && middle.scale.x < 1.5)
        _ = scene.frameAt(4)
        #expect(choreography.isDone(in: scene.store))
        #expect(scene.presented(a)?.opacity == 0.2)
        #expect(scene.presented(b)?.transform.sx == 1.5)
    }

    @Test(arguments: [false, true])
    func removedSettledEventNeverAliasesReallocatedTrack(keepSurvivor: Bool) throws {
        var scene = Scene()
        let done = NodeId(1), other = NodeId(999)
        scene.insert(done, NodeSpec(box), .initial)
        scene.set(done, Props.OPACITY, 0.9)
        for j in 0..<200 {
            let id = NodeId(100 + UInt64(j))
            scene.insert(id, NodeSpec(box), .initial)
            scene.set(id, Props.OPACITY, 0.8)
        }
        if keepSurvivor {
            scene.insert(other, NodeSpec(box), .initial)
            scene.set(other, Props.OPACITY, 0.7)
        }
        _ = scene.frameAt(0)
        scene.animate(done, Props.OPACITY, to: 0.3, anim: fast)
        _ = scene.frameAt(0.1)
        let removedTrack = try #require(scene.store.trackId(done, Props.OPACITY))
        #expect(scene.store.events.contains(.settled(track: removedTrack, node: done, prop: Props.OPACITY.id)))
        scene.unmount(done)
        for j in 0..<200 { scene.unmount(NodeId(100 + UInt64(j))) }
        scene.shrinkToLive()
        if !keepSurvivor {
            scene.insert(other, NodeSpec(box), .initial)
            scene.set(other, Props.OPACITY, 0.7)
        }
        let stale = try #require(scene.store.events.compactMap { event -> TrackId? in
            if case let .settled(track, node, _) = event, node == done { return track }
            return nil
        }.first)
        #expect(!scene.store.contains(stale))
        #expect(stale.index == UInt32.max)
        #expect(scene.store.get(other, Props.OPACITY) == 0.7)
    }

    @Test func transitionKeysPreserveBitsAndDeduplicate() {
        var table = Scene.TransitionTable()
        var t = Transition.opacity
        let node = NodeId(9)
        let original = table.intern(node, t)
        #expect(table.intern(NodeId(10), t) == original)
        t.insertion.pointOffset.x = -0.0
        let signed = table.intern(node, t)
        #expect(signed != original)
        #expect(table.get(signed, node).insertion.pointOffset.x.bitPattern == Float(-0.0).bitPattern)
        t.insertion.pointOffset.x = Float(bitPattern: 0x7fc0_0012)
        let nan = table.intern(node, t)
        #expect(nan == table.intern(node, t))
        t.insertion.pointOffset.x = Float(bitPattern: 0x7fc0_0013)
        #expect(nan != table.intern(node, t))
    }

    @Test func overflowMigrationKeepsTheOldInsertionLook() throws {
        var scene = Scene()
        for i in 0..<Int(UInt16.max) {
            _ = scene.transitions.intern(NodeId(UInt64(100_000 + i)), .offset(x: Float(i + 1)))
        }
        #expect(scene.transitions.count == Int(UInt16.max))
        let id = NodeId(7)
        let scale = Transition.scale(0.92)
        let blur = Transition.blur(sigma: 2)
        scene.insert(id, NodeSpec(box).transition(scale), .initial)
        let slot = try #require(scene.slot(id))
        #expect(scene.nodes[slot].transition == .max)
        #expect(scene.nodes[slot].presence == .insertion)
        #expect(scene.presence(slot).pair.0.1 == 0.92)
        scene.setTransition(id, blur)
        #expect(scene.nodes[slot].transition == .max)
        #expect(scene.nodeTransition(slot) == blur)
        #expect(scene.presences.count == 1)
        #expect(scene.presence(slot).pair.0.1 == 0.92)
        scene.setTransition(id, scale)
        #expect(scene.nodes[slot].presence == .insertion)
        #expect(scene.presences.count == 0)
        scene.setTransition(id, .offset(x: 1))
        #expect(scene.nodes[slot].transition == 0)
        #expect(scene.presence(slot).pair.0.1 == 0.92)
        #expect(scene.transitions.overflowCount == 0)
        scene.shrinkToLive()
        #expect(scene.transitions.count == 1)
        #expect(scene.presence(slot).pair.0.1 == 0.92)
    }
}

extension SceneStorageTests {
    @Test func noOpCompletionAndVelocityImpulseSurviveBaseTrackRetirement() throws {
        let id = NodeId(1)
        var scene = Scene()
        scene.insert(id, NodeSpec(box), .initial)
        _ = scene.frameAt(0)
        let spring = Spring(duration: 0.15)
        scene.animate(id, Props.OPACITY, to: 0.5, spring: spring)
        scene.animate(id, Props.OFFSET, to: Vec2(20, 0), spring: spring)
        _ = scene.frameAt(0.05)
        scene.animate(id, Props.OPACITY, to: 1, spring: spring)
        scene.animate(id, Props.OFFSET, to: .zero, spring: spring)
        _ = scene.frameAt(3)
        scene.shrinkToLive()
        #expect(scene.store.trackLen == 0)
        scene.animate(id, Props.OPACITY, to: 1, anim: .spring(.smooth).completion(42))
        let result = scene.frameAt(3.01)
        #expect(result.events.contains(.completed(token: 42, node: id, prop: Props.OPACITY.id, finished: true)))
        #expect(scene.store.trackLen == 0)
        scene.animate(id, Props.OFFSET, to: .zero,
                      anim: .spring(Spring(duration: 0.3)).velocity(.uniform(400)).completion(99))
        #expect(scene.frameAt(3.03).animating)
        let displaced = try #require(scene.presented(id))
        #expect(displaced.rect.x > 1)
        let landed = scene.frameAt(6)
        #expect(!landed.animating)
        #expect(landed.events.contains(.completed(token: 99, node: id, prop: Props.OFFSET.id, finished: true)))
        #expect(scene.presented(id)?.rect.x == 0)
    }

    @Test func transparentRGBAndDeadPendingSetsDoNotDrift() {
        let id = NodeId(1)
        var scene = Scene()
        let red = MotionColor(r: 1, g: 0, b: 0, a: 0)
        scene.insert(id, NodeSpec(box).fill(red), .initial)
        _ = scene.frameAt(0)
        let spring = Spring(duration: 0.1)
        scene.animate(id, Props.FILL, to: MotionColor(r: 0.1, g: 0.2, b: 0.9), spring: spring)
        _ = scene.frameAt(0.03)
        scene.animate(id, Props.FILL, to: .transparent, spring: spring)
        _ = scene.frameAt(2)
        #expect(scene.presented(id)?.fill == .transparent)
        scene.shrinkToLive()
        #expect(scene.store.has(id, Props.FILL))
        scene.set(id, Props.OPACITY, 0.85)
        _ = scene.frameAt(2.1)
        #expect(scene.presented(id)?.fill == .transparent)
        for k in 0..<300 {
            let node = NodeId(100 + UInt64(k))
            scene.insert(node, NodeSpec(box), .initial)
            scene.setFrame(node, box.translated(Vec2(8, 0)), LayoutAnim(spring))
        }
        _ = scene.frameAt(5)
        let removed = NodeId(999)
        scene.insert(removed, NodeSpec(box), .initial)
        scene.set(removed, Props.OPACITY, 0.2)
        scene.unmount(removed)
        scene.shrinkToLive()
        #expect(scene.store.trackLen == 2)
        let bytes = scene.estimatedBytes
        scene.shrinkToLive()
        #expect(scene.estimatedBytes == bytes)
    }

    @Test func compactionPreservesUnreadOutputAndReclaimsIdleBuffers() {
        var scene = Scene()
        let parent = NodeId(1)
        scene.insert(parent, NodeSpec(box), .initial)
        for k in 0..<600 {
            scene.insert(NodeId(10 + UInt64(k)), NodeSpec(box).parent(parent), .initial)
        }
        _ = scene.frameAt(0)
        let unread = scene.changed
        let paint = scene.paintChanged
        #expect(unread.count == 601)
        #expect(paint.count == 601)
        scene.shrinkToLive()
        #expect(scene.changed == unread)
        #expect(scene.paintChanged == paint)
        _ = scene.frameAt(0.1)
        scene.shrinkToLive()
        #expect(scene.changed.isEmpty)
        #expect(scene.paintChanged.isEmpty)
        #expect(scene.out.capacity <= 256)
        #expect(scene.paintChanged.capacity <= 256)
        scene.setFrame(parent, .fromXYWH(0, 0, 160, 20), LayoutAnim.instant)
        _ = scene.frameAt(0.2)
        #expect(scene.changed.count == 601)
        #expect(scene.paintChanged == [parent])
    }

    @Test func directStoreScaleChangeKeepsOldSnapUntilNextPresentation() throws {
        let id = NodeId(1)
        var scene = Scene(pixelScale: 1)
        scene.insert(id, NodeSpec(MotionRect.fromXYWH(1.1111, 2.2222, 40.3333, 20.4444)), .initial)
        _ = scene.frameAt(0)
        let previous = try #require(scene.presented(id))
        scene.store.setPixelScale(1.5)
        #expect(scene.presented(id) == previous)
        let result = scene.frameAt(0.1)
        #expect(result.changed.count == 1)
        let emitted = try #require(result.changed.first)
        #expect(scene.presented(id) == emitted)
        #expect(emitted.rect != previous.rect)
    }

    @Test func reparentAndExitDoNotRewriteAnAlreadyPresentedPose() throws {
        let parent = NodeId(1), id = NodeId(2)
        var scene = Scene()
        var spec = NodeSpec(box).transition(.scale(0.9, anchor: Vec2(1, 1)))
        spec.scale = Vec2(0.7, 0.8)
        spec.rotateY = 0.35
        spec.border = MotionColor(r: 1, g: 0.3, b: 0.5)
        scene.insert(parent, NodeSpec(box), .initial)
        scene.insert(id, spec, .initial)
        _ = scene.frameAt(0)
        let before = try #require(scene.presented(id))
        let frozen = scene
        scene.insert(id, spec.parent(parent), .initial)
        scene.setTransition(id, .scale(0.2, anchor: Vec2(0, 0)))
        scene.remove(id)
        #expect(scene.presented(id) == before)
        let next = scene.frameAt(0.03)
        #expect(scene.presented(id) == next.changed.first(where: { $0.id == id }))
        #expect(scene.presented(id)?.parent == parent)
        #expect(frozen.presented(id) == before)
        #expect(frozen.phase(id) == .present)
    }
}

extension SceneStorageTests {
    @Test func generationStartsAtOneAndNeverWrapsToZero() {
        let id = NodeId(10)
        var store = AnimationStore()
        let initial = store.set(id, Props.ROTATE_Y, 1)
        #expect(initial.generation == 1)
        store.tMeta[initial.indexInt].generation = UInt32.max
        store.remove(id, Props.ROTATE_Y)
        let reused = store.set(id, Props.ROTATE_Y, 2)
        #expect(reused.index == initial.index)
        #expect(reused.generation == 1)
    }

    @Test func compactionLeavesActiveTravelAndPendingDirtySlotsIntact() throws {
        let parent = NodeId(2), loop = NodeId(3), traveller = NodeId(4), dirty = NodeId(5)
        var scene = Scene()
        for j in 0..<500 {
            scene.insert(NodeId(1_000 + UInt64(j)), NodeSpec(box), .initial)
        }
        scene.insert(parent, NodeSpec(.fromXYWH(0, 0, 400, 400)), .initial)
        for id in [loop, traveller, dirty] {
            scene.insert(id, NodeSpec(box).parent(parent), .initial)
        }
        _ = scene.frameAt(0)
        for j in 0..<500 { scene.unmount(NodeId(1_000 + UInt64(j))) }
        _ = scene.frameAt(0.1)
        scene.animate(loop, Props.OPACITY, to: 0.25, spring: Spring(duration: 0.6))
        let target = MotionRect.fromXYWH(220, 180, 140, 32)
        scene.setFrame(traveller, target, LayoutAnim(Spring(duration: 0.5)).screen())
        _ = scene.frameAt(0.15)
        scene.set(dirty, Props.OPACITY, 0.5)
        let generation = scene.mutationGen
        let loopTrack = try #require(scene.store.trackId(loop, Props.OPACITY))
        let travelling = scene.presented(traveller)
        #expect(scene.paths.count == 1)
        scene.shrinkToLive()
        #expect(scene.mutationGen == generation)
        #expect(scene.samplingError().samples == 16)
        #expect(scene.store.contains(loopTrack))
        #expect(scene.nodes.count == 4)
        #expect(scene.paths.count == 1)
        #expect(scene.presented(traveller) == travelling)
        _ = scene.frameAt(0.16)
        #expect(scene.presented(dirty)?.opacity == 0.5)
        _ = scene.frameAt(5)
        #expect(scene.presented(traveller)?.rect == target)
        #expect(scene.paths.isEmpty)
        #expect(scene.travelling.isEmpty)
    }

    @Test func activeLayerAndPendingSegmentCompactionIsBitExact() throws {
        var scene = Scene()
        let spinner = NodeId(21), mover = NodeId(22), stacked = NodeId(23)
        for k in 0..<500 {
            let id = NodeId(100 + UInt64(k))
            scene.insert(id, NodeSpec(box), .initial)
            scene.animate(id, Props.ROTATE, to: 1, anim: .spring(.smooth).delay(0.3))
            scene.animate(id, Props.UNIFORM_SCALE, to: 1.5, anim: .spring(.smooth).additive())
        }
        _ = scene.frameAt(0.02)
        for k in 0..<500 {
            let id = NodeId(100 + UInt64(k))
            scene.animate(id, Props.UNIFORM_SCALE, to: 1.2, anim: .spring(.smooth).additive())
        }
        _ = scene.frameAt(0.04)
        for k in 0..<500 { scene.unmount(NodeId(100 + UInt64(k))) }
        for id in [spinner, mover, stacked] { scene.insert(id, NodeSpec(box), .initial) }
        _ = scene.frameAt(0.06)
        let slow = Spring(duration: 0.8, bounce: 0.15)
        scene.animate(spinner, Props.ROTATE_Y, to: 6.2, spring: slow)
        scene.animate(spinner, Props.OPACITY, to: 0.3, spring: slow)
        scene.setFrame(mover, .fromXYWH(180, 90, 200, 64), LayoutAnim(slow))
        scene.animate(mover, Props.OFFSET, to: Vec2(24, -16),
                      anim: .spring(.smooth).restWithin(0.08).delay(0.25))
        scene.animate(stacked, Props.UNIFORM_SCALE, to: 1.3, anim: .spring(.smooth).additive())
        _ = scene.frameAt(0.11)
        scene.animate(stacked, Props.UNIFORM_SCALE, to: 0.9, anim: .spring(.smooth).additive())
        _ = scene.frameAt(0.16)
        let active = try #require(scene.store.trackId(spinner, Props.ROTATE_Y))
        let peak = scene.estimatedBytes
        var reference = scene
        scene.shrinkToLive()
        #expect(scene.store.contains(active))
        #expect(scene.store.extra.count < 8)
        #expect(scene.store.pending.count == 2)
        #expect(scene.estimatedBytes < peak / 2)
        let packed = scene.estimatedBytes
        scene.shrinkToLive()
        #expect(scene.estimatedBytes == packed)

        for step in 1...120 {
            let now = 0.16 + Double(step) / 60
            let a = scene.frameAt(now)
            let b = reference.frameAt(now)
            #expect(a.changed == b.changed)
            #expect(a.events == b.events)
            #expect(a.animating == b.animating)
            #expect(scene.paintChanged == reference.paintChanged)
        }
    }

    @Test func sampleIfMovingAtPredictsStackedAndScaledClocksWithoutMutation() throws {
        var store = AnimationStore()
        let id = NodeId(1)
        store.set(id, Props.OFFSET, Vec2.zero)
        #expect(store.hasPendingSets)
        store.tick()
        #expect(!store.hasPendingSets)
        #expect(store.sampleIfMovingAt(id, Props.OFFSET, 0.1) == nil)
        store.setNodeTimeScale(id, 0.5)
        store.animate(id, Props.OFFSET, to: Vec2(100, 20), anim: .spring(.smooth).additive())
        store.setTime(0.04)
        store.tick()
        store.animate(id, Props.OFFSET, to: Vec2(60, -50), anim: .spring(.smooth).additive())
        let before = store.get(id, Props.OFFSET)
        let prediction = try #require(store.sampleIfMovingAt(id, Props.OFFSET, 0.15))
        #expect(store.get(id, Props.OFFSET) == before)
        #expect(store.now == 0.04)
        store.setTime(0.15)
        store.tick()
        #expect(store.get(id, Props.OFFSET) == prediction)
        #expect(store.sampleIfMovingAt(id, Props.OFFSET, .nan) == nil)
        #expect(store.sampleIfMovingAt(id, Props.OFFSET, 50) == nil)
        store.setNodeTimeScale(id, 0)
        #expect(store.sampleIfMovingAt(id, Props.OFFSET, 0.17) == nil)
        store.setNodeTimeScale(id, 1)
        store.animate(id, Props.OFFSET, to: Vec2(45, -30), anim: .spring(.smooth).delay(0.2))
        #expect(store.sampleIfMovingAt(id, Props.OFFSET, 0.36) == nil)
    }

    @Test func counterSlidingShimmerKeepsExactOriginAcrossFloatBinades() {
        let ancestor = NodeId(1), label = NodeId(2), base = NodeId(3)
        let sheen = NodeId(4), lit = NodeId(5), text = NodeId(6)
        for scale: Float in [1, 1.5, 2] {
            for baseX: Float in [240.3, 250.25, 255.75, 490.3, 505.25, 511.75] {
                var scene = Scene(pixelScale: scale)
                scene.insert(ancestor, NodeSpec(.fromXYWH(0, 0, 900, 80)), .initial)
                scene.insert(label, NodeSpec(.fromXYWH(baseX, 12.25, 160, 20)).parent(ancestor), .initial)
                scene.insert(base, NodeSpec(box).parent(label), .initial)
                scene.insert(sheen, NodeSpec(box).parent(label), .initial)
                scene.insert(lit, NodeSpec(box).parent(sheen), .initial)
                scene.insert(text, NodeSpec(box).parent(lit), .initial)
                _ = scene.frameAt(0)
                for step in 1...60 {
                    if step == 41 {
                        scene.animate(ancestor, Props.OFFSET, to: Vec2(14.3, 9.7), spring: Spring(duration: 0.3))
                    }
                    let x: Float = -48 + Float(step) * 5.7131
                    scene.set(sheen, Props.OFFSET, Vec2(x, -x))
                    scene.set(lit, Props.OFFSET, Vec2(-x, x))
                    _ = scene.frameAt(Double(step) / 60)
                    #expect(scene.exactRect(text) == scene.exactRect(base))
                    #expect(scene.exactYF64(text) == scene.exactYF64(base))
                    #expect(scene.presented(text)?.rect == scene.presented(base)?.rect)
                    #expect(scene.exactRest(text) == scene.exactRest(base))
                    #expect(scene.exactRestYF64(text) == scene.exactRestYF64(base))
                    #expect(scene.rest(text) == scene.rest(base))
                    if step <= 40 { #expect(!scene.paintChanged.contains(text)) }
                }
            }
        }
    }
}

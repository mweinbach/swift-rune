import Testing
@testable import RuneMotion

@Suite("Scene rest, compaction and exit continuity")
struct SceneGridAndCompactionTests {
    @Test func restReportsOnlyMotionAcrossPresentedGridCells() {
        let id = NodeId(1)
        var scene = Scene()
        scene.setPixelScale(2)
        scene.insert(id, NodeSpec(.fromXYWH(0, 200, 400, 50)), .initial)
        _ = scene.frameAt(0)
        scene.animate(id, Props.OFFSET, to: Vec2(0, 1), anim: Anim(curve: .linear(1)))
        let target = MotionRect.fromXYWH(0, 201, 400, 50)
        _ = scene.frameAt(127.0 / 128.0)
        #expect(scene.presented(id)?.rect == .fromXYWH(0, 200 + 127.0 / 128.0, 400, 50))
        #expect(scene.rest(id) == target)
        #expect(scene.exactRest(id) == target)
        for t in [0.998, 1 - 1.0 / 65_536] {
            _ = scene.frameAt(t)
            #expect(scene.presented(id)?.rect == target)
            #expect(scene.rest(id) == nil)
            #expect(scene.exactRest(id) == target)
            #expect(scene.exactRect(id) != target)
        }
        #expect(scene.exactRect(id)?.top == Float(201).nextDown)
    }

    @Test func unpresentedScaleDoesNotChangeTheGrid() {
        let id = NodeId(1)
        var scene = Scene()
        scene.setPixelScale(1)
        scene.insert(id, NodeSpec(.fromXYWH(0, 0, 40, 20)), .initial)
        _ = scene.frameAt(0)
        scene.animate(id, Props.OFFSET, to: Vec2(0, 1), anim: Anim(curve: .linear(1)))
        let target = MotionRect.fromXYWH(0, 1, 40, 20)
        _ = scene.frameAt(0.994)
        #expect(scene.presented(id)?.rect == target)
        #expect(scene.rest(id) == nil)
        #expect(scene.exactRest(id) == target)
        scene.setPixelScale(4)
        #expect(scene.presented(id)?.rect == target)
        #expect(scene.rest(id) == nil)
        scene.present()
        #expect(scene.presented(id)?.rect == .fromXYWH(0, 254.0 / 256.0, 40, 20))
        #expect(scene.rest(id) == target)

        let fraction = NodeId(2)
        scene.insert(fraction, NodeSpec(.fromXYWH(0, 200, 400, 50)), .initial)
        _ = scene.frameAt(2)
        scene.setPixelScale(2)
        scene.animate(fraction, Props.OFFSET, to: Vec2(0, 1.01), anim: Anim(curve: .linear(1)))
        _ = scene.frameAt(2.5)
        let exact = MotionRect.fromXYWH(0, 201.01, 400, 50)
        let snapped = snapRect(exact, pixelScale: 2)
        #expect(snapped != exact)
        #expect(scene.rest(fraction) == snapped)
        #expect(scene.exactRest(fraction) == exact)
    }

    @Test func interruptedEntranceSkipsDelayButRetainsIncomingVelocity() throws {
        let a = NodeId(1), b = NodeId(2)
        let spec = NodeSpec(.fromXYWH(0, 0, 100, 40)).transition(.offset(y: 12).combined(with: .opacity))
        var scene = Scene()
        scene.setPixelScale(8)
        _ = scene.frameAt(0)
        for id in [a, b] { scene.insert(id, spec, .animated) }
        _ = scene.frameAt(0.05)
        let before = try #require(scene.presented(a)).opacity
        scene.removeDelayed(a, delay: 0.3)
        scene.remove(b)
        var previous = before
        var descending = false
        var below: Double?
        var retired: Double?
        for step in 0..<180 {
            let t = 0.05 + Double(step) / 120
            let frame = scene.frameAt(t)
            #expect(frame.exited.contains(a) == frame.exited.contains(b))
            if let delayed = scene.presented(a) {
                let plain = try #require(scene.presented(b))
                #expect(delayed.phase == plain.phase)
                #expect(abs(delayed.rect.y - plain.rect.y) < 1e-5)
                #expect(abs(delayed.scale.x - plain.scale.x) < 1e-5)
                #expect(abs(delayed.opacity - plain.opacity) < 1e-5)
                if step > 0 {
                    if delayed.opacity < previous { descending = true }
                    if descending { #expect(delayed.opacity <= previous + 1e-6) }
                    if below == nil && delayed.opacity < before - 0.001 { below = t }
                }
                previous = delayed.opacity
            } else {
                #expect(scene.presented(b) == nil)
                #expect(frame.exited.contains(a))
                retired = t
                break
            }
        }
        #expect(descending)
        #expect((below ?? .infinity) < 0.15)
        #expect((retired ?? .infinity) < 0.35)
        #expect(scene.store.waitingUntil() == nil)
    }

    @Test func unreadExitSnapshotsSurviveOneTrimThenReleaseStorage() {
        var scene = Scene()
        let root = NodeId(1)
        scene.insert(root, NodeSpec(.fromXYWH(0, 0, 900, 700)), .initial)
        for i in 0..<1_000 {
            let id = NodeId(10 + UInt64(i))
            scene.insert(id, NodeSpec(.fromXYWH(0, Float(i * 20), 400, 18)).parent(root), .initial)
            scene.set(id, Props.OPACITY, 0.8)
        }
        _ = scene.frameAt(0)
        let peakScene = scene.estimatedBytes, peakStore = scene.store.estimatedBytes
        for i in 0..<1_000 { scene.remove(NodeId(10 + UInt64(i))) }
        _ = scene.frameAt(1)
        #expect(scene.count == 1)
        let last = scene.changed, paint = scene.paintChanged
        #expect(last.count == 1_000)
        #expect(paint.count == 1_000)
        scene.shrinkToLive()
        #expect(scene.changed == last)
        #expect(scene.paintChanged == paint)
        #expect(scene.store.estimatedBytes < peakStore / 4)
        _ = scene.frameAt(1.1)
        #expect(scene.changed.isEmpty)
        #expect(scene.paintChanged.isEmpty)
        scene.shrinkToLive()
        #expect(scene.estimatedBytes < peakScene / 4)
        #expect(scene.store.estimatedBytes < peakStore / 4)
    }

    @Test func remappedScrollTrackOutlivesItsSettledNeighbors() throws {
        let box = MotionRect.fromXYWH(0, 0, 50, 20)
        var scene = Scene()
        let scroll = NodeId(501), faded = NodeId(500)
        for i in 10..<210 {
            let id = NodeId(UInt64(i))
            scene.insert(id, NodeSpec(box), .initial)
            scene.set(id, Props.OPACITY, 0.5)
            scene.set(id, Props.UNIFORM_SCALE, 1.25)
            scene.set(id, Props.OFFSET, Vec2(2, 0))
        }
        scene.insert(scroll, NodeSpec(box), .initial)
        scene.insert(faded, NodeSpec(box), .initial)
        _ = scene.frameAt(0)
        for i in 10..<210 {
            let id = NodeId(UInt64(i))
            scene.set(id, Props.OPACITY, 1)
            scene.set(id, Props.UNIFORM_SCALE, 1)
            scene.set(id, Props.OFFSET, .zero)
        }
        scene.set(faded, Props.OPACITY, 0.4)
        scene.set(scroll, Props.SCROLL, Vec2(0, 120))
        _ = scene.frameAt(4)
        _ = scene.frameAt(4.1)
        let peak = scene.hotTracks.capacity
        #expect(peak >= 202)
        scene.shrinkToLive()
        let slot = try #require(scene.slot(scroll))
        let track = try #require(scene.store.trackId(scroll, Props.SCROLL))
        #expect(scene.hotTracks[scene.nodes[slot].hotSlot][Int(Props.SCROLL.id.rawValue)] == track)
        #expect(scene.store.get(scroll, Props.SCROLL) == Vec2(0, 120))
        #expect(scene.store.get(faded, Props.OPACITY) == 0.4)
        #expect(scene.hotTracks.capacity < peak)
        scene.unmount(scroll)
        scene.shrinkToLive()
        #expect(scene.store.trackId(scroll, Props.SCROLL) == nil)
    }
}

import Testing
@testable import RuneMotion

@Suite("Immediate scene properties")
struct SceneSnapTests {
    @Test func matchingDestinationCanStillCancelRunningMotion() {
        let id = NodeId(81)
        var scene = Scene()
        scene.insert(id, NodeSpec(MotionRect.fromXYWH(4, 3, 72, 64)), .initial)
        _ = scene.frameAt(0)
        scene.animate(id, Props.OFFSET, to: Vec2(30, 12), spring: Spring(duration: 0.5))
        scene.animate(id, Props.OPACITY, to: 0.3, spring: Spring(duration: 0.5))
        _ = scene.frameAt(0.02)
        // A non-landing commit normally keeps same-target motion alive.
        scene.keepFlights(true)
        scene.set(id, Props.OFFSET, Vec2(30, 12))
        #expect(scene.store.isAnimating(id, Props.OFFSET))
        scene.snap(id, Props.OFFSET, Vec2(30, 12))
        #expect(!scene.store.isAnimating(id, Props.OFFSET))
        #expect(scene.store.isAnimating(id, Props.OPACITY))
        #expect(scene.get(id, Props.OFFSET) == Vec2(30, 12))
        _ = scene.frameAt(0.03)
        #expect(scene.get(id, Props.OFFSET) == Vec2(30, 12))
        scene.snap(id, Props.OPACITY, 0.3)
        #expect(scene.store.activeLen == 0 && scene.get(id, Props.OPACITY) == 0.3)
    }

    @Test func missingNodesAndUnchangedBaseDoNotAllocateTracks() {
        let id = NodeId(82)
        var scene = Scene()
        scene.snap(id, Props.OPACITY, 0.4)
        #expect(scene.store.trackLen == 0)
        scene.insert(id, NodeSpec(MotionRect.fromXYWH(0, 0, 100, 60)), .initial)
        let old = scene.store.trackLen
        scene.snap(id, Props.OPACITY, 1)
        scene.snap(id, Props.OFFSET, .zero)
        #expect(scene.store.trackLen == old)
    }
}

extension SceneSnapTests {
    @Test(arguments: [false, true])
    func frameCompletionFiresOnceAfterAllEdges(lead: Bool) {
        for (x, y, expected) in [(41 as UInt64, 42 as UInt64, 42 as UInt64), (43, 0, 43)] {
            let id = NodeId(143)
            var scene = Scene()
            scene.insert(id, NodeSpec(MotionRect.fromXYWH(0, 0, 20, 30)), .initial)
            _ = scene.frameAt(0)
            var layout = LayoutAnim(spring: Spring(duration: 0.15))
            if lead { layout = layout.lead(Spring(duration: 0.2), Spring(duration: 0.3)) }
            layout.x = layout.x.completion(x)
            layout.y = layout.y.completion(y)
            scene.setFrame(id, .fromXYWH(12, 17, 25, 40), layout)
            var events = [MotionEvent]()
            for t in [0.01, 0.02, 0.3, 1.2, 2.8] {
                events += scene.frameAt(t).events.filter { event in
                    if case .completed = event { return true }
                    return false
                }
            }
            #expect(events == [.completed(token: expected, node: id, prop: Props.FRAME.id, finished: true)])
        }
    }
}

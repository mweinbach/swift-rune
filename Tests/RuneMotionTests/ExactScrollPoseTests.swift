import Testing
@testable import RuneMotion

@Suite("Precise motion scene queries")
struct ExactScrollPoseTests {
    @Test func exactScrollAndRestAgreeWithIndividualQueries() throws {
        var scene = Scene()
        scene.setPixelScale(1.5)
        let parent = NodeId(1), child = NodeId(2), anchored = NodeId(3), missing = NodeId(999)
        let anchor = Vec2(0.2, 0.8)
        scene.insert(parent, NodeSpec(.fromXYWH(1.25, 3.125, 240, 200)), .initial)
        scene.insert(child, NodeSpec(.fromXYWH(4, 12.3333, 80, 24)).parent(parent), .initial)
        let spec = NodeSpec(.fromXYWH(4, 48.6667, 80, 24)).parent(parent).transition(
            .asymmetric(insertion: .scale(0.92, anchor: anchor),
                        removal: .scale(0.95, anchor: Vec2(0.9, 0.1))))
        scene.insert(anchored, spec, .initial)
        for id in [parent, child, anchored, missing] {
            #expect(scene.exactScrollPose(id) == nil)
            #expect(scene.exactRestWithYF64(id) == nil)
        }
        _ = scene.frameAt(0)
        for id in [parent, child, anchored] {
            let pose = try #require(scene.exactScrollPose(id))
            #expect(pose.0 == scene.exactRect(id))
            #expect(pose.1.bitPattern == scene.exactYF64(id)?.bitPattern)
            #expect(pose.2 == scene.anchorFrac(id)?.y)
            #expect(scene.exactRestWithYF64(id) == nil)
        }
        #expect(scene.exactScrollPose(child)?.2 == 0.5)
        #expect(scene.exactScrollPose(anchored)?.2 == anchor.y)
        scene.animate(anchored, Props.OFFSET, to: Vec2(0, 33.3333), spring: .init(duration: 0.3, bounce: 0))
        _ = scene.frameAt(1 / 60)
        let rest = try #require(scene.exactRestWithYF64(anchored))
        #expect(rest.0 == scene.exactRest(anchored))
        #expect(rest.1.bitPattern == scene.exactRestYF64(anchored)?.bitPattern)
        scene.shrinkToLive()
        let pose = try #require(scene.exactScrollPose(anchored))
        #expect(pose.0 == scene.exactRect(anchored))
        #expect(pose.1.bitPattern == scene.exactYF64(anchored)?.bitPattern)
        #expect(pose.2 == anchor.y)
        scene.unmount(anchored)
        #expect(scene.exactScrollPose(anchored) == nil)
        #expect(scene.exactRestWithYF64(anchored) == nil)
    }
}

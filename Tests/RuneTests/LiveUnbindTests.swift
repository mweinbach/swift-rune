import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Live motion cancellation")
struct LiveUnbindTests {
    private let viewport = Vec2(400, 300)
    private let spring = Spring(duration: 0.45, bounce: 0)
    private let dt = 1.0 / 120.0

    @Test func removingOffsetAndScaleRestoresTheAuthoredCard() throws {
        let offset = Live(Vec2(120, 160))
        let scale = Live<Float>(0.25)
        let rt = Runtime(state: true, viewport: viewport) { [spring] bound, _ in
            var card: El<Bool> = el().key("card").absolute(x: 20, y: 30).size(200, 100).bg(.white)
            if bound {
                card = card.origin(0, 0).liveOffset(offset.smooth(spring)).liveScale(scale.smooth(spring))
            }
            return el().size(400, 300).child(card)
        }
        _ = rt.renderFrame(at: 0)
        offset.set(.zero)
        scale.set(1)
        _ = rt.renderFrame(at: dt)
        _ = rt.renderFrame(at: dt * 2)
        #expect(rt.liveStore.activeLen == 2)
        rt.update(at: dt * 3) { bound, _ in bound = false }
        _ = rt.renderFrame(at: dt * 3)
        #expect(rt.liveStore.activeLen == 0)
        let card = try #require(rt.element(byKey: "card"))
        #expect(card.rect == [20, 30, 200, 100])
        let node = try #require(rt.flatNodes.first { $0.key == "card" })
        #expect(rt.scene.get(node.nodeId, Props.OFFSET) == .zero)
        #expect(rt.scene.get(node.nodeId, Props.UNIFORM_SCALE) == 1)
    }

    @Test func pivotChangeLandsRetainedLiveTrajectories() throws {
        let offset = Live(Vec2(80, 90))
        let scale = Live<Float>(0.3)
        let rt = Runtime(state: true, viewport: viewport) { [spring] topLeft, _ in
            el().size(400, 300).child(
                el().key("card").absolute(x: 20, y: 30).size(200, 100).bg(.white)
                    .origin(topLeft ? 0 : 0.5, topLeft ? 0 : 0.5)
                    .liveOffset(offset.smooth(spring)).liveScale(scale.smooth(spring))
            )
        }
        _ = rt.frame(at: 0)
        offset.set(.zero)
        scale.set(1)
        _ = rt.frame(at: dt)
        _ = rt.frame(at: dt * 2)
        #expect(rt.liveStore.activeLen == 2)
        rt.update(at: dt * 3) { topLeft, _ in topLeft = false }
        _ = rt.frame(at: dt * 3)
        #expect(rt.liveStore.activeLen == 0)
        let card = try #require(rt.element(byKey: "card"))
        #expect(card.rect == [20, 30, 200, 100])
        scale.set(0.5)
        _ = rt.frame(at: dt * 4)
        #expect(rt.liveStore.activeLen == 1)
    }

    @Test func newStaticScaleStartsAfterCancellingOldPivot() throws {
        let rt = Runtime(state: false, viewport: viewport) { [spring] scaled, _ in
            el().size(400, 300).child(
                el().key("card").absolute(x: 50, y: 50).size(120, 80).bg(.white)
                    .origin(scaled ? 0.5 : 0, scaled ? 0.5 : 0)
                    .scale(scaled ? 0.8 : 1).scaleMotion(spring)
            )
        }
        _ = rt.frame(at: 0)
        rt.update(at: dt) { scaled, _ in scaled = true }
        _ = rt.frame(at: dt)
        let node = try #require(rt.flatNodes.first { $0.key == "card" })
        #expect(rt.scene.store.isAnimating(node.nodeId, Props.SCALE))
        #expect(rt.scene.store.target(node.nodeId, Props.SCALE) == Vec2(0.8, 0.8))
    }

    @Test(arguments: [false, true])
    func opacityAndRotationSpringThenUnbindWithoutStaleLayers(group: Bool) throws {
        let opacity = Live<Float>(0.1)
        let rotation = Live<Float>(1.5)
        let rt = Runtime(state: true, viewport: viewport) { [spring] bound, _ in
            var card: El<Bool> = el().key("card").absolute(x: 20, y: 30).size(120, 100).bg(.white)
            if group { card = card.child(el().size(30, 20).bg(.black)) }
            if bound { card = card.liveOpacity(opacity.smooth(spring)).liveRotation(rotation.smooth(spring)) }
            return el().size(400, 300).child(card)
        }
        _ = rt.renderFrame(at: 0)
        opacity.set(1)
        rotation.set(0)
        _ = rt.renderFrame(at: dt)
        let moving = rt.renderFrame(at: dt * 2)
        #expect(rt.liveStore.activeLen == 2)
        let node = try #require(rt.flatNodes.first { $0.key == "card" })
        let opacityTrack = Runtime<Bool>.LiveKey(path: node.path, target: .opacity).id
        let rotationTrack = Runtime<Bool>.LiveKey(path: node.path, target: .rotation).id
        #expect(rt.liveStore.isAnimating(opacityTrack, Props.OPACITY))
        #expect(rt.liveStore.isAnimating(rotationTrack, Props.ROTATE))
        let during = try #require(rt.element(byKey: "card"))
        #expect(during.opacity > 0.1 && during.opacity < 1)
        let turn = try #require(rt.presentedPose("card")?.rotation)
        #expect(turn > 0 && turn < 1.5)
        if group {
            #expect(moving.instances.contains { $0.params.y == KIND_LAYER && $0.border.y == turn })
        } else {
            // A plain rotating box turns the geometry directly. Its segment
            // endpoints follow the same spring as the presented hit transform.
            let bar = try #require(moving.instances.first { $0.params.y == KIND_SEGMENT })
            #expect(bar.radii.w > bar.radii.y)
            #expect(bar.fill.w == during.opacity)
            #expect(!moving.instances.contains { $0.params.y == KIND_LAYER })
        }
        rt.update(at: dt * 3) { bound, _ in bound = false }
        let landed = rt.renderFrame(at: dt * 3)
        #expect(rt.liveStore.activeLen == 0)
        #expect(!landed.instances.contains { $0.params.y == KIND_LAYER || $0.params.y == KIND_SEGMENT })
        #expect(rt.element(byKey: "card")?.opacity == 1)
        #expect(rt.presentedPose("card")?.rotation == 0)
        #expect(rt.scene.get(node.nodeId, Props.OPACITY) == 1)
        #expect(rt.scene.get(node.nodeId, Props.ROTATE) == 0)
    }

    @Test func liveSnapToTheSameTargetCancelsOnlyItsOwnSpring() {
        let opacity = Live<Float>(0.2)
        let rotation = Live<Float>(0.9)
        let rt = Runtime(state: (), viewport: viewport) { [spring] _, _ in
            el().key("card").size(120, 80).bg(.white)
                .liveOpacity(opacity.smooth(spring)).liveRotation(rotation.smooth(spring))
        }
        _ = rt.renderFrame(at: 0)
        opacity.set(1)
        rotation.set(0)
        _ = rt.renderFrame(at: dt)
        #expect(rt.liveStore.activeLen == 2)
        opacity.snap(1)
        _ = rt.renderFrame(at: dt * 2)
        #expect(rt.liveStore.activeLen == 1)
        #expect(rt.element(byKey: "card")?.opacity == 1)
        rotation.snap(0)
        let frame = rt.renderFrame(at: dt * 3)
        #expect(rt.liveStore.activeLen == 0)
        #expect(!frame.instances.contains { $0.params.y == KIND_LAYER })
    }

    @Test func reusedMemoWithNonDefaultOriginKeepsRunningSprings() {
        let offset = Live(Vec2(80, 90))
        let scale = Live<Float>(0.3)
        var builds = 0
        let rt = Runtime(state: 0, viewport: viewport) { [spring] tick, _ in
            el().size(400, 300).children([
                el().size(Float(tick+1), 2),
                memo("card", deps: 0) {
                    builds += 1
                    return el().size(120, 80).bg(.white).origin(0, 0)
                        .liveOffset(offset.smooth(spring)).liveScale(scale.smooth(spring))
                },
            ])
        }
        _ = rt.renderFrame(at: 0)
        offset.set(.zero)
        scale.set(1)
        _ = rt.renderFrame(at: dt)
        rt.update(at: dt * 2) { tick, _ in tick += 1 }
        _ = rt.renderFrame(at: dt * 2)
        #expect(builds == 1)
        #expect(rt.liveStore.activeLen == 2)
    }
}

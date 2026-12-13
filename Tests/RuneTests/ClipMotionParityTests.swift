import Testing
import RuneMotion
@testable import Rune

@Suite("Motion-dependent edge fades")
struct ClipMotionParityTests {
    @Test(arguments: [false, true])
    func descendantOffsetControlsOnlySoftRamps(native: Bool) throws {
        let runtime = Runtime<Bool>(state: false, viewport: Vec2(72, 72)) { moving, _ in
            col().key("clip").size(72, 72).clipFadeXLinear(12, 0).clipFadeWhileMoving().child(
                el().key("tile").size(72, 30).bg(.white).offset(0, moving ? 24 : 0)
                    .offsetMotion(Anim(curve: .linear(0.4))))
        }
        func faded(_ time: Double) -> Bool {
            if native {
                // Native packets pack the edge widths into x/y and origin offsets into z.
                return runtime.renderFrame(at: time).instances.contains { unpackFade($0.fade).width.x == -12 * runtime.pixelScale }
            }
            return runtime.frame(at: time).primitives.contains { $0.fade.z != 0 }
        }
        #expect(!faded(0))
        let clip = try #require(runtime.flatNodes.first(where: { $0.el.keyId == "clip" }))
        #expect(clip.el.clipFadeOnlyWhileMoving)
        #expect(clip.el.clipAxes == .x)
        #expect(!runtime.clipFadeActive(clip.nodeId))
        runtime.update(at: 0.1) { moving, _ in moving = true }
        _ = faded(0.1)
        #expect(faded(0.25))
        #expect(runtime.clipFadeActive(clip.nodeId))
        for i in 6...22 { _ = faded(Double(i) / 20) }
        #expect(!faded(1.2))
        #expect(!runtime.clipFadeActive(clip.nodeId))
    }

    @Test func excludesOwnerAndNeighborAnimations() throws {
        let runtime = Runtime<Bool>(state: false, viewport: Vec2(200, 200)) { moved, _ in
            let y: Float = moved ? 24 : 0
            func tile(_ key: String) -> El<Bool> {
                col().key(key).size(80, 80).offset(0, y).offsetMotion(Anim(curve: .linear(0.6)))
                    .child(el().size(80, 80).bg(.white))
            }
            return col().children([
                tile("owner").clipFade(left: 10).clipFadeWhileMoving(),
                tile("other").clipFade(left: 10)
            ])
        }
        _ = runtime.frame(at: 0)
        runtime.update(at: 0.1) { moving, _ in moving = true }
        _ = runtime.frame(at: 0.1)
        _ = runtime.frame(at: 0.2)
        let owner = try #require(runtime.flatNodes.first(where: { $0.el.keyId == "owner" }))
        let other = try #require(runtime.flatNodes.first(where: { $0.el.keyId == "other" }))
        #expect(runtime.scene.store.isAnimating(owner.nodeId, Props.OFFSET))
        #expect(!runtime.clipFadeActive(owner.nodeId))
        #expect(runtime.clipFadeActive(other.nodeId))
    }
}

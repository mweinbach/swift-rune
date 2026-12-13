import Testing
@testable import Rune
import RuneMotion

@Suite("Presentation during keyed replacement")
struct PresentedIdentityTests {
    @Test(arguments: [false, true])
    func liveKeyWinsWhileOutgoingPathRemainsQueryable(native: Bool) throws {
        let rt = Runtime(state: false, viewport: Vec2(260, 90)) { right, _ in
            let item: El<Bool> = el().key("u").size(60, 40).fill(.white).rotate(right ? 0.5 : 0)
            let left: El<Bool> = el().key("left").size(120, 40)
            let next: El<Bool> = el().key("right").size(120, 40)
            return row().size(240, 80).child(right ? left : left.child(item)).child(right ? next.child(item) : next)
        }
        func frame(_ time: Double) {
            if native { _ = rt.renderFrame(at: time) } else { _ = rt.frame(at: time) }
        }
        frame(0)
        rt.update(at: 0.01) { state, tx in
            state = true
            tx.animated()
        }
        frame(0.016)
        frame(0.05)
        func check() throws {
            let current = try #require(rt.presented("u"))
            let incoming = try #require(rt.presented("right/u"))
            let outgoing = try #require(rt.presented("left/u"))
            #expect(incoming.rect[0] > 100)
            #expect(outgoing.rect[0] < 10)
            #expect(current.rect == incoming.rect)
            #expect(current.opacity == incoming.opacity)
            let pose = try #require(rt.presentedPose("u"))
            let live = try #require(rt.presentedPose("right/u"))
            let exit = try #require(rt.presentedPose("left/u"))
            #expect(pose.rotation == live.rotation)
            #expect(live.rotation != exit.rotation)
        }
        try check()
        #expect(rt.elements().filter { $0.key == "u" }.count == 2)
        _ = rt.motionElements()
        try check()

        rt.releaseHidden()
        #expect(rt.presented("u") == nil)
        #expect(rt.presentedPose("u") == nil)
        #expect(rt.motionElements().isEmpty)
        frame(3)
        #expect(rt.presented("right/u") != nil)
        #expect(rt.presented("left/u") == nil)
    }
}

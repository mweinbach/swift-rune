// rune/src/runtime/paint/pixel_snap/rigid_wheel_tests.rs
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Wheel snapping in a virtual growth stack")
struct RigidWheelVirtualTests {
    @Test(arguments: [false, true])
    func fractionalNotchesLeaveNoPhantomGlide(_ copies: Bool) throws {
        let rt = Runtime(state: (), viewport: Vec2(300, 300), pixelScale: 1) { _, _ in
            let list: El<Void> = col().key("list").wFull().growth()
                .virtualRows(count: 200, estimatedRowHeight: 24, key: { _, i in "vr-\(i)" }) { _, i in
                    row().key("vr-\(i)").size(280, 24)
                        .bg(Color.white.alpha(i.isMultiple(of: 2) ? 0.35 : 0.45))
                        .child(el().key("dot-\(i)").size(8, 8).bg(.white))
                        .child(text("Row \(i)"))
                }
            return col().key("scroll").sizeFull().scrollY(stickBottom: false).child(list)
        }
        rt.setSystemReducedMotion(false)
        rt.setWheelGlide(false)
        rt.setPaintKeepStrict(true)
        rt.setPaintKeepCopies(copies)
        _ = rt.renderFrame(at: 0)
        rt.pointerMove(to: Vec2(150, 150), at: 0)
        for _ in 0..<4 {
            _ = rt.renderFrame(at: rt.currentTime + 1 / 60)
            if !rt.isAnimating && !rt.hasPendingCommit { break }
        }
        let scroll = try #require(rt.flatNodes.first(where: { $0.key == "scroll" })?.nodeId)
        let list = try #require(rt.flatNodes.first(where: { $0.key == "list" })?.nodeId)
        var nonEntering = 0
        for step in 0..<10 {
            let previous = try #require(rt.virtualLists.values.first?.lastMountedRange)
            let notch: Float = step < 2 ? -400 / 3 : step == 2 ? -10 / 3 : -11 / 3
            rt.wheel(WheelEvent(dy: notch, notch: true), at: Vec2(150, 150), now: rt.currentTime)
            _ = rt.renderFrame(at: rt.currentTime + 1 / 60)
            #expect(!rt.pixelSnapGlides.isEasing)
            #expect(!rt.pixelSnapGlides.hasActiveRigid(scroll))
            #expect(!rt.pixelSnapGlides.hasActiveRigid(list))
            #expect(rt.paintKeepMismatches == 0)
            if step >= 2, rt.virtualLists.values.first?.lastMountedRange == previous {
                nonEntering += 1
                #expect(!rt.isAnimating)
                #expect(rt.paintKeepLastKept * 100 >= rt.flatNodes.count * 75)
            }
        }
        #expect(nonEntering >= 6)
    }
}

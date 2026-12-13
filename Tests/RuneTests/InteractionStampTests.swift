import RuneMotion
import Testing
@testable import Rune

@MainActor @Suite
struct InteractionStampTests {
    private func paint<S>(_ rt: Runtime<S>, _ native: Bool, _ t: Double) {
        if native { _ = rt.renderFrame(at: t) } else { _ = rt.frame(at: t) }
    }

    @Test
    func nilStampAndOptionalFlagsUseOneSlot() {
        #expect(MemoryLayout<InteractionStamp>.size == 80)
        #expect(MemoryLayout<InteractionStamp>.stride == 80)
        let rt = Runtime(state: (), viewport: Vec2(200, 80)) { _, _ in el().sizeFull() }
        let none = rt.interactionStamp()
        #expect(none.flags != 0)
        rt.pointerPosition = Vec2.zero
        let zero = rt.interactionStamp()
        #expect(zero != none)
        rt.pointerPosition.x = -Float.zero
        #expect(rt.interactionStamp() != zero)
        rt.pressedPath = "/@a"
        let pressing = rt.interactionStamp()
        #expect(pressing.captured != 0 && pressing.captured == pressing.hoverCaptured)
        rt.activatedOnPointerDown = true
        let triggered = rt.interactionStamp()
        #expect(triggered.captured == pressing.captured)
        #expect(triggered.hoverCaptured == 0)
        rt.inputMachines.secondaryCapture = .held(path: "/@b", link: nil, left: false)
        let secondary = rt.interactionStamp()
        #expect(secondary.hoverCaptured != 0 && secondary.hoverCaptured != secondary.captured)
        rt.inputMachines.secondaryCapture = .held(path: "/@b", link: nil, left: true)
        #expect(rt.interactionStamp() != secondary)
    }

    @Test(arguments: [false, true])
    func inkAndDecorativeRotationReuseTheSameSnapshot(native: Bool) throws {
        let fill = Live(Color.white)
        let opacity = Live<Float>(0.5)
        let badgeAlpha = Live<Float>(0.6)
        let shift = Live(Vec2.zero)
        let angle = Live<Float>(0)
        let rt = Runtime(state: false, viewport: Vec2(240, 200)) { swap, _ in
            let target: El<Bool> = el().key("target").size(100, 40).absolute(x: 10, y: 10)
                .paintOrder(swap ? 1 : 2).hit().liveOpacity(opacity).liveFill(fill).liveOffset(shift)
                .child(el().key("badge").absolute(x: 4, y: 4).size(30, 22).liveOpacity(badgeAlpha))
            return el().size(240, 200)
                .child(el().key("below").size(100, 40).absolute(x: 10, y: 10).hit().paintOrder(swap ? 2 : 1))
                .child(target)
                .child(el().size(20, 20).absolute(x: 150, y: 10).bg(.white).liveRotation(angle))
        }
        paint(rt, native, 0)
        rt.pointerMove(to: Vec2(25, 25), at: 0.01)
        paint(rt, native, 0.02)
        let first = try #require(rt.hoverSnapshot())
        #expect(first.key == "badge")
        let recomputes = rt.hoverCache.recomputes
        let hits = rt.interactionFrame.hitGen
        let passes = rt.interactionFrame.passes
        fill.set(.black)
        opacity.set(0.9)
        badgeAlpha.set(0.85)
        angle.set(1.25)
        paint(rt, native, 0.04)
        #expect(rt.interactionFrame.hitGen == hits)
        #expect(rt.interactionFrame.passes == passes)
        #expect(rt.hoverSnapshot() === first)
        #expect(rt.hoverCache.recomputes == recomputes)
        badgeAlpha.set(0)
        paint(rt, native, 0.06)
        #expect(rt.interactionFrame.hitGen != hits)
        #expect(rt.hoverSnapshot()?.key == "target")
        #expect(rt.hoverCache.recomputes == recomputes + 1)
        shift.set(Vec2(130, 0))
        paint(rt, native, 0.08)
        #expect(rt.hoverSnapshot()?.key == "below")
        shift.set(.zero)
        paint(rt, native, 0.10)
        #expect(rt.hoverSnapshot()?.key == "target")
        rt.update(at: 0.12) { swap, tx in swap = true; tx.instant() }
        paint(rt, native, 0.13)
        #expect(rt.hoverSnapshot()?.key == "below")
    }

    @Test(arguments: [false, true])
    func movingDocumentOutsideTitlebarPreservesDragRegions(native: Bool) {
        let shift = Live(Vec2.zero)
        let rt = Runtime(state: (), viewport: Vec2(280, 200)) { _, _ in
            el().size(280, 200)
                .child(el().absolute(x: 0, y: 0).size(280, 30).windowDrag())
                .child(el().key("row").absolute(x: 5, y: 55).size(250, 20).hit().liveOffset(shift))
        }
        paint(rt, native, 0)
        let mask = rt.interactionFrame.dragHitGen
        rt.pointerMove(to: Vec2(20, 60), at: 0.01)
        #expect(rt.hoverSnapshot()?.key == "row")
        shift.set(Vec2(0, 40))
        paint(rt, native, 0.02)
        #expect(rt.hoverSnapshot() == nil)
        #expect(rt.interactionFrame.dragHitGen == mask)
        shift.set(Vec2(0, -45))
        paint(rt, native, 0.04)
        let covered = rt.interactionFrame.dragHitGen
        #expect(covered != mask)
        shift.set(.zero)
        paint(rt, native, 0.06)
        #expect(rt.interactionFrame.dragHitGen != covered)
    }

    @Test(arguments: [false, true])
    func textFillsRowsAndCaptureInvalidateWithoutACommit(native: Bool) {
        let rt = Runtime(state: (), viewport: Vec2(200, 80)) { _, _ in el().sizeFull().key("root").hit() }
        paint(rt, native, 0)
        rt.pointerMove(to: Vec2(10, 40), at: 0.01)
        let first = rt.hoverSnapshot()
        let commit = rt.commitCount
        let id = rt.flatNodes[0].nodeId
        let hits = rt.interactionFrame.hitGen
        rt.textRows[id] = (20, 50)
        rt.publishInteractionGeometry(rt.hitGeometryByPath)
        #expect(rt.interactionFrame.hitGen == hits + 1)
        let rows = rt.hoverSnapshot()
        #expect(rows !== first)
        rt.interactionFrame.textFillGen &+= 1
        rt.publishInteractionGeometry(rt.hitGeometryByPath)
        #expect(rt.interactionFrame.hitGen == hits + 2)
        #expect(rt.hoverSnapshot() !== rows)
        #expect(rt.commitCount == commit)
    }
}

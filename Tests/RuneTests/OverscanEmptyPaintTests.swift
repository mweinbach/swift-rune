import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Virtual overscan empty-span reuse")
struct OverscanEmptyPaintTests {
    @Test(arguments: [false, true])
    func scrollingAPaddedLabelBackIntoViewMatchesFreshRaster(_ copies: Bool) throws {
        let rt = Runtime(state: false, viewport: Vec2(230, 120), pixelScale: 1.25) { invert, _ in
            let list: El<Bool> = col().key("list").wFull().growth()
                .virtualRows(count: 80, estimatedRowHeight: 24, key: { _, i in "row-\(i)" }) { _, i in
                    row().key("row-\(i)").size(225, 24)
                        .bg(invert ? .white : .black)
                        .child(el().key("dot-\(i)").size(6, 8).bg(invert ? .black : .white))
                        .child(text("Label \(i)").key("label-\(i)").pt(3.5))
                }
            return col().key("viewport").sizeFull().scrollY(stickBottom: false).child(list)
        }
        rt.setWheelGlide(false)
        rt.setPaintKeepStrict(true)
        rt.setPaintKeepCopies(copies)
        func paint() {
            let now = rt.currentTime + 1 / 60
            let sample = rt.stepToFrameOutput(at: now)
            let draw = rt.buildRenderFrame(frameOut: sample, now: now, publishHitGeometry: true, fromMountedScene: true)
            let fresh = rt.buildRenderFrame(frameOut: sample, now: now, freshRaster: true)
            #expect(draw.instances == fresh.instances)
            #expect(draw.marks == fresh.marks)
            #expect(rt.paintKeepMismatches == 0)
        }
        for _ in 0..<9 { paint() }
        let before = try #require(rt.element(byKey: "label-0"))
        #expect(before.rect[1] < 24)
        for step: Float in [-3, -4, -110, -3, -4, 3, 4, 110, 4, 3] {
            rt.wheel(WheelEvent(dy: step, notch: true), at: Vec2(30, 48), now: rt.currentTime)
            paint()
            if step == -110 {
                let beyond = try #require(rt.element(byKey: "label-0"))
                #expect(beyond.rect[1] < -80)
                rt.update { flag, tx in flag.toggle(); tx.instant() }
                paint()
            }
        }
        let after = try #require(rt.element(byKey: "label-0"))
        #expect(after.rect[1] == before.rect[1])
    }
}

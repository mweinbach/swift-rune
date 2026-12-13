import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Retaining native box commands")
struct BoxCommandKeepTests {
    private func paint<State>(_ runtime: Runtime<State>, at now: Double, source: SourceLocation = #_sourceLocation) -> RenderFrame {
        let sample = runtime.stepToFrameOutput(at: now)
        let frame = runtime.buildRenderFrame(frameOut: sample, now: now, publishHitGeometry: true, fromMountedScene: true)
        let fresh = runtime.buildRenderFrame(frameOut: sample, now: now, freshRaster: true)
        let equal = frame.instances == fresh.instances
        #expect(equal, "replayed commands differ from a fresh paint", sourceLocation: source)
        #expect(frame.marks == fresh.marks, sourceLocation: source)
        #expect(runtime.paintKeepMismatches == 0, sourceLocation: source)
        return frame
    }

    @Test func shiftedDecorationsKeepTheirLocalBandsAndCurrentHitGeometry() throws {
        for scale: Float in [1, 1.25, 2] {
            let rt = Runtime(state: (), viewport: Vec2(200, 140), pixelScale: scale) { _, _ in
                col().key("viewport").sizeFull().scroll().child(
                    el().size(200, 500).shrink(0).child(
                        el().key("card").size(160, 80).absolute(x: 16, y: 40).focusable()
                            .bg(.white).border(1, .black)
                            .shadow(Shadow(x: 0, y: 2, blur: 4, color: .black))
                            .shadow(Shadow(x: 0, y: 0, blur: 2, color: .black, inset: true))
                    )
                )
            }
            rt.setWheelGlide(false)
            rt.setPaintKeepStrict(true)
            let initial = paint(rt, at: 0)
            let card = try #require(rt.flatNodes.first { $0.key == "card" })
            let y = try #require(rt.presentedRectByPath[card.path]?.top)
            #expect(!initial.instances.isEmpty && rt.paintKeepLastMisses > 0)
            for (i, delta) in [Float(-16), -20, -8, 12].enumerated() {
                let now = Double(i + 1) / 10
                rt.setPaintKeepCopies(i % 2 == 1)
                rt.wheel(WheelEvent(dy: delta), at: Vec2(80, 40), now: now - 0.01)
                let shifted = paint(rt, at: now)
                #expect(shifted.instances != initial.instances)
                #expect(rt.paintKeepLastKept > 0)
                #expect((rt.paintCommands?.boxes.shifted ?? 0) > 0)
            }
            let after = try #require(rt.presentedRectByPath[card.path]?.top)
            #expect(abs(after - (y - 32)) < 0.001)
        }
    }

    @Test func replayResplitsMultipleShadowsAtMovingClipEdges() throws {
        let rt = Runtime(state: (), viewport: Vec2(310, 230), pixelScale: 1.25) { _, _ in
            col().key("vp").sizeFull().scroll().child(
                el().size(300, 800).shrink(0).child(
                    el().key("caster").absolute(x: 8, y: 34).size(242, 160)
                        .bg(.white).rounded(7).border(2, .black)
                        .shadow(Shadow(x: 4, y: 1, blur: 5, color: .black))
                        .shadow(Shadow(x: 0, y: 3, blur: 0, color: .black))
                )
            )
        }
        rt.setWheelGlide(false)
        rt.setPaintKeepStrict(true)
        let initial = paint(rt, at: 0)
        var counts = Set([initial.instances.count])
        for (i, dy) in [Float(-44), -72, 60, 56, -116, 116].enumerated() {
            let now = Double(i + 1) / 10
            rt.setPaintKeepCopies(i.isMultiple(of: 2))
            rt.wheel(WheelEvent(dy: dy), at: Vec2(80, 40), now: now - 0.01)
            counts.insert(paint(rt, at: now).instances.count)
            #expect((rt.paintCommands?.boxes.shifted ?? 0) > 0)
        }
        #expect(counts.count >= 2)
    }

    @Test func retainedEmptyCardsRepaintAsSoonAsTheyEnterTheScrollClip() throws {
        let rt = Runtime(state: false, viewport: Vec2(180, 112), pixelScale: 1.5) { alternate, _ in
            var column: El<Bool> = col().key("viewport").sizeFull().scrollY()
            for index in 0..<24 {
                let fill: Color = alternate != index.isMultiple(of: 2) ? .white : .black
                column = column.child(el().wFull().h(28).shrink(0).clipRounded(4).key("card-\(index)")
                    .bg(fill).child(text("Label \(index)").color(fill == .white ? .black : .white)))
            }
            return column
        }
        rt.setSystemReducedMotion(true)
        rt.setWheelGlide(false)
        rt.setPaintKeepStrict(true)
        let initial = paint(rt, at: 0)
        let unchanged = paint(rt, at: 0.1)
        #expect(initial.instances == unchanged.instances)
        if PaintKeepSettings.process.enabled { #expect(rt.paintKeepLastKept >= 24) }
        rt.setPaintKeepCopies(true)
        for (step, delta) in [Float(-56), -154, -28, 28, 154, 56].enumerated() {
            let now = 0.2 + Double(step) / 10
            rt.wheel(WheelEvent(dy: delta), at: Vec2(64, 48), now: now - 0.01)
            _ = paint(rt, at: now)
            _ = paint(rt, at: now + 0.02)
            if PaintKeepSettings.process.enabled { #expect(rt.paintKeepLastKept >= 24) }
        }
        let card = try #require(rt.flatNodes.first { $0.key == "card-0" })
        #expect(rt.presentedRectByPath[card.path]?.top == 0)
        rt.update(at: 0.8) { flag, tx in flag = true; tx.instant() }
        let changed = paint(rt, at: 0.8)
        #expect(changed.instances != initial.instances)
    }

    @Test func rebuildingAndSkippingCommitsCannotResurrectAStaleBorder() {
        let rt = Runtime(state: 0, viewport: Vec2(140, 80)) { count, _ in
            el().key("box").size(120, 70).border(count >= 2 ? 3 : 1, .white)
                .linearGradient(top: .black, bottom: .white)
        }
        rt.setPaintKeepCopies(true)
        let first = paint(rt, at: 0)
        rt.update { $0 = 1; $1.instant() }
        let next = paint(rt, at: 0.1)
        #expect(rt.paintKeepLastKept == 1)
        #expect(next.instances == first.instances)
        rt.update { $0 = 2; $1.instant() }
        _ = rt.stepToFrameOutput(at: 0.2)
        rt.update { $0 = 3; $1.instant() }
        let changed = paint(rt, at: 0.3)
        #expect(rt.paintKeepLastKept == 0)
        #expect(changed.instances != first.instances)
        let repeated = paint(rt, at: 0.4)
        #expect(rt.paintKeepLastKept == 1)
        #expect(changed.instances == repeated.instances)
        rt.rest()
        #expect(rt.paintCommands == nil)
        #expect(paint(rt, at: 0.5).instances == repeated.instances)
        rt.releaseHidden()
        #expect(rt.paintCommands == nil)
    }
}

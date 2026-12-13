// crates/rune/src/runtime/paint/shift/contain_tests.rs
import RuneMotion
import Testing
@testable import Rune

@MainActor
@Suite("PaintKeep across contained panes")
struct PaintContainedPaneTests {
    @Test(arguments: [Float(1), 1.25, 1.5, 2], [false, true])
    func horizontalScrollMatchesFreshInstancesAndHits(_ scale: Float, _ selfOrigin: Bool) {
        func make(_ copies: Bool) -> Runtime<Void> {
            let r = Runtime(state: (), viewport: Vec2(400, 200), pixelScale: scale) { _, _ in
                // Borders exercise command reuse. Plain fills use Swift's
                // direct scroll-box path and have no stored command span.
                let child: El<Void> = el().key("child").absolute(x: 60, y: 20).size(40, 20)
                    .bg(.black).border(1, .white).hit()
                let pane: El<Void> = el().key("pane").absolute(x: 60, y: 20).size(200, 120)
                    .bg(.white).border(1, .black).child(child)
                let contained = selfOrigin ? pane.paintContainedSelf() : pane.paintContained(0.375, 0.25)
                return col().sizeFull().child(col().key("vp").size(400, 200).scrollX()
                    .child(el().size(700, 180).shrink(0).child(contained)))
            }
            r.setPaintKeepStrict(true)
            r.setPaintKeepCopies(copies)
            return r
        }
        let copy = make(true), strict = make(false), fresh = make(false)
        var translated = 0
        var original: [RenderInstance] = []
        for (step, x) in [Float(0), 1, 0, 8, 12, 8, 0].enumerated() {
            let time = Double(step) / 60
            if step > 0 {
                for runtime in [copy, strict, fresh] {
                    _ = runtime.updateIf(at: time) { _, tx in
                        tx.scrollToInstant("vp", x: x, y: 0)
                        return false
                    }
                }
            }
            fresh.paintCommands = nil
            let expected = fresh.renderFrame(at: time)
            if step == 0 { original = expected.instances }
            if x == 8 { #expect(expected.instances != original) }
            for runtime in [copy, strict] {
                let got = runtime.renderFrame(at: time)
                translated += runtime.paintCommands?.boxes.shifted ?? 0
                #expect(got.instances == expected.instances)
                #expect(got.marks == expected.marks)
                #expect(runtime.paintKeepMismatches == 0)
                #expect(runtime.lastElements.map(\.rect) == fresh.lastElements.map(\.rect))
                #expect(runtime.hitTestElement(at: Vec2(126 - x, 48))?.key ==
                        fresh.hitTestElement(at: Vec2(126 - x, 48))?.key)
            }
        }
        if PaintKeepSettings.process.enabled { #expect(translated > 0) }
    }

    @Test func halfQuantumOriginCrossingZeroResnapsChild() {
        func make(_ copies: Bool) -> Runtime<Void> {
            let runtime = Runtime<Void>(state: (), viewport: Vec2(400, 200), pixelScale: 1) { _, _ in
                let child: El<Void> = el().key("child").absolute(x: 60, y: 20).size(40, 20).bg(.black)
                let pane: El<Void> = el().key("pane").absolute(x: 60, y: 20).size(200, 120)
                    .bg(.white).paintContained(0.4921875, 0).child(child)
                return col().sizeFull().child(col().key("vp").size(400, 200).scrollX()
                    .child(el().size(700, 180).shrink(0).child(pane)))
            }
            runtime.setPaintKeepStrict(true)
            runtime.setPaintKeepCopies(copies)
            return runtime
        }
        let copy = make(true), fresh = make(false)
        // The rigid origin moves through zero from 31.5 to -32.5 quanta.
        // Ties away from zero make this child move two pixels, not one.
        for (step, x) in [Float(0), 1, 0].enumerated() {
            let time = Double(step) / 60
            if step != 0 {
                for runtime in [copy, fresh] {
                    _ = runtime.updateIf(at: time) { _, tx in
                        tx.scrollToInstant("vp", x: x, y: 0)
                        return false
                    }
                }
            }
            fresh.paintCommands = nil
            let expected = fresh.renderFrame(at: time)
            let actual = copy.renderFrame(at: time)
            let child = expected.instances.first { $0.rect.z == 40 && $0.rect.w == 20 }
            #expect(child?.rect.x == (x == 0 ? 121 : 119))
            #expect(actual.instances == expected.instances)
            #expect(copy.paintKeepMismatches == 0)
        }
    }

    @Test func expandingTheViewportRevealsPreviouslyClippedChildren() {
        func make() -> (Runtime<Void>, Live<Float>) {
            let width = Live<Float>(220)
            let runtime = Runtime<Void>(state: (), viewport: Vec2(460, 220), pixelScale: 1) { _, _ in
                let interior: El<Void> = el().key("interior").absolute(x: 20, y: 20).size(120, 140)
                    .bg(.black).paintContained(0.375, 0.25)
                let exposed: El<Void> = el().key("new").absolute(x: 110, y: 10).size(80, 24)
                    .bg(Color(r: 0.9, g: 0.5, b: 0.2)).hit()
                let clipped: El<Void> = el().key("pane").absolute(x: 160, y: 20).size(220, 140)
                    .bg(.white).paintContainedSelf()
                    .child(el().key("visible").absolute(x: 4, y: 10).size(40, 24).bg(.black))
                    .child(exposed)
                let content: El<Void> = el().size(600, 180).shrink(0).child(interior).child(clipped)
                return col().sizeFull().child(col().key("vp").liveWidth(width).h(200).scrollX().child(content))
            }
            runtime.setPaintKeepStrict(true)
            return (runtime, width)
        }
        let (copy, copyWidth) = make()
        let (fresh, freshWidth) = make()
        copy.setPaintKeepCopies(true)
        let at = Vec2(280, 36)
        for runtime in [copy, fresh] {
            _ = runtime.renderFrame(at: 0)
            #expect(runtime.hitTestElement(at: at)?.key != "new")
        }
        copyWidth.set(420)
        freshWidth.set(420)
        let now = 1.0 / 60
        for runtime in [copy, fresh] {
            _ = runtime.updateIf(at: now) { _, tx in
                tx.scrollToInstant("vp", x: 8, y: 0)
                return false
            }
        }
        fresh.paintCommands = nil
        let expected = fresh.renderFrame(at: now)
        let actual = copy.renderFrame(at: now)
        #expect(copy.hitTestElement(at: at)?.key == "new")
        #expect(copy.paintKeepMismatches == 0)
        #expect(actual.instances == expected.instances)
        #expect(actual.marks == expected.marks)
    }
}

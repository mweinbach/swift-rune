// crates/rune/src/runtime/motion/{loop_clock,tracks/loops}.rs
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Loop identity across commits")
struct LoopRemountTests {
    private func paint<S>(_ rt: Runtime<S>, _ native: Bool, _ time: Double) {
        if native { _ = rt.renderFrame(at: time) } else { _ = rt.frame(at: time) }
    }

    @Test("Display-none cools the mounted loop without changing its clock", arguments: [false, true])
    func retainPhase(native: Bool) throws {
        let rt = Runtime(state: false, viewport: Vec2(100, 100)) { hidden, _ in
            let bar: El<Bool> = el().key("bar").absolute(x: 10, y: 10).size(20, 10)
                .transition(.none).bg(.white).looping(.rotation(period: 1))
            return el().sizeFull().child(hidden ? bar.displayNone() : bar)
        }
        paint(rt, native, 0)
        let id = try #require(rt.flatNodes.first { $0.key == "bar" }?.nodeId)
        paint(rt, native, 0.25)
        rt.update(at: 0.25) { hidden, tx in hidden = true; tx.instant() }
        paint(rt, native, 0.25)
        #expect(rt.loopRuntime.tracks[id] != nil)
        #expect(!rt.isAnimating && rt.wakeDeadline() == nil)
        rt.update(at: 0.5) { hidden, tx in hidden = false; tx.instant() }
        paint(rt, native, 0.5)
        let track = try #require(rt.loopRuntime.tracks[id])
        let phase = track.phase(at: rt.scene.store.nodeTime(id))
        #expect(abs(phase - 0.5) < 1e-6)
        #expect(rt.isAnimating)
    }

    @Test("A played one-shot stays at rest when the same key becomes visible", arguments: [false, true])
    func finishedSequenceDoesNotReplay(native: Bool) throws {
        let rise = MotionSequence(frames: [
            Beat(at: 0).opacity(0).translate(0, 16), Beat(at: 0.2).easing(.linear)
        ])
        let rt = Runtime(state: false, viewport: Vec2(100, 100)) { hidden, _ in
            let card: El<Bool> = el().key("card").absolute(x: 10, y: 20).size(20, 10)
                .transition(.none).bg(.white).sequence(rise)
            return el().sizeFull().child(hidden ? card.displayNone() : card)
        }
        paint(rt, native, 0)
        paint(rt, native, 0.5)
        #expect(!rt.isAnimating)
        rt.update(at: 0.5) { hidden, tx in hidden = true; tx.instant() }
        paint(rt, native, 0.5)
        rt.update(at: 1) { hidden, tx in hidden = false; tx.instant() }
        paint(rt, native, 1)
        let card = try #require(rt.element(byKey: "card"))
        #expect(card.rect == [10, 20, 20, 10])
        #expect(card.opacity == 1)
        #expect(!rt.isAnimating)
    }

    @Test("Changing a slide count must not reset a non-slide loop", arguments: [false, true])
    func ignoreSlideCountForRotation(native: Bool) throws {
        let rt = Runtime(state: UInt32(2), viewport: Vec2(100, 100)) { count, _ in
            el().sizeFull().child(el().key("spin").size(20, 10).bg(.white)
                .looping(.rotation(period: 1)).loopTimes(count))
        }
        paint(rt, native, 0)
        paint(rt, native, 0.25)
        rt.update(at: 0.25) { count, _ in count += 1 }
        paint(rt, native, 0.25)
        let id = try #require(rt.flatNodes.first { $0.key == "spin" }?.nodeId)
        let track = try #require(rt.loopRuntime.tracks[id])
        #expect(track.times == nil)
        #expect(abs(track.phase(at: rt.scene.store.nodeTime(id)) - 0.25) < 1e-6)
    }

    @Test("Switching from a slide to a stationary sequence releases only the slide offset", arguments: [false, true])
    func slideToStationarySequence(native: Bool) throws {
        let fade = MotionSequence(frames: [Beat(at: 0).opacity(0.5), Beat(at: 0.25)])
        let rt = Runtime(state: false, viewport: Vec2(220, 120)) { fading, _ in
            let bar: El<Bool> = el().key("bar").absolute(x: 10, y: 20).size(100, 10)
                .offset(4, 2).bg(.white)
            return el().sizeFull().child(fading ? bar.sequence(fade)
                : bar.looping(.slide(period: 1, from: .zero, to: Vec2(1, 0))))
        }
        paint(rt, native, 0)
        paint(rt, native, 0.5)
        #expect(rt.element(byKey: "bar")?.rect[0] == 64)
        rt.update(at: 0.5) { fading, _ in fading = true }
        paint(rt, native, 0.5)
        #expect(rt.element(byKey: "bar")?.rect == [14, 22, 100, 10])
        paint(rt, native, 0.8)
        #expect(!rt.isAnimating)
    }
}

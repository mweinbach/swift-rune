// crates/rune/src/runtime/motion/{tracks_tests,tracks/loops}.rs
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Sequence translation and rotation")
struct MovingSequenceRuntimeTests {
    private static let rise = MotionSequence(frames: [
        Beat(at: 0).opacity(0).translate(0, 4).rotate(-0.4),
        Beat(at: 0.2).easing(.linear)
    ])
    private static let lift = MotionSequence(frames: [
        Beat(at: 0), Beat(at: 0.2).translate(0, -3).rotate(0.2).easing(.linear)
    ])
    private static let sway = MotionSequence(frames: [
        Beat(at: 0), Beat(at: 0.25).translate(6, 0).rotate(0.3).easing(.linear),
        Beat(at: 0.5).easing(.linear)
    ]).repeating()
    private static let flourish = MotionSequence(frames: [
        Beat(at: 0).translate(-6, 2).rotate(-0.4),
        Beat(at: 0.2).translate(10, -4).rotate(.pi).easing(.linear)
    ]).release()

    private struct State {
        var x: Float = 0
        var rotation: Float = 0
        var tick = 0
        var play = 0
        var on = true
    }

    private func make(_ state: State = State(), _ view: @escaping (State) -> El<State>) -> Runtime<State> {
        Runtime(state: state, viewport: Vec2(300, 300), pixelScale: 1) { state, _ in
            el().sizeFull().child(view(state))
        }
    }

    private func paint(_ rt: Runtime<State>, _ t: Double, _ native: Bool) {
        if native { _ = rt.renderFrame(at: t) } else { _ = rt.frame(at: t) }
    }

    private func check(
        _ rt: Runtime<State>, _ key: String, _ x: Float, _ y: Float, _ rotation: Float,
        source: SourceLocation = #_sourceLocation
    ) throws {
        let element = try #require(rt.element(byKey: key), sourceLocation: source)
        let pose = try #require(rt.presentedPose(key), sourceLocation: source)
        let rect = element.rect
        let center = Vec2(rect[0] + rect[2] * 0.5, rect[1] + rect[3] * 0.5)
        #expect(abs(center.x - x) < 0.05, "\(key) center \(center)", sourceLocation: source)
        #expect(abs(center.y - y) < 0.05, "\(key) center \(center)", sourceLocation: source)
        #expect(abs(pose.rotation - rotation) < 0.0001, "\(key) turn \(pose.rotation)", sourceLocation: source)
    }

    @Test(arguments: [false, true])
    func firstBeatMidpointRestAndReducedMotion(native: Bool) throws {
        for reduced in [false, true] {
            let rt = make { _ in
                el().key("row").absolute(x: 100, y: 100).size(100, 20).bg(.white)
                    .offset(2, 0).sequence(Self.rise)
            }
            if reduced { rt.setSystemReducedMotion(true) }
            paint(rt, 0, native)
            if !reduced {
                try check(rt, "row", 152, 114, -0.4)
                #expect(rt.isAnimating)
                paint(rt, 0.1, native)
                try check(rt, "row", 152, 112, -0.2)
                paint(rt, 0.5, native)
            }
            try check(rt, "row", 152, 110, 0)
            #expect(rt.element(byKey: "row")?.rect == [102, 100, 100, 20])
            #expect(!rt.isAnimating)
        }
    }

    @Test(arguments: [false, true])
    func liveBindingsOwnTheirChannelsAndAuthoredMotionResumesAfterPlay(native: Bool) throws {
        let pan = Live<Vec2>(.zero), angle = Live<Float>(0.3)
        let rt = make { state in
            el().sizeFull().child(el().key("turned").absolute(x: 100, y: 100).size(100, 20)
                .bg(.white).rotate(state.rotation).rotateMotion(Anim<Float>(curve: .linear(0.2)))
                .sequence(Self.rise))
                .child(el().key("bound").absolute(x: 100, y: 200).size(100, 20).bg(.white)
                    .liveOffset(pan.binding).liveRotation(angle).sequence(Self.rise))
        }
        paint(rt, 0, native)
        try check(rt, "bound", 150, 210, 0.3)
        pan.set(Vec2(5, 0))
        paint(rt, 0.1, native)
        try check(rt, "bound", 155, 210, 0.3)
        try check(rt, "turned", 150, 112, -0.2)
        paint(rt, 0.65, native)
        #expect(!rt.isAnimating)
        rt.update(at: 0.65) { state, _ in state.rotation = 0.5 }
        paint(rt, 0.65, native)
        paint(rt, 0.75, native)
        try check(rt, "turned", 150, 110, 0.25)
        paint(rt, 1.4, native)
        try check(rt, "turned", 150, 110, 0.5)
        try check(rt, "bound", 155, 210, 0.3)
        #expect(!rt.isAnimating)
    }

    @Test(arguments: [false, true])
    func finalLiftSurvivesRebuildWithoutRestarting(native: Bool) throws {
        let rt = make { _ in
            el().key("card").absolute(x: 100, y: 100).size(20, 20).bg(.white).sequence(Self.lift)
        }
        paint(rt, 0, native)
        paint(rt, 0.5, native)
        try check(rt, "card", 110, 107, 0.2)
        rt.update(at: 0.5) { state, _ in state.tick += 1 }
        for t in [0.5, 0.56, 1.0] {
            paint(rt, t, native)
            try check(rt, "card", 110, 107, 0.2)
            #expect(!rt.isAnimating)
        }
    }

    @Test(arguments: [false, true])
    func delayedBeatHoldsAndMovesWithTheBaseBeforePlayback(native: Bool) throws {
        let rt = make { state in
            el().key("row").absolute(x: 100, y: 100).size(20, 20).bg(.white)
                .offset(state.x, 0).rotate(state.rotation).sequence(Self.rise.delay(1))
        }
        paint(rt, 0, native)
        paint(rt, 0.2, native)
        try check(rt, "row", 110, 114, -0.4)
        rt.update(at: 0.2) { state, _ in state.x = 10; state.rotation = 0.1 }
        paint(rt, 0.2 + 1.0 / 120, native)
        try check(rt, "row", 120, 114, -0.3)
        paint(rt, 1.7, native)
        try check(rt, "row", 120, 110, 0.1)
        #expect(!rt.isAnimating)
    }

    @Test(arguments: [false, true])
    func droppingARepeatingSequenceRestoresTheElementAndSleeps(native: Bool) throws {
        let rt = make(State(x: 2, rotation: 0.05)) { state in
            let bar: El<State> = el().key("bar").absolute(x: 100, y: 200).size(20, 20).bg(.white)
                .offset(state.x, 0).rotate(state.rotation)
            return state.on ? bar.sequence(Self.sway) : bar
        }
        paint(rt, 0, native)
        paint(rt, 0.2, native)
        try check(rt, "bar", 116.8, 210, 0.29)
        rt.update(at: 0.2) { state, _ in state.on = false }
        for i in 1...120 { paint(rt, 0.2 + Double(i) / 60, native) }
        try check(rt, "bar", 112, 210, 0.05)
        #expect(!rt.isAnimating)
    }

    private func releasing(delay: Double = 0) -> Runtime<State> {
        make(State(x: 4, rotation: 0.25)) { state in
            el().key("icon-\(state.play)").absolute(x: 100, y: 100).size(20, 20).bg(.white)
                .transition(.none).offset(state.x, -3).rotate(state.rotation)
                .rotateMotion(Anim<Float>(curve: .linear(0.2))).sequence(Self.flourish.delay(delay))
        }
    }

    @Test(arguments: [false, true])
    func releaseLandsOnTheEndingFrameAndANewKeyReplays(native: Bool) throws {
        let rt = releasing()
        paint(rt, 0, native)
        #expect(rt.isAnimating)
        try check(rt, "icon-0", 108, 109, -0.15)
        paint(rt, 0.1, native)
        try check(rt, "icon-0", 116, 106, 0.25 + (.pi - 0.4) * 0.5)
        rt.update(at: 0.1) { state, _ in state.tick += 1 }
        paint(rt, 0.2, native)
        try check(rt, "icon-0", 114, 107, 0.25)
        #expect(!rt.isAnimating)
        #expect(rt.nextWakeDeadline(after: 0.2) == nil)
        rt.update(at: 0.2) { state, _ in state.tick += 1 }
        paint(rt, 0.225, native)
        try check(rt, "icon-0", 114, 107, 0.25)
        #expect(!rt.isAnimating)

        rt.update(at: 0.225) { state, _ in state.rotation = 0.75 }
        paint(rt, 0.225, native)
        paint(rt, 0.325, native)
        try check(rt, "icon-0", 114, 107, 0.5)
        paint(rt, 0.825, native)
        try check(rt, "icon-0", 114, 107, 0.75)
        #expect(!rt.isAnimating)
        rt.update(at: 0.825) { state, _ in state.play = 1 }
        paint(rt, 0.825, native)
        try check(rt, "icon-1", 108, 109, 0.35)
        #expect(rt.isAnimating)
        paint(rt, 1.075, native)
        try check(rt, "icon-1", 114, 107, 0.75)
        #expect(!rt.isAnimating)
    }

    @Test(arguments: [false, true])
    func delayedReleaseAndReducedMotionWaitAtTheBasePose(native: Bool) throws {
        for reduced in [false, true] {
            let rt = releasing(delay: 0.5)
            if reduced { rt.setSystemReducedMotion(true) }
            paint(rt, 0, native)
            try check(rt, "icon-0", 114, 107, 0.25)
            #expect(!rt.isAnimating)
            #expect(rt.nextWakeDeadline(after: 0) == (reduced ? nil : 0.5))
            if reduced { continue }
            paint(rt, 0.5, native)
            try check(rt, "icon-0", 108, 109, -0.15)
            #expect(rt.isAnimating)
            paint(rt, 0.7, native)
            try check(rt, "icon-0", 114, 107, 0.25)
            #expect(!rt.isAnimating)
        }
    }
}

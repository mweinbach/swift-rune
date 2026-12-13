import RuneMotion
import Testing
@testable import Rune

@MainActor
@Suite("Retained loop rewind")
struct RewindSlotTests {
    private func compare<State>(_ fast: Runtime<State>, _ full: Runtime<State>,
                                start: Double = 0, dt: Double = 1.0 / 60, count: Int = 12,
                                source: SourceLocation = #_sourceLocation) {
        let a = RewindRecorder(), b = RewindRecorder()
        fast.rewindRecorder = a
        full.rewindRecorder = b
        var frame = fast.renderFrame(at: start)
        _ = full.renderFrame(at: start)
        let paints = fast.paintCount
        var now = start
        for k in 0..<count {
            let result = fast.loopStep(frame: &frame, dt: dt)
            guard case .success = result else {
                Issue.record("Step \(k) declined \(result)", sourceLocation: source)
                return
            }
            now += dt
            let reference = full.renderFrame(at: now)
            let difference = LoopStepCheck.compare(frame.instances, reference.instances)
            #expect(difference.worst <= 1e-5, sourceLocation: source)
        }
        #expect(fast.paintCount == paints, sourceLocation: source)
        let left = a.snapshotClip(), right = b.snapshotClip()
        #expect(left.len == count + 1 && left.len == right.len, sourceLocation: source)
        #expect(left.names == right.names, sourceLocation: source)
        for k in 0..<min(left.len, right.len) {
            guard left.frameWords(k).elementsEqual(right.frameWords(k)) else {
                Issue.record("Frame \(k) words \(left.frameWords(k)) vs \(right.frameWords(k))", sourceLocation: source)
                return
            }
            #expect(left.frame(k).map(\.snapshot) == right.frame(k).map(\.snapshot), sourceLocation: source)
            #expect(left.changes(k) == right.changes(k), sourceLocation: source)
        }
    }

    private func badge(keyed: Bool, inherited: Float = 1, secure: Bool = false) -> Runtime<Void> {
        Runtime(state: (), viewport: Vec2(120, 60)) { _, _ in
            var dot: El<Void> = el().size(16, 16).bg(.white).a11yHidden()
                .looping(.cycle(Cycle(period: 1, stops: [(0, 0.2), (0.5, 1), (1, 0.2)], fps: 20)))
            if keyed {
                dot = dot.key("dot").secure(secure).child(el().key("inner").size(8, 8).bg(.black))
            }
            return el().key("root").sizeFull().opacity(inherited).child(dot)
        }
    }

    @Test func keyedAndUntaggedCyclesStayOnRetainedPaint() {
        for keyed in [true, false] {
            compare(badge(keyed: keyed), badge(keyed: keyed), dt: 0.05)
        }
    }

    @Test func redactingInertCyclesDoesNotAuthorHandlers() {
        let dot: El<Void> = el().key("dot")
        #expect(!dot.secure().hasAuthoredHandlers)
        #expect(!dot.clearingAuthoredTextRanges(redacting: true).hasAuthoredHandlers)
        let interactive = dot.onPress { _, _ in }.secure()
        #expect(interactive.handlers.onPress != nil)
    }

    @Test func retainedCyclesHideTheSecureBranchOnly() throws {
        let fast = badge(keyed: true, secure: true)
        compare(fast, badge(keyed: true, secure: true), dt: 0.05)
        let clip = try #require(fast.rewindRecorder?.snapshotClip())
        #expect(clip.names.contains("root"))
        #expect(!clip.names.contains("dot") && !clip.names.contains("inner"))
    }

    @Test func keyedOpacityTrackIncludesItsPaintedDescendants() {
        func make() -> Runtime<Float> {
            let result = Runtime<Float>(state: 0.2, viewport: Vec2(300, 180)) { opacity, _ in
                col().sizeFull().child(
                    row().key("panel").size(180, 60).gap(8).opacity(opacity).bg(.white)
                        .child(el().key("child").size(30, 30).bg(.black))
                        .child(el().size(40, 30).bg(.black)))
            }
            _ = result.renderFrame(at: 0)
            result.update(at: 0) { value, tx in
                value = 1
                tx.motionCurve(Curve.linear(0.4))
            }
            return result
        }
        compare(make(), make(), start: 1.0 / 60)
    }

    @Test func inexactCycleDeclinesWhileRecordingAndIsSafeWhilePaused() throws {
        let rt = badge(keyed: true, inherited: 0.5)
        let recorder = RewindRecorder()
        rt.rewindRecorder = recorder
        var frame = rt.renderFrame(at: 0)
        let result = rt.loopStep(frame: &frame, dt: 0.05)
        guard case .failure(let reason) = result else {
            Issue.record("Scaled keyed opacity should have requested ordinary paint")
            return
        }
        #expect(reason.reason == "rewind: keyed cycle")
        #expect(rt.currentTime == 0 && recorder.frameCount == 1)
        _ = recorder.freeze()
        _ = try rt.loopStep(frame: &frame, dt: 0.05).get()
        #expect(recorder.frameCount == 1)
        recorder.resume()
        guard case .failure(let next) = rt.loopStep(frame: &frame, dt: 0.05) else {
            Issue.record("Resume needs a complete sample")
            return
        }
        #expect(next.reason == "rewind: needs sync")
    }

    // runtime/paint/cycle/caret_shape_tests.rs. Fractional physical origins
    // expose translation rounding in both the draw stream and quantized tape.
    @Test(arguments: [Float(1.25), 1.5, 2])
    func fractionalOriginsPreserveRewindWords(_ scale: Float) {
        func shimmer(snap: Bool) -> Runtime<Void> {
            Runtime(state: (), viewport: Vec2(800, 80), pixelScale: scale, reducedMotion: false) { _, _ in
                let back: El<Void> = el().key("shimmer-counter").size(80, 24)
                    .looping(.slide(period: 1.2, from: .zero, to: Vec2(-1, 0)))
                    .child(el().key("shimmer-bar").size(80, 24).bg(.white))
                var mask: El<Void> = el().key("shimmer-win").absolute(x: 513.3, y: 12.25)
                    .size(80, 24).clipFade(left: 12, right: 12)
                    .looping(.slide(period: 1.2, from: .zero, to: Vec2(1, 0))).child(back)
                if !snap { mask = mask.pixelSnap(false) }
                return el().key("root").size(800, 80).child(mask)
            }
        }
        func marquee() -> Runtime<Void> {
            Runtime(state: (), viewport: Vec2(900, 60), pixelScale: scale, reducedMotion: false) { _, _ in
                let spec = LoopSpec.slide(period: 10, from: .zero, to: Vec2(-0.5, 0)).easing(.linear)
                let strip: El<Void> = row().key("strip").size(400, 24).gap(16).looping(spec)
                    .child(el().key("item-a").size(12, 12).bg(.white))
                    .child(el().key("hidden-item").size(12, 12).hidden().bg(.white))
                    .child(el().key("item-b").size(12, 12).bg(.white))
                return el().size(900, 60).child(
                    el().key("vp").absolute(x: 513.3, y: 12).size(260, 24).clipX().child(strip))
            }
        }
        compare(shimmer(snap: true), shimmer(snap: true), count: 8)
        if scale == 1.5 { compare(shimmer(snap: false), shimmer(snap: false), count: 8) }
        compare(marquee(), marquee(), count: 8)
    }

    @Test func marqueeAndCounterSlidesMatchFreshWordStreams() {
        func marquee() -> Runtime<Void> {
            Runtime(state: (), viewport: Vec2(480, 48), pixelScale: 1.25) { _, _ in
                let spec = LoopSpec.slide(period: 10, from: .zero, to: Vec2(-0.5, 0)).easing(.linear)
                let strip: El<Void> = row().key("strip").size(400, 24).shrink(0).gap(16).centerY()
                    .looping(spec)
                    .child(el().key("dot").size(12, 12).bg(.white))
                    .child(el().key("marker").size(27, 12).bg(.white))
                return el().size(480, 48).child(
                    el().key("vp").absolute(x: 40, y: 12).size(220, 24)
                        .clipFade(left: 14, right: 14).child(strip))
            }
        }
        func counter() -> Runtime<Void> {
            Runtime(state: (), viewport: Vec2(100, 40), pixelScale: 1.25) { _, _ in
                let w: Float = 24
                let content: El<Void> = el().key("counter").absolute(x: 0, y: 0).size(w, 12)
                    .loopSlide(from: Vec2(1, 0), to: Vec2(-40 / w, 0), easing: .linear)
                    .child(el().key("ink").absolute(x: 0, y: 0).size(40, 12).bg(.white))
                let window: El<Void> = el().key("window").absolute(x: 0, y: 0).size(w, 12)
                    .clipFade(left: 6, right: 6)
                    .loopSlide(from: Vec2(-1, 0), to: Vec2(40 / w, 0), easing: .linear)
                    .child(content)
                return el().size(100, 40).child(el().absolute(x: 10, y: 10).size(40, 12).child(window))
            }
        }
        compare(marquee(), marquee(), count: 22)
        compare(counter(), counter(), count: 22)
    }
}

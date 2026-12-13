import Testing
import RuneMotion
@testable import Rune

@Suite("Streaming word reveal wake rate")
@MainActor
struct RevealPacingTests {
    private struct Stream {
        var content = "start"
        var fade: Float = 0.2
        var speed: Float = 1
        var reduced = false
        var pausedNode = false
        var spinner: Float?
        var shifted = false
        var scrolling = false
    }

    private func stream(_ initial: Stream = Stream(), fps: Float = 30) -> Runtime<Stream> {
        let rt = Runtime(state: initial, viewport: Vec2(300, 240), pixelScale: 1) { state, cx in
            cx.reducedMotion(state.reduced)
            cx.timeScale(state.speed)
            var words: El<Stream> = text(state.content).key("words").wFull().wrapText()
                .reveal(wordFade: state.fade)
            if state.pausedNode { words = words.timeScale(0) }
            var root: El<Stream> = col().key("root").sizeFull().child(words)
            if let rate = state.spinner {
                root = root.child(el().key("spin").size(16, 16).bg(.white).a11yHidden()
                    .cycle(period: 1, stops: [(0, 0.2), (0.5, 1), (1, 0.2)], still: 0.5, fps: rate))
            }
            root = root.child(el().key("mover").size(20, 20).ml(state.shifted ? 80 : 0)
                .bg(.white).motion(.smooth))
            if state.scrolling {
                root = root.child(col().key("list").size(280, 80).scrollY(stickBottom: false)
                    .children((0..<20).map { i in el().key("row-\(i)").wFull().h(30).shrink(0) }))
            }
            return root
        }
        rt.setRevealFps(fps)
        return rt
    }

    private func append(_ rt: Runtime<Stream>) {
        rt.update(at: 0) { state, _ in state.content += " one two three four five six" }
    }

    private func draw(_ rt: Runtime<Stream>, at now: Double, native: Bool) {
        if native { _ = rt.renderFrame(at: now) }
        else { _ = rt.frame(at: now) }
    }

    private func alpha(_ rt: Runtime<Stream>) -> Float {
        guard let id = rt.flatNodes.first(where: { $0.key == "words" })?.nodeId,
              let fade = rt.wordRevealStore.phases[id]?.fade else { return 1 }
        return fade.alpha(atUTF8Byte: UInt32(rt.state.content.utf8.count - 1), now: rt.scene.store.nodeTime(id))
    }

    @Test func runtimeAppWindowAndOverlayUseTheSameCap() {
        let app = App(title: "Stream", state: 0) { _, _ in el() }
        let overlay = OverlaySpec(name: "Stream", size: Vec2(200, 100), makeState: { 0 }, view: { _, _ in el() })
        #expect(app.makeRuntime().revealFps == 0)
        let rt = stream()
        for (raw, expected): (Float, Float) in [
            (0, 0), (-0.0, 0), (-3, 0), (.infinity, 0), (-.infinity, 0), (.nan, 0),
            (.leastNormalMagnitude, 1), (0.25, 1), (1, 1), (24, 24), (40, 40), (120, 120), (100_000, 100_000)
        ] {
            rt.setRevealFps(raw)
            #expect(rt.revealFps == expected)
            let window = AppWindowSpec.fromApp("stream", app).revealFps(raw)
            #expect(window.windowApp().makeRuntime().revealFps == expected)
            let handle = OverlayHandle(configured: ConfiguredOverlay(spec: overlay).revealFps(raw))
            #expect(handle.runtime.revealFps == expected)
            handle.close()
        }
    }

    @Test(arguments: [false, true])
    func revealOnlyTailsWakeAtWallCadenceAndSettleWithoutCommit(_ native: Bool) throws {
        for (fps, scale): (Float, Float) in [(30, 1), (40, 1), (30, 0.5), (24, 2)] {
            let rt = stream(Stream(speed: scale), fps: fps)
            draw(rt, at: 0, native: native)
            #expect(rt.wakeDeadline() == nil)
            append(rt)
            draw(rt, at: 0, native: native)
            let commits = rt.commitCount
            let start = alpha(rt)
            #expect(start < 1)
            var frames = 0
            var last = start
            while let due = rt.wakeDeadline(), frames < 60 {
                #expect(!rt.isAnimating && rt.animSources & AnimSource.reveal == 0)
                #expect(!rt.rests())
                #expect(rt.restingWake() == nil)
                #expect(rt.motionWakeDeadline() == due)
                #expect(rt.pollWakeDeadline() == nil)
                #expect(abs(due - rt.currentTime - 1.0 / Double(fps)) < 1e-9)
                let previous = rt.lastScaledAnimNow
                draw(rt, at: due, native: native)
                #expect(abs(rt.lastScaledAnimNow - previous - Double(scale) / Double(fps)) < 1e-7)
                let current = alpha(rt)
                #expect(current >= last)
                last = current
                frames += 1
            }
            #expect(frames > 0 && frames < 60)
            #expect(last == 1)
            #expect(!rt.isAnimating && rt.wakeDeadline() == nil && rt.commitCount == commits)
        }
    }

    @Test func noCapKeepsDisplayMotionAndChangingTheCapDoesNotRestartTheText() throws {
        let rt = stream(fps: 0)
        _ = rt.frame(at: 0)
        append(rt)
        _ = rt.frame(at: 0)
        #expect(rt.isAnimating && rt.animSources & AnimSource.reveal != 0)
        #expect(rt.wakeDeadline() == nil)
        _ = rt.frame(at: 0.075)
        let before = alpha(rt)
        rt.setRevealFps(30)
        _ = rt.frame(at: 0.075)
        #expect(alpha(rt) == before)
        #expect(!rt.isAnimating)
        let wake = try #require(rt.wakeDeadline())
        #expect(abs(wake - 0.075 - 1.0 / 30.0) < 1e-9)
        rt.setRevealFps(0)
        _ = rt.frame(at: wake)
        #expect(rt.isAnimating && rt.animSources & AnimSource.reveal != 0)
        #expect(rt.wakeDeadline() == nil)
        _ = rt.frame(at: 1)
        #expect(!rt.isAnimating && alpha(rt) == 1)
    }

    @Test func pausedHiddenAndEmptyContentDoNotRequestFrames() {
        for initial in [Stream(fade: 0, reduced: true), Stream(speed: 0), Stream(pausedNode: true)] {
            let rt = stream(initial)
            _ = rt.frame(at: 0)
            append(rt)
            _ = rt.frame(at: 0)
            #expect(!rt.isAnimating)
            #expect(rt.wakeDeadline() == nil && rt.motionWakeDeadline() == nil)
        }
        let hidden = stream()
        _ = hidden.frame(at: 0)
        hidden.setLiveVisible(false)
        append(hidden)
        _ = hidden.frame(at: 0)
        #expect(!hidden.isAnimating && hidden.wakeDeadline() == nil)
        let empty = stream(Stream(content: ""))
        _ = empty.frame(at: 0)
        #expect(!empty.isAnimating && empty.wakeDeadline() == nil)
    }

    @Test func reducedMotionAndLargeRatesStillFinish() throws {
        for rate: Float in [30, 100_000, .greatestFiniteMagnitude] {
            let rt = stream(Stream(fade: 4, reduced: true), fps: rate)
            _ = rt.renderFrame(at: 0)
            append(rt)
            _ = rt.renderFrame(at: 0)
            let wake = try #require(rt.wakeDeadline())
            #expect(wake > 0 && !rt.isAnimating)
            _ = rt.renderFrame(at: 0.2)
            #expect(rt.wakeDeadline() == nil && alpha(rt) == 1)
        }
    }

    @Test func displayRateMotionCarriesRevealsAndRejectsLoopOnlyPatches() throws {
        for rate in [Cycle.DISPLAY_RATE, 15] {
            let rt = stream(Stream(spinner: rate))
            _ = rt.renderFrame(at: 0)
            append(rt)
            var frame = rt.renderFrame(at: 0)
            if rate == Cycle.DISPLAY_RATE {
                #expect(rt.isAnimating && rt.animSources & AnimSource.loop != 0)
                #expect(rt.animSources & AnimSource.reveal != 0)
                #expect(rt.revealWakeDeadline == nil)
            } else {
                #expect(!rt.isAnimating && rt.revealWakeDeadline != nil)
            }
            let refused = rt.loopStep(frame: &frame, dt: 1.0 / 60.0)
            #expect(refused == .failure(LoopStepRefusal("a reveal")))
            _ = rt.renderFrame(at: 0.8)
            frame = rt.renderFrame(at: 0.82)
            #expect(!rt.hasCappedReveal)
            if rate == Cycle.DISPLAY_RATE {
                _ = try rt.loopStep(frame: &frame, dt: 1.0 / 120.0).get()
            }
        }
    }

    @Test func existingTracksAndScrollKeepTheFullFrameRate() {
        for scroll in [false, true] {
            let rt = stream(Stream(scrolling: scroll))
            _ = rt.renderFrame(at: 0)
            rt.update(at: 0) { state, tx in
                state.content += " two three"
                if scroll { tx.scrollTo("list", x: 0, y: 180) }
                else { state.shifted = true }
            }
            _ = rt.renderFrame(at: 0)
            #expect(rt.isAnimating)
            #expect(rt.animSources & (scroll ? AnimSource.scroll : AnimSource.tracks) != 0)
            #expect(rt.animSources & AnimSource.reveal != 0)
            #expect(rt.revealWakeDeadline == nil)
        }
    }

    @Test func capChangesKeepAFadingWindowScheduledBetweenFrames() throws {
        let rt = stream()
        _ = rt.frame(at: 0)
        append(rt)
        _ = rt.frame(at: 0)
        let before = alpha(rt)
        rt.setRevealFps(60)
        let wake = try #require(rt.wakeDeadline())
        #expect(abs(wake - 1.0 / 60.0) < 1e-9)
        #expect(!rt.isAnimating && !rt.rests())
        rt.setRevealFps(0)
        #expect(rt.isAnimating && !rt.rests())
        #expect(rt.wakeDeadline() == nil && before == alpha(rt))
        _ = rt.frame(at: 1)
        #expect(rt.rests())
    }

    @Test func paintWakesDoNotConsumeAnEarlierOrLaterApplicationTimer() throws {
        let rt = stream(fps: 25)
        _ = rt.frame(at: 0)
        rt.update(at: 0) { state, tx in
            state.content += " and two words"
            tx.wakeAfter(0.01)
            tx.wakeAfter(0.07)
        }
        _ = rt.frame(at: 0)
        #expect(rt.pollWakeDeadline() == 0.01)
        #expect(rt.motionWakeDeadline() == 0.04)
        #expect(rt.wakeDeadline() == 0.01)
        _ = rt.frameStep(dt: 0.02)
        #expect(rt.pollWakeDeadline() == 0.07)
        #expect(rt.wakeDeadline() == rt.motionWakeDeadline())
        let cap = try #require(rt.wakeDeadline())
        #expect(cap > 0.02 && cap < 0.07)
        _ = rt.frameStep(dt: 0.1)
        #expect(rt.pollWakeDeadline() == nil)
        #expect(rt.wakeDeadline() != nil && !rt.isAnimating)
        _ = rt.frameStep(dt: 0.8)
        #expect(rt.rests() && rt.wakeDeadline() == nil)
        #expect(alpha(rt) == 1)
    }

    @Test func cappedStreamingPassesTheMotionGate() {
        let rt = stream(Stream(content: "", fade: 0.18))
        let run = MotionGateRun(rt, hz: 30)
        run.idle(0.1)
        run.step()
        run.actUpdate("chunk-1") { state, _ in
            state.content = "Streaming words arrive calmly at thirty frames per second."
        }
        run.play(0.5)
        run.actUpdate("chunk-2") { state, _ in
            state.content += " Then a second chunk fades in and settles cleanly to rest."
        }
        run.play(0.6)
        run.quiet()
        run.play(0.2)
        let findings = motionGateCheck(run.rec)
        #expect(findings.isEmpty)
        #expect(rt.wakeDeadline() == nil)
    }
}

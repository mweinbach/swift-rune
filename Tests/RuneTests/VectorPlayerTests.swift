import Testing
import RuneMotion
@testable import Rune

@Suite("Vector playback and live publishing")
struct VectorPlayerTests {
    private func fade(_ looping: Bool) -> VectorScene {
        VectorScene(200, 100).indefinite(looping)
            .shape(.rect([0, 0, 100, 50]).fillColor(.white).opacity(.at(0, 0.1).linear(1, 1)))
    }

    @Test func pauseReverseRestartAndEndHold() {
        var player = VectorPlayer(fade(false)).withPlayback(.play().once())
        let first = player.step(0)
        #expect(first.changed && first.advancing && first.nextWakeAt == 0 && first.sampleT == 0)
        #expect(abs(player.step(0.4).sampleT - 0.4) < 1e-6)
        player.setPlayback(.paused())
        let paused = player.step(0.6)
        #expect(!paused.advancing && paused.nextWakeAt == nil && abs(paused.sampleT - 0.6) < 1e-6)
        #expect(!player.step(1.2).changed)
        player.setPlayback(.play().once().speed(-2))
        #expect(player.step(1.2).velocity == -2)
        #expect(abs(player.step(1.4).sampleT - 0.2) < 1e-6)
        let start = player.step(1.6)
        #expect(!start.advancing && start.nextWakeAt == nil && start.sampleT == 0)
        player.setPlayback(.play().once().restart(1))
        #expect(player.step(3).sampleT == 0)
        let end = player.step(4.5)
        #expect(!end.advancing && end.holdEnd && end.sampleT == 1)
    }

    @Test func pacingSeekAndResume() throws {
        var player = VectorPlayer(fade(true)).withPlayback(.play().looping()).withFps(10)
        let a = player.step(0), b = player.step(0.04)
        #expect(a.advancing && a.changed && b.advancing && !b.changed && b.sampleT == 0)
        #expect(abs(try #require(a.nextWakeAt) - 0.1) < 1e-6)
        #expect(a.nextWakeAt == b.nextWakeAt)
        player.setPlayback(.progress(0.75))
        let c = player.step(0.05)
        #expect(c.changed && !c.advancing && c.nextWakeAt == nil && c.sampleT == 0.75)
        player.setPlayback(.play().looping())
        #expect(player.step(0.05).advancing)
        #expect(abs(player.step(0.16).sampleT - 0.86) < 1e-6)
    }

    @Test func holdSleepAndLoopWrap() throws {
        let scene = VectorScene(100, 100).durationSecs(2.5)
            .shape(.rect([0, 0, 50, 50]).fillColor(.white)
                .opacity(.at(0, 0.2).linear(0.2, 1).linear(1.5, 1).linear(2, 0.2)))
        var player = VectorPlayer(scene).withPlayback(.play().once().speed(2))
        #expect(player.step(0).nextWakeAt == 0)
        let held = player.step(0.15)
        #expect(held.advancing && abs(held.sampleT - 0.3) < 1e-6)
        #expect(abs(try #require(held.nextWakeAt) - 0.75) < 1e-6)
        #expect(player.step(1.05).nextWakeAt == nil)
        var loop = VectorPlayer(scene).withPlayback(.play().looping().speed(2))
        #expect(loop.step(0).advancing)
        let wrap = loop.step(1.05)
        #expect(abs(try #require(wrap.nextWakeAt) - 1.25) < 1e-6)
    }

    @Test func reducedMotionVisibilityAndLiveScrub() throws {
        var player = VectorPlayer(fade(true)).withPlayback(.play().once())
        let reduced = player.step(0.5, reducedMotion: true)
        #expect(!reduced.advancing && reduced.sampleT == 0)
        player.setPlayback(.play().once().snapOnReducedMotion(true))
        let end = player.step(0.5, reducedMotion: true)
        #expect(!end.advancing && end.holdEnd && end.sampleT == 1)
        guard case .rect(_, _, let color) = player.sampleShape().ops.first else {
            Issue.record("Expected an analytic rectangle")
            return
        }
        #expect(color.a == 1)
        let progress = Live<Float>(0.5)
        let scrubbing = player.stepWithProgress(progress, 0.6, reducedMotion: true)
        #expect(scrubbing.changed && !scrubbing.advancing && scrubbing.sampleT == 0.5)
        #expect(player.playback.snapsOnReducedMotion)
        let hidden = player.step(1, visible: false)
        #expect(!hidden.changed && !hidden.advancing && hidden.nextWakeAt == nil)
        let live = LiveShape()
        #expect(player.syncLiveShape(live))
        #expect(!player.syncLiveShape(live))
        let before = live.rev
        var sync = VectorPlayer(fade(false)).withPlayback(.play().once())
        #expect(sync.stepAndSync(0, live: live).changed && live.rev == before + 1)
        #expect(!sync.stepAndSync(0, live: live).changed && live.rev == before + 1)
        var still = VectorPlayer(VectorScene(20, 20).shape(.rect([0, 0, 10, 10]).fillColor(.black)))
        #expect(still.step(0).changed)
        #expect(!still.step(10).changed)
    }

    @Test func liveRevisionAndReentrantBufferUpdates() {
        let live = LiveShape()
        let rev = LiveRev()
        let wake = LiveWake { _ = rev.bump() }
        let sub = live.subscribe(wake)
        let changed = live.update { buffer in
            #expect(live.get().isEmpty)
            return buffer.rect([2, 3, 4, 5], color: .white)
        }
        #expect(changed)
        #expect(rev.get() == 1)
        var dst = Shape()
        #expect(live.readInto(&dst) == 1 && dst == live.get())
        #expect(!live.set(dst))
        #expect(sub.isActive && live.rev == 1)
    }
}

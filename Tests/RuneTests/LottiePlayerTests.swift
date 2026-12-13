import Testing
import RuneMotion
@testable import Rune

@Suite("Lottie player and shared controls")
struct LottiePlayerTests {
    @Test func playStopSeekSegmentsAndReducedMotion() throws {
        let animation = try LottieAnimation.fromJsonStr(LottieFixtures.movingBox)
        var player = LottiePlayer(animation)
        let first = player.step(0)
        #expect(first.advancing && first.changed && !first.completed)
        let mid = player.step(0.5)
        #expect(mid.advancing && mid.changed && !mid.completed && abs(mid.frame - 30) < 0.001)
        let end = player.step(1.2)
        #expect(end.completed && !end.advancing && end.nextWakeAt == nil)
        #expect(player.isCompleted)
        let later = player.step(2)
        #expect(!later.completed && !later.advancing && !later.changed)
        player.stop()
        #expect(!player.isPlaying && player.currentFrame == 0)
        player.seekFrame(45)
        #expect(player.currentFrame == 45)
        let paused = player.step(3)
        #expect(!paused.advancing && paused.nextWakeAt == nil && paused.frame == 45)
        let found = player.playMarker("outro")
        let missing = player.playMarker("absent")
        #expect(found && !missing)
        player.setLooping(true)
        #expect(abs(player.step(4).frame - 30) < 0.001)
        #expect(abs(player.step(4.25).frame - 45) < 0.001)
        let wrap = player.step(4.75)
        #expect(wrap.advancing && abs(wrap.frame - 45) < 0.01)
        player.clearSegment()
        player.setLoopMode(.pingPong)
        player.setSpeed(2)
        player.step(5)
        let backwards = player.step(5.75)
        #expect(backwards.advancing && backwards.velocity < 0)
        player.setReducedMotionFrame(12)
        let reduced = player.step(6, reducedMotion: true)
        #expect(!reduced.advancing && reduced.nextWakeAt == nil && abs(reduced.frame - 12) < 0.001)
        let scrub = player.stepWithProgress(Live<Float>(0.5), 6.5, reducedMotion: true)
        #expect(!scrub.advancing && abs(scrub.frame - 30) < 0.001)
        let hidden = player.step(7, visible: false)
        #expect(!hidden.advancing && !hidden.changed && hidden.nextWakeAt == nil)
    }

    @Test func completionAndFlatHold() throws {
        let animation = try LottieAnimation.fromJsonStr(LottieFixtures.hold)
        let control = LottieControl(animation)
        control.setRate(.fromFps(30))
        let count = LiveRev()
        control.onComplete { [weak control] in
            // Re-entering the player from its completion callback must not deadlock.
            if control?.isCompleted == true { count.bump() }
        }
        let rev = control.rev.get()
        let first = control.step(0)
        #expect(first.changed && control.rev.get() > rev)
        #expect(abs(try #require(first.nextWakeAt) - 1) < 0.001)
        let done = control.step(2.5)
        #expect(done.completed && !done.advancing)
        #expect(!control.step(3).completed && count.get() == 1)
        let live = LiveShape()
        var player = LottiePlayer(animation)
        let sync = player.stepAndSync(1, live: live)
        #expect(sync.changed && !live.get().isEmpty)
        let fitted = player.sampleShapeIn(Vec2(200, 100), fit: .contain)
        #expect(!fitted.isEmpty)
    }

    @Test func rateLimitReverseAndStatic() throws {
        let anim = try LottieAnimation.fromJsonStr(LottieFixtures.movingBox)
        var player = LottiePlayer(anim).withFps(10).withSpeed(-1)
        let first = player.step(0)
        let throttled = player.step(0.04)
        #expect(first.frame == 60 && first.advancing)
        #expect(!throttled.changed && throttled.nextWakeAt == first.nextWakeAt)
        #expect(player.step(1.1).completed)
        player.play()
        #expect(player.step(2).advancing)
        player.pause()
        player.setSegmentFrames(45, 15)
        player.seekProgress(0.5)
        #expect(player.positionSecs == 0.5 && player.progress == 0.5)
        #expect(player.step(3, reducedMotion: true).frame == 30)
        let still = try LottieAnimation.fromJsonStr(#"{"fr":5,"w":100,"h":100,"ip":10,"op":10}"#)
        var stopped = LottiePlayer(still)
        #expect(stopped.step(0).completed)
        #expect(!stopped.step(1).completed)
        #expect(stopped.progress == 0)
    }
}

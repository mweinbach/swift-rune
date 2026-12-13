import Foundation
import Testing
@testable import Rune

@Suite("Player observations in drawing windows")
struct VideoWindowWakeTests {
    private final class Count: @unchecked Sendable {
        private let lock = NSLock()
        private var events = 0
        var value: Int { lock.withLock { events } }
        func increment() { lock.withLock { events += 1 } }
    }

    @Test func signatureUsesTheSameContributionInEitherPaintOrder() {
        let a = VideoSignature.fold(0, generation: 456, surfaceKey: 123)
        let b = VideoSignature.fold(0, generation: .max, surfaceKey: 0xffff_ffff)
        #expect(a == 0xde56_82b4_7dcd_3840)
        let left = VideoSignature.fold(a, generation: .max, surfaceKey: 0xffff_ffff)
        let right = VideoSignature.fold(b, generation: 456, surfaceKey: 123)
        #expect(left == right && left == 0x9eb1_44aa_6e56_b96d)
        #expect(VideoSignature.foldUnpulled(42, surface: NativeSurface()) == 42)
        #expect(VideoSignature.wakeMinSeconds == 0.002)
    }

    @Test(.enabled(if: nativeMediaAvailableForTests))
    func repeatedPullsRegisterWindowsOnceAndPreserveTheSetupWaker() throws {
        let clip = Player.file(mediaFixtureURL("rgbw.mp4").path)
        try #require(clip.state == .ready)
        let state = Count(), a = Count(), b = Count()
        clip.setWaker { state.increment() }
        #expect(state.value == 1)
        let first = Waker { a.increment() }
        weak var weakSecond: Waker?
        do {
            let second = Waker { b.increment() }
            weakSecond = second
            for window in [first, second, first] {
                var paint = SurfaceVideoPaint()
                paint.pull(clip.surface, at: 0, wallTime: 0, waker: window)
                #expect(paint.signature == VideoSignature.foldUnpulled(0, surface: clip.surface))
            }
            clip.play()
            #expect(a.value == 1 && b.value == 1)
            #expect(state.value == 2)
            withExtendedLifetime(second) {}
        }
        #expect(weakSecond == nil)
        clip.setVolume(0.5)
        #expect(a.value == 2 && b.value == 1)
        #expect(state.value == 2)
        clip.pause()
        #expect(a.value == 3 && state.value == 3)
        withExtendedLifetime(first) {}
    }

    @Test(.enabled(if: nativeMediaAvailableForTests))
    func headlessSampleSteppingClampsAndPreservesTheDisplayedPTS() throws {
        let clip = Player.file(mediaFixtureURL("rgbw.mp4").path)
        try #require(clip.state == .ready)
        func pull(_ now: Double = 0) -> Bool { clip.pull(clock: now, wake: nil).active }
        func checkPTS(_ expected: Double) throws {
            let time = try #require(clip.presentedTime)
            #expect(abs(time - expected) < 0.001)
        }
        #expect(!pull())
        #expect(abs(try #require(clip.frameDuration) - 0.25) < 0.001)
        try checkPTS(0)
        for (delta, expected): (Int32, Double) in [(-1, 0), (1, 0.25), (1, 0.5), (1, 0.75), (10, 0.75), (-2, 0.25)] {
            clip.step(by: delta)
            #expect(!clip.isPlaying && !pull() && !clip.isSeeking)
            try checkPTS(expected)
        }
        clip.seek(to: 0.6)
        #expect(!pull() && abs(clip.time - 0.6) < 0.000_001)
        try checkPTS(0.5)
        clip.play()
        #expect(pull())
        clip.step(by: 1)
        #expect(!pull(0.5) && !clip.isPlaying)
        try checkPTS(0.75)
        clip.play()
        #expect(pull(0.5))
        clip.step(by: 0)
        #expect(!pull(0.6) && !clip.isPlaying)
        try checkPTS(0.75)
    }

    @Test(.enabled(if: nativeMediaAvailableForTests))
    func steppingFromAnyPointInsideASampleUsesItsPresentationTime() throws {
        let clip = Video.file(mediaFixtureURL("rgbw.mp4"))
        try #require(clip.state == .ready)
        let tick = 1.0 / 16384
        for (seek, shown, delta, target): (Double, Double, Int32, Double) in [
            (0, 0, 1, 0.25), (0.06, 0, 1, 0.25), (0.125, 0, 1, 0.25), (0.18, 0, 1, 0.25),
            (0.25 - tick, 0, 1, 0.25), (0.25, 0.25, -1, 0), (0.43, 0.25, 1, 0.5),
            (0.43, 0.25, -1, 0), (0.5 - tick, 0.25, 1, 0.5), (0.5 - tick, 0.25, -1, 0),
            (0.68, 0.5, 1, 0.75), (0.68, 0.5, -1, 0.25), (0.93, 0.75, -1, 0.5),
            (1 - tick, 0.75, -1, 0.5), (0.18, 0, -1, 0), (0.93, 0.75, 1, 0.75)
        ] {
            clip.seek(to: seek)
            #expect(!clip.pull(clock: 0, wake: nil).active)
            let before = try #require(clip.presentedTime)
            #expect(abs(before - shown) < 0.001, "Seek \(seek) showed \(before), expected \(shown)")
            clip.step(by: delta)
            #expect(!clip.pull(clock: 0, wake: nil).active)
            let after = try #require(clip.presentedTime)
            #expect(abs(after - target) < 0.001, "Stepping \(delta) from \(seek) showed \(after), expected \(target)")
        }
    }

    @Test(.enabled(if: nativeMediaAvailableForTests))
    func runtimeCommitsControlChangesOnceWithoutCommittingTextureRevisions() throws {
        for production in [false, true] {
            let clip = Player.file(mediaFixtureURL("rgbw.mp4").path)
            try #require(clip.state == .ready)
            let runtime = Runtime(state: false, viewport: Vec2(32, 32), pixelScale: 1) { _, _ in
                video(clip).size(32, 32)
            }
            func draw(_ time: Double) {
                if production { _ = runtime.renderFrame(at: time) }
                else { _ = runtime.frame(at: time) }
            }
            draw(0)
            #expect(runtime.hasPendingCommit)
            draw(0.1)
            #expect(!runtime.hasPendingCommit)
            let signature = VideoSignature.foldUnpulled(0, surface: clip.surface)
            try clip.surface.pushBytes(ByteFrame.synthetic(width: 2, height: 2, index: 0), frameId: 42)
            #expect(VideoSignature.foldUnpulled(0, surface: clip.surface) == signature)
            draw(0.2)
            #expect(!runtime.hasPendingCommit)
            clip.setEndedForTest(at: 1)
            draw(0.3)
            #expect(runtime.hasPendingCommit)
            draw(0.4)
            #expect(!runtime.hasPendingCommit)
        }
    }
}

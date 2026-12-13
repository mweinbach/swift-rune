import Foundation
import Testing
@testable import Rune

@Suite("Raster animation clock")
struct ImageAnimationPauseTests {
    private func animated(_ duration: Double = 0.125) -> Pixels {
        let colors: [[UInt8]] = [[255, 0, 0, 255], [0, 255, 0, 255], [0, 0, 255, 255]]
        let frames = colors.map { AnimatedImageFrame(width: 1, height: 1, rgba: Data($0), durationSeconds: duration) }
        let pixels = Pixels()
        pixels.setDecoded(DecodedImage(id: "pause", width: 1, height: 1, mips: [], frames: frames))
        return pixels
    }

    @Test func pausedPresentsDoNotConsumeTimeOrRequestAnimationWakes() {
        let a = animated(), b = animated()
        var playback = ImagePlayback()
        #expect(!playback.animatedImagesPaused)
        let initial = playback.sample(a, at: 5)
        #expect(initial?.frameIndex == 0 && initial?.nextDeadline == 5.125)
        let advanced = playback.sample(a, at: 5.1875)
        #expect(advanced?.frameIndex == 1 && advanced?.nextDeadline == 5.25)
        let changed = playback.setAnimatedImagesPaused(true)
        #expect(changed && playback.animatedImagesPaused)
        let repeated = playback.setAnimatedImagesPaused(true)
        #expect(!repeated)
        for t in [12.0, 100, 1000] {
            let held = playback.sample(a, at: t)
            let inserted = playback.sample(b, at: t)
            #expect(held?.frameIndex == 1 && held?.nextDeadline == nil)
            #expect(inserted?.frameIndex == 0 && inserted?.nextDeadline == nil)
        }
        playback.setAnimatedImagesPaused(false)
        playback.setAnimatedImagesPaused(true)
        let stillPaused = playback.sample(a, at: 2000)
        #expect(stillPaused?.frameIndex == 1 && stillPaused?.nextDeadline == nil)
        playback.setAnimatedImagesPaused(false)
        let resumed = playback.sample(a, at: 3000)
        let sibling = playback.sample(b, at: 3000)
        #expect(resumed?.frameIndex == 1 && resumed?.nextDeadline == 3000.0625)
        #expect(sibling?.frameIndex == 0 && sibling?.nextDeadline == 3000.125)
    }

    @Test func resumedImagesAgreeAtDecimalBoundariesEvenAtLargeWallTimes() throws {
        let views = [animated(0.1), animated(0.1)]
        var playback = ImagePlayback()
        for view in views { _ = playback.sample(view, at: 0) }
        for view in views {
            let sample = playback.sample(view, at: 0.1)
            #expect(sample?.frameIndex == 1)
        }
        playback.setAnimatedImagesPaused(true)
        playback.setAnimatedImagesPaused(false)
        let raw = 123_456_789.0
        for view in views {
            let sample = playback.sample(view, at: raw)
            #expect(sample?.frameIndex == 1)
            let deadline = try #require(sample?.nextDeadline)
            #expect(abs(deadline - raw - 0.1) < 2e-8)
            let lastBefore = playback.sample(view, at: deadline.nextDown)
            #expect(lastBefore?.frameIndex == 1)
            let at = playback.sample(view, at: deadline)
            #expect(at?.frameIndex == 2)
        }
    }

    @Test func pauseBeforeFirstDrawSurvivesAtlasClearAndBackingChanges() {
        let pixels = animated()
        var paused = ImageAtlas(), playing = ImageAtlas()
        paused.setAnimatedImagesPaused(true)
        let size = SIMD2<Float>(1, 1)
        for t in [1.0, 2, 20] {
            let held = paused.placeAtFiltered(pixels, drawnSize: size, at: t)
            let live = playing.placeAtFiltered(pixels, drawnSize: size, at: t)
            #expect(held != nil && held?.nextDeadline == nil)
            #expect(live?.nextDeadline != nil)
        }
        #expect(paused.copies == 1)
        _ = paused.clear()
        paused.setBacking(.gpu)
        #expect(paused.animatedImagesPaused && !playing.animatedImagesPaused)
        let first = paused.placeAtFiltered(pixels, drawnSize: size, at: 100)
        #expect(first?.nextDeadline == nil)
        paused.setAnimatedImagesPaused(false)
        let resumed = paused.placeAtFiltered(pixels, drawnSize: size, at: 200)
        #expect(resumed?.nextDeadline == 200.125)
    }

    @Test func pausingWindowFreezesControlQueriesImmediatelyAndOnlyForThatWindow() {
        let pixels = animated(0.5)
        let ctlA = AnimationControl(), ctlB = AnimationControl()
        let a = pixels.withAnimationControl(ctlA), b = pixels.withAnimationControl(ctlB)
        var first = ImagePlayback(), second = ImagePlayback()
        _ = first.sample(a, at: 1)
        _ = second.sample(b, at: 1)
        _ = first.sample(a, at: 1.375)
        _ = second.sample(b, at: 1.375)
        let late = AnimationControl.wallTime() + 60
        first.setAnimatedImagesPaused(true)
        #expect(ctlA.time(at: late) == 0.375)
        #expect(ctlA.currentFrame(at: late) == 0)
        #expect(ctlB.time(at: late) == 0.625)
        #expect(ctlB.currentFrame(at: late) == 1)
        ctlA.setRate(2, at: late)
        ctlA.setLooping(false, at: late)
        #expect(ctlA.time(at: late) == 0.375)
        first.setAnimatedImagesPaused(false)
        #expect(ctlA.time(at: late) == 0.375)
        let resumed = first.sample(a, at: 100)
        #expect(resumed?.nextDeadline == 100.0625)
        let advanced = first.sample(a, at: 100.0625)
        #expect(advanced?.frameIndex == 1)
        first.setAnimatedImagesPaused(true)
        ctlA.step(1, at: late)
        let stepped = first.sample(a, at: 200)
        #expect(stepped?.frameIndex == 2 && stepped?.nextDeadline == nil)
        first.setAnimatedImagesPaused(false)
        let perImagePause = first.sample(a, at: 300)
        #expect(perImagePause?.frameIndex == 2 && perImagePause?.nextDeadline == nil)
        withExtendedLifetime(second) {}
    }

    @Test func releasingAtlasStopsWallExtrapolation() {
        let control = AnimationControl()
        let pixels = animated(0.5).withAnimationControl(control)
        do {
            var playback = ImagePlayback()
            _ = playback.sample(pixels, at: 0)
            _ = playback.sample(pixels, at: 0.25)
        }
        #expect(control.time(at: AnimationControl.wallTime() + 30) == 0.25)
        withExtendedLifetime(pixels) {}
    }

    @Test func pausedStreamsDoNotPrefetch() {
        let pixels = Pixels()
        let stream = StreamAnimationMotion(
            format: .gif, encodedBytes: Data(), maxPx: nil, limits: .new(),
            iccTransform: nil, ends: [0.25, 0.5, 1], plays: nil
        )
        let chain = DecodedImage.generateMipChain(width: 1, height: 1, rgba: Data([0, 0, 255, 255]))
        pixels.setDecoded(DecodedImage(id: "stream", width: 1, height: 1, mips: chain, streamMotion: stream))
        var playback = ImagePlayback()
        playback.setAnimatedImagesPaused(true)
        let independent = pixels.withAnimationControl(AnimationControl())
        for view in [pixels, independent] {
            for now in [1.0, 5, 30] {
                let frame = playback.sample(view, at: now)
                #expect(frame?.frameIndex == 0 && frame?.nextDeadline == nil)
                #expect(stream.debugState.phase == .idle)
            }
        }
    }
}

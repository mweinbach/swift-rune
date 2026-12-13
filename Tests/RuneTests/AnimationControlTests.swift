import Foundation
import Testing
@testable import Rune

@Suite("Controlled animated images")
struct AnimationControlTests {
    private final class WakeProbe: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        private let waker = Waker()
        init(_ pixels: Pixels) {
            waker.setCallback { [weak self] in
                guard let self else { return }
                lock.withLock { count += 1 }
            }
            pixels.subscribe(waker)
        }
        func take() -> Int {
            lock.withLock {
                defer { count = 0 }
                return count
            }
        }
    }

    private func pending() -> CachedImage {
        CachedImage(id: .contentHash(Data([123])), pixels: Pixels())
    }

    private let colors: [[UInt8]] = [[255, 0, 0, 255], [0, 255, 0, 255], [0, 0, 255, 255]]
    private let ends: [Double] = [0.5, 1.0, 1.5]

    private func clip(_ gamut: ColorGamut = .srgb) -> DecodedImage {
        let frames = colors.map { AnimatedImageFrame(width: 1, height: 1, rgba: Data($0), durationSeconds: 0.5) }
        return DecodedImage(id: "controlled", width: 1, height: 1, mips: [], frames: frames, gamut: gamut)
    }

    private func resolve(_ image: CachedImage, with decoded: DecodedImage) {
        image.state.resolve(with: Result<DecodedImage, ImageLoadError>.success(decoded), into: image.pixels)
    }

    @Test func rateValidationAndIdempotentTransportWakeOnlyAffectedViews() {
        let control = AnimationControl.new()
        let pixels = Pixels()
        let first = pixels.withAnimationControl(control)
        let second = first.withAnimationControl(control)
        let independent = first.withAnimationControl(AnimationControl())
        let rootWake = WakeProbe(pixels), firstWake = WakeProbe(first)
        let secondWake = WakeProbe(second), otherWake = WakeProbe(independent)
        #expect(Set([pixels.id, first.id, second.id, independent.id]).count == 4)
        #expect(control.isPlaying && control.looping && control.rate == 1)
        control.play()
        control.setLooping(true)
        for invalid in [Float.nan, .infinity, -.infinity, 0, -1, 1] { control.setRate(invalid) }
        control.seek(.nan)
        #expect(firstWake.take() == 0 && control.rate == 1)
        control.setRate(1000)
        #expect(control.rate == 64)
        control.setRate(0.0001)
        #expect(control.rate == 0.01)
        control.pause()
        control.pause()
        #expect(firstWake.take() == 3 && secondWake.take() == 3)
        #expect(rootWake.take() == 0 && otherWake.take() == 0)
        first.setGamut(width: 1, height: 1, rgba: colors[0], gamut: .displayP3)
        #expect(otherWake.take() == 1 && rootWake.take() == 1)
        #expect(second.rgbaStorageObjectIdentifierForTest == pixels.rgbaStorageObjectIdentifierForTest)
        #expect(first.gamut == .displayP3 && pixels.gamut == .displayP3)
        #expect(second.signature.id == second.id && second.signature.generation == pixels.generation)
        independent.setDecoded(clip())
        #expect(firstWake.take() == 2 && secondWake.take() == 2)
        #expect(first.generation == independent.generation && first.generation == pixels.generation)
    }

    @Test func commandsBeforeAsyncDecodeRespectTimingAndPreserveThePendingOwner() throws {
        var image: CachedImage? = pending()
        weak let state = image?.state
        let control = AnimationControl()
        let view = try #require(image?.controlled(control))
        let wake = WakeProbe(view)
        #expect(image?.frameCount == 0 && image?.frameRGBA(0) == nil)
        #expect(image?.duration == nil && image?.frameEnds == nil)
        control.seek(0.6)
        control.step(-1)
        control.step(-1)
        #expect(!control.isPlaying && wake.take() == 3)
        resolve(try #require(image), with: clip(.displayP3))
        #expect(wake.take() == 1)
        #expect(image?.frameCount == 3 && image?.duration == 1.5 && image?.frameEnds == ends)
        #expect(image?.gamut == .displayP3)
        image = nil
        #expect(state != nil)
        var playback = ImagePlayback()
        let frame = playback.sample(view, at: 10)
        #expect(frame?.rgba == colors[2] && frame?.frameIndex == 2 && frame?.nextDeadline == nil)
        #expect(control.currentFrame == 2 && control.time == 1)
        control.play()
        let start = playback.sample(view, at: 22)
        #expect(start?.frameIndex == 2 && start?.nextDeadline == 22.5)
        let wrapped = playback.sample(view, at: 22.5)
        #expect(wrapped?.rgba == colors[0])
    }

    @Test func seekStepExactBoundariesExtremeDeltasAndPlayAtEnd() throws {
        let image = pending(), control = AnimationControl()
        resolve(image, with: clip())
        let view = image.controlled(control)
        defer { withExtendedLifetime(view) {} }
        control.pause()
        control.seek(0.5)
        #expect(control.currentFrame == 1 && control.time == 0.5)
        control.seek(0.5.nextDown)
        #expect(control.currentFrame == 0)
        control.seek(-.infinity)
        #expect(control.time == 0)
        control.seek(.infinity)
        #expect(control.currentFrame == 2 && control.time == 1.5)
        control.seekFrame(.max)
        #expect(control.currentFrame == 2 && control.time == 1)
        control.step(1)
        #expect(!control.isPlaying && control.currentFrame == 0)
        control.step(.min)
        #expect(control.currentFrame == (Int.min % 3 + 3) % 3)
        control.setLooping(false)
        control.step(.max)
        #expect(control.currentFrame == 2)
        control.step(.min)
        #expect(control.currentFrame == 0)
        control.seek(1.5)
        control.play(at: 5)
        #expect(control.evaluate(at: 100, ends: ends, wallNow: 5).frame == 0)
        let last = control.evaluate(at: 101, ends: ends, wallNow: 6)
        #expect(last == .still(2))
        #expect(control.isPlaying(at: 6))
        #expect(control.evaluate(at: 101.5, ends: ends, wallNow: 6.5) == .still(2))
        #expect(!control.isPlaying && control.time == 1.5)
        control.play(at: 7)
        #expect(control.evaluate(at: 102, ends: ends, wallNow: 7).next == 102.5)
    }

    @Test func pendingStepsWrapOnlyAfterLearningTheFrameCount() {
        let sequences: [[Int]] = [
            [.max, 1, .min], [.min, -1, .max, 2], [.max, .max, .max],
            [.min, .min, .min], [.max, .max, .min, .min, 1]
        ]
        for deltas in sequences {
            let image = pending(), control = AnimationControl()
            let view = image.controlled(control)
            defer { withExtendedLifetime(view) {} }
            control.seek(0.6)
            for delta in deltas { control.step(delta) }
            resolve(image, with: clip())
            let offset = deltas.reduce(1) { ($0 + $1 % 3) % 3 }
            let expected = (offset + 3) % 3
            #expect(control.currentFrame == expected)
            #expect(control.time == Double(expected) * 0.5)
            #expect(control.evaluate(at: 0, ends: ends) == .still(expected))
        }

        let image = pending(), control = AnimationControl()
        let view = image.controlled(control)
        defer { withExtendedLifetime(view) {} }
        control.setLooping(false)
        control.seekFrame(1)
        control.step(.max)
        control.step(1)
        #expect(control.currentFrame == .max)
        control.step(.min)
        #expect(control.currentFrame == 1)
        resolve(image, with: clip())
        #expect(control.currentFrame == 1)
    }

    @Test func paintAnchorsClockAndFoldsRateWithOneExtrapolationBudget() {
        let image = pending(), control = AnimationControl()
        resolve(image, with: clip())
        let view = image.controlled(control)
        defer { withExtendedLifetime(view) {} }
        control.setLooping(false)
        #expect(control.evaluate(at: 10, ends: ends, wallNow: 0).next == 10.5)
        #expect(control.time(at: 60) == ImageAnimationClock.maxGap)
        #expect(control.evaluate(at: nil, ends: ends, wallNow: 60).frame == 0)
        control.setRate(2, at: 0.125)
        #expect(control.time(at: 60) == 0.375)
        control.setLooping(true, at: 0.25)
        control.setRate(4, at: 0.75)
        #expect(control.time(at: 120) == 0.375)
        #expect(control.evaluate(at: 10.25, ends: ends, wallNow: 1).next == 10.28125)
        #expect(control.time(at: 1.125) == 0.875)
        control.pause(at: 1.125)
        #expect(control.time(at: 60) == 0.875)
        #expect(control.currentFrame(at: 60) == 1)
        #expect(control.evaluate(at: 12, ends: ends, wallNow: 60) == .still(1))
    }

    @Test func selectiveDecodeWakeAndGpuFallbackUseTheRightSources() throws {
        let image = pending()
        let clip = clip()
        let stream = StreamAnimationMotion(
            format: .gif, encodedBytes: Data(), maxPx: nil, limits: .new(),
            iccTransform: nil, ends: ends, plays: nil
        )
        resolve(image, with: .init(id: "stream", width: 1, height: 1, mips: clip.mips, streamMotion: stream))
        _ = stream.stepForTest(.request(target: 2, wake: false))
        #expect(stream.begin(generation: 0) == .decode(target: 2))
        let control = AnimationControl()
        control.pause()
        let a = image.controlled(control), b = image.controlled(AnimationControl())
        let rootWake = WakeProbe(image.pixels), aWake = WakeProbe(a), bWake = WakeProbe(b)
        var playback = ImagePlayback()
        let first = playback.sample(a, at: 0)
        #expect(first?.rgba == colors[0])
        control.seekFrame(2)
        #expect(aWake.take() == 1)
        let waiting = playback.sample(a, at: 0)
        #expect(waiting?.frameIndex == 0 && waiting?.nextDeadline == nil)
        let effects = stream.finish(
            generation: 0, outcome: .frame(index: 2, mips: clip.mips(forFrame: 2), reachedTarget: true)
        )
        #expect(effects.contains(.notify))
        stream.notify()
        #expect(aWake.take() == 1 && rootWake.take() == 0 && bWake.take() == 0)
        let final = playback.sample(a, at: 0)
        #expect(final?.rgba == colors[2] && final?.nextDeadline == nil)
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        let placement = atlas.place(a, drawnSize: SIMD2(1, 1), at: 0)
        let slot = try #require(placement)
        var bytes: [UInt8] = []
        atlas.drainPageUploads(at: slot.page) { _, _, _, _, rgba in bytes = rgba }
        #expect(Array(bytes.prefix(4)) == colors[2])
        stream.trim()
        atlas.drainPageUploads(at: slot.page, forceFull: true) { _, _, _, _, rgba in bytes = rgba }
        #expect(Array(bytes.prefix(4)) == colors[0])
        #expect(aWake.take() == 1 && rootWake.take() == 1 && bWake.take() == 1)
        let paused = playback.sample(a, at: 200)
        #expect(paused?.rgba == colors[2] && paused?.nextDeadline == nil)
        #expect(stream.debugState.phase == .idle)
    }

    @Test func retainingAnotherViewKeepsTheSharedStreamAlive() {
        let image = pending()
        let stream = StreamAnimationMotion(
            format: .gif, encodedBytes: Data(), maxPx: nil, limits: .new(),
            iccTransform: nil, ends: ends, plays: nil
        )
        resolve(image, with: .init(id: "stream", width: 1, height: 1, mips: clip().mips, streamMotion: stream))
        let control = AnimationControl()
        control.pause()
        let a = image.controlled(control), b = image.controlled(control)
        var playback = ImagePlayback()
        _ = playback.sample(a, at: 0)
        _ = playback.sample(b, at: 0)
        playback.retain([a.id])
        #expect(stream.debugState.generation == 0)
        playback.retain([])
        #expect(stream.debugState.generation == 1)
    }

    @Test func frameReadbackKeepsWideGamutAndUnpremultipliesInLinearSpace() throws {
        let image = pending()
        let rgba: [UInt8] = [255, 0, 0, 128, 240, 12, 94, 0]
        let chain = DecodedImage.generateMipChain(width: 2, height: 1, rgba: Data(rgba))
        resolve(image, with: .init(id: "still", width: 2, height: 1, mips: chain, gamut: .displayP3))
        let pixels = try #require(image.frameRGBA(0))
        #expect(pixels == FrameRGBA(width: 2, height: 1, rgba: [255, 0, 0, 128, 0, 0, 0, 0], gamut: .displayP3))
        #expect(image.frameRGBA(1) == nil && image.frameRGBA(-1) == nil)
        #expect(image.frameCount == 1 && image.duration == nil && image.frameEnds == nil)
        let animated = pending()
        resolve(animated, with: clip(.displayP3))
        for (index, color) in colors.enumerated() {
            let expected = FrameRGBA(width: 1, height: 1, rgba: color, gamut: .displayP3)
            #expect(animated.frameRGBA(index) == expected)
        }
        #expect(animated.frameRGBA(Int.max) == nil)
    }
}

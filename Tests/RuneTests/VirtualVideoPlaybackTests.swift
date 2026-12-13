import Foundation
import Testing
@testable import Rune

@Suite("Virtual video draw bounds and decode clock")
struct VirtualVideoPlaybackTests {
    private final class Probe: SurfaceVideoAttachment, @unchecked Sendable {
        let videoKey: UInt64 = 0x100
        private let lock = NSLock()
        private var pulls: [SIMD2<UInt32>?] = []
        var sizes: [SIMD2<UInt32>?] { lock.withLock { pulls } }
        func pull(clock: Double, wake: (@Sendable () -> Void)?) -> VideoPullResult {
            pull(clock: clock, wake: wake, drawnPixels: nil)
        }
        func pull(clock: Double, wake: (@Sendable () -> Void)?, drawnPixels: SIMD2<UInt32>?) -> VideoPullResult {
            lock.withLock { pulls.append(drawnPixels) }
            return VideoPullResult(active: false, generation: 2, decode: .microseconds(3_125))
        }
        func snapshot() -> VideoSnapshot {
            VideoSnapshot(kind: .video, state: .ready, time: 0, duration: 5,
                          size: (640, 360), rate: 1, looping: false, muted: true)
        }
    }

    @Test func pixelBoundsRoundUpAfterScalingAndBothPaintersChargeInactiveClips() throws {
        #expect(SurfaceVideoPaint.drawnPixelSize(width: .infinity, height: 4) == nil)
        #expect(SurfaceVideoPaint.drawnPixelSize(width: 4, height: .nan) == nil)
        #expect(SurfaceVideoPaint.drawnPixelSize(width: -1, height: 4) == nil)
        #expect(SurfaceVideoPaint.drawnPixelSize(width: 16_385.2, height: 1.1) == SIMD2(16_384, 2))
        for native in [false, true] {
            let surface = NativeSurface()
            let probe = Probe()
            surface.withVideo(probe)
            let runtime = Runtime(state: surface, viewport: Vec2(80, 60), pixelScale: 2) { source, _ in
                row().sizeFull().child(el().size(32, 18).nativeSurface(source))
            }
            if native { _ = runtime.renderFrame(at: 0) }
            else { _ = runtime.frame(at: 0) }
            #expect(probe.sizes.count == 1)
            #expect(probe.sizes.last == .some(SIMD2(64, 36)))
            #expect(abs(runtime.takeVideoDecodeMs() - 3.125) < 1e-9)
            #expect(runtime.takeVideoDecodeMs() == 0)
        }
    }

    @Test func settlePassesShareTheDecodeCounterUntilTheClockAdvances() {
        let runtime = Runtime(state: false, viewport: Vec2(80, 60), pixelScale: 1) { _, _ in el().sizeFull() }
        _ = runtime.frame(at: 0)
        runtime.addVideoDecodeMs(3)
        runtime.addVideoDecodeMs(.infinity)
        runtime.addVideoDecodeMs(.nan)
        runtime.addVideoDecodeMs(-1)
        _ = runtime.runFrameSplit(catchUp: 0, dt: 0, hostDelta: 0)
        #expect(runtime.videoDecodeMs == 3)
        _ = runtime.runFrameSplit(catchUp: 0.1, dt: 0, hostDelta: 0.1)
        #expect(runtime.videoDecodeMs == 0)
        runtime.addVideoDecodeMs(12)
        _ = runtime.frame(at: 0.2)
        #expect(runtime.videoDecodeMs == 0)
    }

    @Test(.enabled(if: nativeMediaAvailableForTests))
    func playbackChargesOneDecodePerFrameAndReusesTheResidentPicture() throws {
        let clip = Player.file(mediaFixtureURL("rgbw.mp4").path)
        try #require(clip.state == .ready)
        clip.setLooping(true)
        clip.play()
        func pull(_ now: Double) -> VideoPullResult {
            clip.pull(clock: now, wake: nil, drawnPixels: SIMD2(48, 27))
        }
        _ = pull(0)
        let initial = try #require(clip.surface.currentFrame()?.id)
        #expect(pull(0.01).decode == .zero)
        #expect(clip.surface.currentFrame()?.id == initial)
        #expect(pull(0.3).decode > .zero)
        let second = try #require(clip.surface.currentFrame()?.id)
        #expect(initial != second)
        #expect(pull(0.3).decode == .zero)
        #expect(pull(0.49).decode == .zero)
        #expect(clip.surface.currentFrame()?.id == second)
        #expect(pull(0.5).decode > .zero)
        #expect(pull(1.01).decode > .zero)
        let landed = try #require(clip.presentedTime)
        #expect(abs(landed) < 0.001)
    }
}

import Foundation
import Testing
@testable import Rune

@Suite("Video thumbnail decoders")
struct ThumbnailDecoderTests {
    private final class WideDecoder: ThumbnailDecoderProtocol {
        func decode(at time: Double, maxSize: UInt32, precision: ThumbnailPrecision) -> Result<ThumbnailDecodedFrame, ThumbnailError> {
            .success(.init(width: 1, height: 1, rgba: [200, 120, 60, 255], actualTime: time, gamut: .displayP3))
        }
    }

    @Test func wideGamutAndSettledFailures() throws {
        let group = ThumbnailRequest.new("sample.mp4").times([0.1, .nan, 0.1]).startWithDecoder { _, _, _, _ in
            .success(WideDecoder())
        }
        group.wait()
        #expect(group.completed == 3)
        for index in [0, 2] {
            let item = try #require(group.frame(index))
            #expect(item.isSettled && item.isReady)
            #expect(item.gamut == .displayP3)
            #expect(item.pixels.rgbaBytes() == [200, 120, 60, 255])
            #expect(item.pixels.toRGBA()?.rgba == [213, 115, 42, 255])
        }
        let bad = try #require(group.frame(1))
        #expect(bad.isSettled && !bad.isReady)
        #expect(bad.error == "invalid timestamp")
    }

    @Test(.enabled(if: nativeMediaAvailableForTests))
    func orientationAndLongSideCap() throws {
        let group = ThumbnailRequest.new(.file(mediaFixtureURL("quadrants-rot90.mp4")))
            .at(0.125).maxSize(32).start()
        group.wait()
        let item = try #require(group.frame(0))
        try #require(item.isReady, "Thumbnail failed with \(item.error ?? "unknown error")")
        let (w, h) = try #require(item.size)
        try #require(w == 16 && h == 32)
        let bytes = item.pixels.rgbaBytes()
        let samples = [(2, 4), (14, 4), (2, 28), (14, 28)]
        let colors = [[0, 255, 0], [255, 255, 255], [255, 0, 0], [0, 0, 255]]
        for ((x, y), expected) in zip(samples, colors) {
            let offset = (y * Int(w) + x) * 4
            for channel in 0..<3 {
                #expect(abs(Int(bytes[offset + channel]) - expected[channel]) <= 10)
            }
            #expect(bytes[offset + 3] == 255)
        }
    }

    @Test(.enabled(if: nativeMediaAvailableForTests))
    func exactKeyframeAndEndOfAsset() throws {
        let video = MediaSource.file(mediaFixtureURL("rgbw.mp4"))
        for precision in [ThumbnailPrecision.exact, .nearestKeyframe] {
            let group = Thumbnails.request(video).times([0.375, 0, 4]).precision(precision).start()
            group.wait()
            #expect(group.completed == 3)
            for frame in group.frames {
                try #require(frame.isReady, "Thumbnail failed with \(frame.error ?? "unknown error")")
                let actual = try #require(frame.actualTime)
                #expect(actual >= 0 && actual < 1)
            }
            if precision == .exact {
                let pixel = Array(group.frames[0].pixels.rgbaBytes().prefix(4))
                try #require(pixel.count == 4)
                #expect(pixel[1] > 230 && pixel[0] < 20 && pixel[2] < 20)
            }
        }
    }

    @Test(.enabled(if: nativeMediaAvailableForTests))
    func everyExactFrameAndClampedEndpointKeepsItsSampleTimeAndColor() throws {
        let video = mediaFixtureURL("rgbw.mp4")
        let times = [-5.0, 0, 0.25, 0.5, 0.75, 10]
        let expected = [0, 0, 1, 2, 3, 3]
        for cap: UInt32 in [320, 32] {
            let batch = Thumbnails.request(video).times(times).maxSize(cap).precision(.exact).start()
            batch.wait()
            #expect(batch.isDone)
            #expect(batch.completed == expected.count)
            for (index, color) in expected.enumerated() {
                let frame = try #require(batch.frame(index))
                try #require(frame.isReady, "Frame \(index) failed with \(frame.error ?? "unknown error")")
                #expect(frame.error == nil)
                #expect(frame.requestedTime == times[index])
                let actual = try #require(frame.actualTime)
                #expect(abs(actual - Double(color) / 4) < 0.05)
                let (width, height) = try #require(frame.size)
                #expect(width == min(64, cap))
                #expect(height == (cap == 32 ? 18 : 36))
                let samples = frame.pixels.rgbaBytes()
                try #require(samples.count == Int(width * height * 4))
                let center = Int((height / 2 * width + width / 2) * 4)
                #expect(samples[center + 3] == 255)
                for channel in 0..<3 {
                    let value = samples[center + channel]
                    if color == channel || color == 3 {
                        #expect(value > 200)
                    } else {
                        #expect(value < 50)
                    }
                }
            }
        }
        let keyframes = Thumbnails.request(video).times([0, 0.5, 10]).precision(.nearestKeyframe).start()
        keyframes.wait()
        for frame in keyframes.frames {
            let actual = try #require(frame.actualTime)
            #expect(actual <= frame.requestedTime + 0.05)
            let size = try #require(frame.size)
            #expect(size == (64, 36))
        }
    }

    @Test(.enabled(if: nativeMediaAvailableForTests))
    func audioOnlyAndMissingAssetsSettleWithoutBlankImages() throws {
        for name in ["silence.m4a", "silence.wav", "does-not-exist.mp4"] {
            let batch = Thumbnails.request(mediaFixtureURL(name)).times([0, 0.5]).start()
            batch.wait()
            #expect(batch.isDone)
            #expect(batch.completed == 2)
            for frame in batch.frames {
                #expect(frame.isSettled)
                #expect(!frame.isReady)
                #expect(frame.error != nil)
                #expect(frame.size == nil)
                #expect(frame.pixels.rgbaBytes().isEmpty)
            }
        }
    }
}
